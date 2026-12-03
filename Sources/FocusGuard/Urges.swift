import AppKit
import ApplicationServices
import Foundation
import FoundationModels

// MARK: - What was on screen

/// Up to a minute of one app/window. The recorder only keeps the last 15 minutes, in memory;
/// a slice of it is saved only when an urge happens.
struct Segment: Codable, Equatable {
    var start: Date
    var end: Date
    var app: String
    var title: String
    var host: String = ""
    var typingSecs = 0      // seconds with a key pressed in the last 1.5 s
    var activeSecs = 0      // seconds with any input

    var seconds: Double { end.timeIntervalSince(start) }
    var isAway: Bool { app == ContextRecorder.away }
    var label: String {
        if isAway { return "Away from the keyboard" }
        let t = title.isEmpty ? (host.isEmpty ? "" : host) : title
        return t.isEmpty ? app : "\(app) — \(t)"
    }
}

/// Samples the frontmost app, window title and keyboard activity once a second.
@MainActor
final class ContextRecorder {
    nonisolated static let away = "(away)"
    static let keep: TimeInterval = 15 * 60
    /// Apps whose window titles are never stored.
    static let privateApps = ["1password", "bitwarden", "keychainaccess", "lastpass", "dashlane",
                              "com.apple.passwords", "keepassxc", "enpass"]

    private(set) var segments: [Segment] = []

    var accessibilityGranted: Bool { AXIsProcessTrusted() }

    func requestAccessibility() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    /// Called every tick. `host`/`title` come from the browser tab when the browser is in front.
    func sample(app: NSRunningApplication?, title: String? = nil, host: String = "", at now: Date = Date()) {
        let anyIdle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        let keyIdle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown)
        let name: String, windowTitle: String, h: String
        if anyIdle >= 60 {
            name = Self.away; windowTitle = ""; h = ""
        } else {
            name = app?.localizedName ?? "Unknown"
            let bid = (app?.bundleIdentifier ?? "").lowercased()
            if Self.privateApps.contains(where: { bid.contains($0) }) {
                windowTitle = "(private)"
            } else {
                windowTitle = title ?? Self.windowTitle(pid: app?.processIdentifier)
            }
            h = host
        }
        add(app: name, title: String(windowTitle.prefix(140)), host: h,
            typing: keyIdle < 1.5, active: anyIdle < 1.5, at: now)
    }

    /// Lower-level entry, also used by tests.
    func add(app: String, title: String, host: String = "", typing: Bool, active: Bool, at now: Date) {
        // A gap (sleep, lid closed, app not running) counts as time away.
        if let last = segments.last, now.timeIntervalSince(last.end) > 5 {
            if last.isAway { segments[segments.count - 1].end = now }
            else { segments.append(Segment(start: last.end, end: now, app: Self.away, title: "")) }
        }
        if var last = segments.last, last.app == app, last.title == title, last.host == host,
           now.timeIntervalSince(last.start) < 60 {
            last.end = now
            if typing { last.typingSecs += 1 }
            if active { last.activeSecs += 1 }
            segments[segments.count - 1] = last
        } else {
            let start = segments.last.map { max($0.end, now.addingTimeInterval(-1)) } ?? now.addingTimeInterval(-1)
            segments.append(Segment(start: start, end: now, app: app, title: title, host: host,
                                    typingSecs: typing ? 1 : 0, activeSecs: active ? 1 : 0))
        }
        segments.removeAll { now.timeIntervalSince($0.end) > Self.keep }
    }

    func timeline(before date: Date, minutes: Double = 10) -> [Segment] {
        segments.filter { $0.end >= date.addingTimeInterval(-minutes * 60) && $0.start <= date }
    }

    func reset() { segments = [] }

    private static func windowTitle(pid: pid_t?) -> String {
        guard let pid, AXIsProcessTrusted() else { return "" }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.15)
        var win: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &win) == .success,
              let w = win, CFGetTypeID(w) == AXUIElementGetTypeID() else { return "" }
        var t: CFTypeRef?
        AXUIElementCopyAttributeValue(w as! AXUIElement, kAXTitleAttribute as CFString, &t)
        return (t as? String) ?? ""
    }
}

// MARK: - What sets you off

/// The situation just before the urge. The feeling is logged separately; together they say
/// "when X happens and I feel Y, I reach for Z".
enum Situation: String, Codable, CaseIterable, Identifiable {
    case returning, message, finished, stuck, waiting, restless, lateNight, autopilot, unknown
    var id: String { rawValue }

    var label: String {
        switch self {
        case .returning: "Just sat back down"
        case .message: "A message pulled you out"
        case .finished: "Just finished something"
        case .stuck: "Stuck on something hard"
        case .waiting: "Waiting on something"
        case .restless: "Already scattered"
        case .lateNight: "Late and tired"
        case .autopilot: "Out of nowhere (autopilot)"
        case .unknown: "Not enough recorded"
        }
    }
    var icon: String {
        switch self {
        case .returning: "figure.walk.arrival"
        case .message: "bubble.left.and.exclamationmark.bubble.right"
        case .finished: "checkmark.circle"
        case .stuck: "brain"
        case .waiting: "hourglass"
        case .restless: "arrow.triangle.swap"
        case .lateNight: "moon"
        case .autopilot: "hand.point.up.left"
        case .unknown: "questionmark.circle"
        }
    }
    /// Used as the default "then I'll…" suggestion.
    var suggestion: String {
        switch self {
        case .returning: "open the doc I was in and read the last thing I wrote"
        case .message: "reply, then go straight back to the window I came from"
        case .finished: "take a 3-minute walk, then write down the next task"
        case .stuck: "write the next step badly, or ask someone"
        case .waiting: "stretch or refill water until it finishes"
        case .restless: "close everything but one window"
        case .lateNight: "stop for the night"
        case .autopilot: "take three breaths and say what I was doing"
        case .unknown: ""
        }
    }
}

enum TriggerDetector {
    static let messaging = ["slack", "messages", "whatsapp", "telegram", "discord", "signal", "mail", "outlook",
                            "superhuman", "spark", "messenger", "wechat", "line"]
    static let messagingHosts = ["slack.com", "mail.google.com", "web.whatsapp.com", "discord.com", "outlook.office.com",
                                 "outlook.live.com", "messenger.com", "web.telegram.org", "superhuman.com"]
    static let meetings = ["zoom.us", "zoom", "facetime", "webex", "around", "tuple"]
    static let meetingHosts = ["meet.google.com", "zoom.us", "teams.microsoft.com", "whereby.com"]
    static let terminals = ["terminal", "iterm2", "ghostty", "warp", "kitty", "alacritty", "wezterm"]

    static func isMessaging(_ s: Segment) -> Bool {
        let a = s.app.lowercased()
        if a == "microsoft teams" && !looksLikeCall(s) { return true }
        return messaging.contains(a) || Domain.firstMatch(s.host, in: messagingHosts) != nil
    }
    static func looksLikeCall(_ s: Segment) -> Bool {
        let t = s.title.lowercased()
        return t.contains("meeting") || t.contains(" call") || t.hasPrefix("call")
    }
    static func isMeeting(_ s: Segment) -> Bool {
        let a = s.app.lowercased()
        if a == "microsoft teams" { return looksLikeCall(s) }
        return meetings.contains(a) || Domain.firstMatch(s.host, in: meetingHosts) != nil
    }

    /// Segments that are the urge itself: the blocked site, the block page, the unlock window.
    static func isUrgeItself(_ s: Segment, site: String) -> Bool {
        (!site.isEmpty && !s.host.isEmpty && (Domain.matches(s.host, site) || Domain.matches(site, s.host)))
            || s.host == "focus-guard-block-page" || s.app == "Focus Guard" || s.app == "FocusGuard"
    }

    static func m(_ secs: Double) -> String {
        let m = Int((secs / 60).rounded())
        return m <= 1 ? (secs < 90 ? "\(Int(secs)) s" : "1 min") : "\(m) min"
    }

    /// Pattern-based guess at what led to the urge, plus the evidence for it.
    static func detect(_ timeline: [Segment], site: String, at date: Date) -> (Situation, String) {
        var tl = timeline.filter { $0.start < date }
        // Strip the urge itself (and browser chrome right before it, like a new tab) from the end.
        while let last = tl.last, isUrgeItself(last, site: site) || (date.timeIntervalSince(last.start) < 4 && last.seconds < 4) {
            tl.removeLast()
        }
        guard !tl.isEmpty, tl.reduce(0, { $0 + $1.seconds }) >= 20 else {
            return (.unknown, "Nothing was recorded before this — the recorder was off or had just started.")
        }
        func ago(_ d: Date) -> Double { date.timeIntervalSince(d) }
        let hour = Calendar.current.component(.hour, from: date)

        // 1. Came back from a break and reached for it almost immediately.
        if let a = tl.last(where: { $0.isAway && $0.seconds >= 180 }), ago(a.end) <= 120 {
            return (.returning, "You'd been away \(m(a.seconds)) and reached for it \(m(ago(a.end))) after sitting back down.")
        }
        // 2. A message app right before.
        let recent = tl.filter { ago($0.end) <= 120 }
        if let msg = recent.last(where: isMessaging), ago(msg.end) <= 90 {
            let secs = recent.filter { $0.app == msg.app && $0.host == msg.host }.reduce(0) { $0 + $1.seconds }
            return (.message, "You were in \(msg.host.isEmpty ? msg.app : msg.host) just before (\(m(secs))).")
        }
        // 3. A call or meeting ended recently.
        if let call = tl.last(where: isMeeting), ago(call.end) <= 600, ago(call.end) >= 5,
           !(tl.last.map(isMeeting) ?? false) {
            return (.finished, "A call in \(call.host.isEmpty ? call.app : call.host) ended \(m(ago(call.end))) before.")
        }
        // 4. Waiting: a terminal in front, nothing typed for a while.
        let work = tl.filter { !$0.isAway && !isMessaging($0) }
        let late = work.filter { ago($0.end) <= 120 }
        let early = work.filter { ago($0.end) > 120 }
        let typedLate = late.reduce(0) { $0 + $1.typingSecs }
        let typedEarly = early.reduce(0) { $0 + $1.typingSecs }
        if let last = work.last, terminals.contains(last.app.lowercased()), ago(last.end) <= 30 {
            let here = late.filter { $0.app == last.app }
            let inFront = here.reduce(0) { $0 + $1.seconds }
            if inFront >= 20, here.reduce(0, { $0 + $1.typingSecs }) <= 3 {
                return (.waiting, "\(last.app) was in front for \(m(inFront)) with nothing typed — maybe waiting on it.")
            }
        }
        // 5. Stuck: steady work in one place, then the typing stopped.
        let byApp = Dictionary(grouping: work, by: \.app).mapValues { $0.reduce(0) { $0 + $1.seconds } }
        if let (top, secs) = byApp.max(by: { $0.value < $1.value }), secs >= 240, typedEarly >= 30, typedLate <= 5 {
            let doc = work.last(where: { $0.app == top && !$0.title.isEmpty })?.title
            let stopped = work.last(where: { $0.typingSecs > 0 }).map { m(ago($0.end)) } ?? "a while"
            return (.stuck, "You'd been in \(top)\(doc.map { " (“\($0.prefix(50))”)" } ?? "") for \(m(secs)); typing stopped \(stopped) before.")
        }
        // 6. Restless: lots of switching.
        let last3 = tl.filter { ago($0.end) <= 180 && !$0.isAway }
        var switches = 0
        for i in last3.indices.dropFirst() where last3[i].app != last3[i - 1].app || last3[i].title != last3[i - 1].title { switches += 1 }
        if switches >= 6 {
            return (.restless, "You switched windows \(switches) times in the 3 minutes before.")
        }
        // 7. Late at night.
        if hour >= 23 || hour < 5 {
            return (.lateNight, "It was \(hour > 12 ? hour - 12 : hour == 0 ? 12 : hour) \(hour >= 12 ? "pm" : "am").")
        }
        let where_ = work.last.map { $0.title.isEmpty ? $0.app : "\($0.app) (“\($0.title.prefix(50))”)" } ?? "something"
        return (.autopilot, "You were in \(where_), nothing obvious changed, and then you reached for it.")
    }
}

// MARK: - A recorded urge

struct Urge: Codable, Identifiable, Equatable {
    var id = UUID()
    var ts: Date
    var site: String
    var url: String
    var kind: String              // "hard block", "blocked", "unlock", "check-in"
    var attempts = 1
    var emotion: String?
    var thought = ""              // "what's in your head", in your words
    var outcome = "blocked"
    var situation: Situation
    var evidence: String          // what the recorder saw
    var insight = ""              // the on-device model's read, if any
    var timeline: [Segment]

    var feeling: Emotion? { emotion.flatMap(Emotion.init(rawValue:)) }
}

enum UrgeLog {
    nonisolated static let file = AppState.supportDir.appendingPathComponent("urges.json")
    static let retentionDays = 30

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = [.sortedKeys]; return e
    }()
    private static let decoder: JSONDecoder = {
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d
    }()

    /// Loads and drops anything older than 30 days.
    static func load(from url: URL = file) -> [Urge] {
        guard let data = try? Data(contentsOf: url), let all = try? decoder.decode([Urge].self, from: data) else { return [] }
        let cutoff = Date().addingTimeInterval(-Double(retentionDays) * 86_400)
        return all.filter { $0.ts >= cutoff }
    }

    /// Readable only by you (0600).
    static func save(_ urges: [Urge], to url: URL = file) {
        guard let data = try? encoder.encode(urges) else { return }
        try? data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    /// `FocusGuard --urges [days]`
    static func report(_ urges: [Urge], plans: [String: String]) -> String {
        guard !urges.isEmpty else { return "No urges recorded yet." }
        var out = ["\(urges.count) urges · \(urges.filter { $0.outcome.contains("rode") || $0.outcome.contains("kept") || $0.outcome.contains("gave up") || $0.outcome.contains("let it pass") }.count) ridden out · \(urges.filter { $0.outcome.hasPrefix("unlocked") }.count) unlocked", ""]
        out.append("What set you off")
        for (s, v) in Dictionary(grouping: urges, by: \.situation).sorted(by: { $0.value.count > $1.value.count }) {
            let feelings = Dictionary(grouping: v.compactMap(\.feeling), by: { $0 }).sorted { $0.value.count > $1.value.count }
                .prefix(2).map { "\($0.key.emoji) \($0.key.label)" }.joined(separator: ", ")
            out.append("  \(s.label.padding(toLength: 30, withPad: " ", startingAt: 0)) \(v.count)\(feelings.isEmpty ? "" : "  · felt " + feelings)")
            if let p = plans[s.rawValue], !p.isEmpty { out.append("      plan: when \(s.label.lowercased()), I'll \(p)") }
        }
        out.append("")
        let f = DateFormatter(); f.dateFormat = "EEE d MMM, h:mm a"
        for u in urges.sorted(by: { $0.ts > $1.ts }) {
            out.append("\(f.string(from: u.ts)) · \(u.site.isEmpty ? u.kind : u.site) · \(u.feeling.map { "\($0.emoji) \($0.label)" } ?? "no feeling picked") · \(u.outcome)")
            out.append("  \(u.situation.label): \(u.evidence)")
            if !u.thought.isEmpty { out.append("  In your head: “\(u.thought)”") }
            if !u.insight.isEmpty { out.append("  Read: \(u.insight)") }
            for s in UrgeReview.merged(u.timeline).suffix(6) {
                out.append("    \(TriggerDetector.m(s.seconds).padding(toLength: 7, withPad: " ", startingAt: 0)) \(s.label.prefix(90))")
            }
        }
        out.append("\nStored at \(file.path) (kept \(retentionDays) days).")
        return out.joined(separator: "\n")
    }
}

// MARK: - On-device read of an urge

/// Asks Apple's on-device model what you were most likely escaping, given the timeline and your own words.
@MainActor
final class UrgeAnalyzer {
    private let model = SystemLanguageModel.default
    private lazy var schema: GenerationSchema? = try? GenerationSchema(root: DynamicGenerationSchema(name: "UrgeRead", properties: [
        .init(name: "escaping",
              description: "One or two short sentences to the user, as 'you': what they were most likely escaping or looking for in that moment. Ground it in the timeline and their own words; no advice, no judgement.",
              schema: .init(type: String.self)),
        .init(name: "situation", description: "Which situation best describes what happened just before",
              schema: .init(name: "Situation", anyOf: Situation.allCases.filter { $0 != .unknown }.map(\.label))),
    ]), dependencies: [])

    var isAvailable: Bool { if case .available = model.availability { return true }; return false }

    func read(_ u: Urge) async -> (Situation, String)? {
        guard isAvailable, let schema else { return nil }
        let f = DateFormatter(); f.dateFormat = "h:mm a"
        var p = "Urge to open \(u.site.isEmpty ? "a distracting site" : u.site) at \(f.string(from: u.ts)).\n"
        p += "What the screen showed in the minutes before (oldest first):\n"
        for s in UrgeReview.merged(u.timeline).suffix(12) {
            p += "- \(TriggerDetector.m(s.seconds)): \(s.label.prefix(100))\(s.typingSecs > 5 ? " (typing)" : "")\n"
        }
        p += "Pattern the app noticed: \(u.situation.label) — \(u.evidence)\n"
        if let e = u.feeling { p += "They said they felt: \(e.label)\n" }
        if !u.thought.isEmpty { p += "In their own words, what was in their head: \"\(u.thought.prefix(400))\"\n" }
        let session = LanguageModelSession(model: model, instructions: """
            You help someone understand their own urges to open distracting websites, so they can face what they avoid.
            Be specific and brief. Their own words matter more than the pattern the app noticed.
            """)
        guard let r = try? await session.respond(to: p, schema: schema, options: GenerationOptions(temperature: 0)) else { return nil }
        let text = (try? r.content.value(String.self, forProperty: "escaping")) ?? ""
        let label = (try? r.content.value(String.self, forProperty: "situation")) ?? ""
        let sit = Situation.allCases.first { $0.label == label } ?? u.situation
        return (sit, text.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}
