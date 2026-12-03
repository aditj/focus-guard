import AppKit
import SwiftUI
import ServiceManagement

enum Verdict: String, Codable { case focus, distracting, checking, unknown }

enum DecisionSource: String, Codable {
    case strict, yourList, allowList, rule, ai, aiOff, correction, linkPass, unlocked, off, personal

    var label: String {
        switch self {
        case .strict: return "Hard block"
        case .yourList: return "Your block list"
        case .allowList: return "Never-block list"
        case .rule: return "Built-in rule"
        case .ai: return "On-device AI"
        case .aiOff: return "Smart blocking off"
        case .correction: return "Your correction"
        case .linkPass: return "Link pass"
        case .unlocked: return "Unlocked"
        case .off: return "Focus off"
        case .personal: return "Your personal model"
        }
    }
}

struct Decision: Equatable {
    var verdict: Verdict
    var source: DecisionSource
    var detail: String = ""   // page kind, matched rule, etc.
    var reason: String = ""   // human explanation

    var label: String {
        switch verdict {
        case .focus: return "Focus"
        case .distracting: return "Distracting"
        case .checking: return "Checking…"
        case .unknown: return "Not judged"
        }
    }
}

/// Codable mirror of Decision for the activity log.
struct DecisionRecord: Codable, Equatable {
    var verdict: Verdict
    var source: DecisionSource
    var detail: String
    var reason: String
    init(_ d: Decision) { verdict = d.verdict; source = d.source; detail = d.detail; reason = d.reason }
}

struct ActivityEntry: Identifiable, Codable, Equatable {
    var id = UUID()
    var host: String
    var url: String
    var title: String
    var decision: DecisionRecord
    var blocked: Bool
    var date: Date
    var corrected = false
}

struct LinkPass { var host: String; var pathPrefix: String; var until: Date }

@MainActor
final class AppState: ObservableObject {
    static let shared = AppState()

    struct Current: Equatable { var host, url, title, browser: String; var decision: Decision }

    @Published var settings: Settings { didSet { if settings != oldValue { persist() } } }
    @Published private(set) var current: Current?
    @Published private(set) var activity: [ActivityEntry] = []
    @Published private(set) var permissionNeeded: Browser?
    @Published private(set) var networkApplied: [String] = []
    @Published var networkError: String?
    @Published private(set) var justBlocked = false
    @Published private(set) var now = Date()

    let ai = AIClassifier()
    let personal = PersonalModel(file: testMode ? nil : supportDir.appendingPathComponent("personal-model.jsonl"))
    @Published private(set) var personalStatus = PersonalModel.Status()
    let recorder = ContextRecorder()
    let urgeReader = UrgeAnalyzer()
    /// Last 30 days of urges, oldest first.
    @Published private(set) var urges: [Urge] = []
    private var urgeReadGen: [UUID: Int] = [:]
    private var aiCache: [String: AIVerdict] = [:]   // page key → verdict
    private var inFlight: Set<String> = []
    private var linkPasses: [LinkPass] = []
    private var timer: Timer?
    private(set) var lastBrowser: Browser?

    // "Did this page arrive from another app?" tracking
    private var lastFrontApp: NSRunningApplication?
    private var arrival: (app: String, at: Date, hostBefore: String?)?
    private var lastObservedHost: String?

    static let testMode = CommandLine.arguments.contains("--scenarios") || CommandLine.arguments.contains("--snapshot")
    private static let settingsKey = testMode ? "settings.scenarios" : "settings.v1"
    private static let cacheKey = testMode ? "aiCache.scenarios" : "aiCache.v2"
    nonisolated static let supportDir: URL = {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("FocusGuard", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    private init() {
        if !Self.testMode, let data = UserDefaults.standard.data(forKey: Self.settingsKey),
           let s = try? JSONDecoder().decode(Settings.self, from: data) {
            settings = s
        } else {
            settings = Settings()
        }
        UserDefaults.standard.removeObject(forKey: "aiCache.v1")   // v1 per-domain cache (held wrong verdicts)
        if let data = UserDefaults.standard.data(forKey: Self.cacheKey),
           let c = try? JSONDecoder().decode([String: AIVerdict].self, from: data) {
            aiCache = c.filter { $0.value.date.timeIntervalSinceNow > -86_400 }
        }
        networkApplied = HostsBlocker.appliedDomains()
        reloadFeelings()
        if !Self.testMode { urges = UrgeLog.load(); UrgeLog.save(urges) }   // also prunes > 30 days
        personal.onStatusChange = { [weak self] s in self?.personalStatus = s }
        // First run: your existing corrections become its first training data.
        if personal.examples.isEmpty {
            for c in settings.corrections {
                guard let host = Domain.normalize(c.url) else { continue }
                // Old corrections didn't record what you were working on, so they're imported context-free.
                personal.add(PageInput(host: host, url: c.url, title: c.title), work: "", fromApp: false,
                             distracting: c.distracting, source: "correction", at: c.date)
            }
        }
        personal.retrain(crossValidate: true)
        _ = BlockPage.fileURL
        ai.prewarm()
        lastFrontApp = NSWorkspace.shared.frontmostApplication

        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated { self?.appActivated(app) }
        }

        if Self.testMode { return }
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer?.tolerance = 0.2
    }

    // MARK: - Derived state

    var isPaused: Bool { (settings.pausedUntil ?? .distantPast) > Date() }
    var isActive: Bool { settings.focusOn && !isPaused }
    var pauseRemaining: String { Self.remaining(until: settings.pausedUntil) }

    static func remaining(until d: Date?) -> String {
        guard let d, d > Date() else { return "" }
        let s = Int(d.timeIntervalSinceNow)
        return s >= 3600 ? "\(s / 3600)h \((s % 3600) / 60)m" : s >= 60 ? "\(s / 60):\(String(format: "%02d", s % 60))" : "\(s)s"
    }

    var menuIcon: String {
        if justBlocked { return "hand.raised.fill" }
        if !activeUnlocks.isEmpty { return "lock.open" }
        if !settings.focusOn { return settings.strict.isEmpty ? "shield.slash" : "lock.shield" }
        if isPaused { return "cup.and.saucer" }
        return "shield.lefthalf.filled"
    }

    var activeUnlocks: [(site: String, until: Date)] {
        settings.unlockedUntil.filter { $0.value > Date() }.map { ($0.key, $0.value) }.sorted { $0.site < $1.site }
    }

    var networkDomains: [String] { settings.strict + settings.blocked }
    var networkOutOfDate: Bool { !networkApplied.isEmpty && Set(networkApplied) != Set(networkDomains) }

    // MARK: - List actions

    @discardableResult func addStrict(_ raw: String) -> Bool {
        guard let d = Domain.normalize(raw), !settings.strict.contains(d) else { return false }
        settings.strict.append(d)
        settings.blocked.removeAll { $0 == d }
        settings.allowed.removeAll { $0 == d }
        return true
    }

    @discardableResult func addBlocked(_ raw: String) -> Bool {
        guard let d = Domain.normalize(raw), !settings.blocked.contains(d), !settings.strict.contains(d) else { return false }
        settings.blocked.append(d)
        settings.allowed.removeAll { $0 == d }
        return true
    }

    @discardableResult func addAllowed(_ raw: String) -> Bool {
        guard let d = Domain.normalize(raw), !settings.allowed.contains(d), !settings.strict.contains(d) else { return false }
        settings.allowed.append(d)
        settings.blocked.removeAll { $0 == d }
        return true
    }

    func removeBlocked(_ d: String) { settings.blocked.removeAll { $0 == d } }
    func removeAllowed(_ d: String) { settings.allowed.removeAll { $0 == d } }

    /// Hard-blocked sites can't be removed on impulse: removal takes effect after 24 hours.
    func requestStrictRemoval(_ d: String) { settings.pendingRemoval[d] = Date().addingTimeInterval(86_400) }
    func cancelStrictRemoval(_ d: String) { settings.pendingRemoval[d] = nil }

    func pause(minutes: Int) { settings.pausedUntil = Date().addingTimeInterval(TimeInterval(minutes * 60)); now = Date() }
    func resume() { settings.pausedUntil = nil; now = Date() }

    func contextChanged() {
        aiCache.removeAll()
        persistCache()
    }

    // MARK: - Hard-block unlocks

    static let maxUnlocksPerDay = 3

    func unlocksToday(_ site: String) -> Int {
        (settings.unlockLog[site] ?? []).filter { Calendar.current.isDateInToday($0) }.count
    }

    /// 30s, then 60s, 120s… The more you unlock, the longer you wait.
    func unlockWait(_ site: String) -> Int { 30 << min(unlocksToday(site), 4) }

    func grantUnlock(_ site: String, minutes: Int) {
        settings.unlockLog[site, default: []].append(Date())
        settings.unlockedUntil[site] = Date().addingTimeInterval(TimeInterval(minutes * 60))
        now = Date()
        lastBrowser?.redirectActiveTab(to: "https://\(site)")
    }

    func lockNow(_ site: String) { settings.unlockedUntil[site] = nil; now = Date() }

    // MARK: - Corrections ("this was wrong")

    /// Sites you said are for work, from the block page's "This is wrong" button. Each page has its own
    /// address (every Amazon product, every LinkedIn profile), so a page-only correction got you blocked
    /// again on the very next click. The pass covers the whole site for an hour.
    var workPasses: [String: Date] = [:]
    static let workPassMinutes = 60

    /// The block page's "This is wrong — it's for work": remember the page, let the site through, go back to it.
    func allowForWork(url: String, title: String, browser: Browser? = nil) {
        markWrong(url: url, title: title, shouldBlock: false)
        if let host = Domain.normalize(url) {
            workPasses[host] = Date().addingTimeInterval(Double(Self.workPassMinutes) * 60)
        }
        (browser ?? lastBrowser)?.redirectActiveTab(to: url)
    }

    /// The last page sent to the block page, in case the block page loses its address details.
    var lastBlockedPage: (url: String, title: String)?

    /// Clicking the button adds `act=wrong` to the block page's address. The app reads that address every
    /// second anyway, so this works even when the browser won't hand a focusguard:// link to the app.
    func blockPageAction(_ tabURL: String, browser: Browser?) {
        guard let hash = tabURL.split(separator: "#", maxSplits: 1).dropFirst().first else { return }
        var q: [String: String] = [:]
        for item in URLComponents(string: "x:?" + hash)?.queryItems ?? [] { q[item.name] = item.value ?? "" }
        guard q["act"] == "wrong" else { return }
        let page = q["url"].flatMap { $0.isEmpty ? nil : $0 } ?? lastBlockedPage?.url
        guard let page else { return }
        allowForWork(url: page, title: q["title"] ?? lastBlockedPage?.title ?? "", browser: browser)
    }

    func markWrong(url: String, title: String, shouldBlock: Bool) {
        guard let host = Domain.normalize(url) else { return }
        if shouldBlock { workPasses[host] = nil }
        let key = PageInput(host: host, url: url, title: "").shortURL
        settings.corrections.removeAll { PageInput(host: host, url: $0.url, title: "").shortURL == key }
        settings.corrections.append(Correction(url: url, title: title, distracting: shouldBlock))
        if settings.corrections.count > 300 { settings.corrections.removeFirst(settings.corrections.count - 300) }
        // Re-judge this site's other pages with the new example in mind.
        aiCache = aiCache.filter { !Domain.matches(Domain.normalize($0.key) ?? "", host) }
        persistCache()
        for i in activity.indices where activity[i].url == url { activity[i].corrected = true }
        appendEvalCase(url: url, title: title, distracting: shouldBlock)
        personal.add(PageInput(host: host, url: url, title: title), work: settings.work, fromApp: false,
                     distracting: shouldBlock, source: "correction")
    }

    /// Every correction is also appended to a JSONL file usable with `FocusGuard --eval`.
    private func appendEvalCase(url: String, title: String, distracting: Bool) {
        if Self.testMode { return }
        let file = Self.supportDir.appendingPathComponent("corrections.jsonl")
        let obj: [String: String] = ["url": url, "title": title, "label": distracting ? "distracting" : "focus"]
        guard let data = try? JSONSerialization.data(withJSONObject: obj),
              let line = String(data: data, encoding: .utf8).map({ $0 + "\n" }) else { return }
        if let h = try? FileHandle(forWritingTo: file) {
            h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close()
        } else {
            try? line.write(to: file, atomically: true, encoding: .utf8)
        }
    }

    // MARK: - Network block

    func setNetworkBlock(_ on: Bool) {
        networkError = nil
        do {
            try HostsBlocker.apply(domains: on ? networkDomains : [])
        } catch {
            networkError = on ? "Network block not applied (password cancelled)." : "Couldn't remove network block."
        }
        networkApplied = HostsBlocker.appliedDomains()
    }

    var launchAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            do {
                if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {}
            objectWillChange.send()
        }
    }

    func openAutomationSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Feelings

    /// Last 7 days of logged feelings, for the menu summary.
    @Published private(set) var recentFeelings: [FeelingEntry] = []

    func reloadFeelings() { recentFeelings = Self.testMode ? [] : FeelingLog.load(days: 7) }

    func logFeeling(_ e: Emotion, site: String = "", url: String = "", context: String, outcome: String, note: String = "") {
        let entry = FeelingLog.makeEntry(e, site: site, url: url, context: context, outcome: outcome,
                                         note: note, focusOn: settings.focusOn && !isPaused)
        if !Self.testMode { FeelingLog.append(entry) }
        recentFeelings.append(entry)
    }

    // MARK: - Urges

    /// Saves the last 10 minutes of what was on screen with this urge, and guesses what set it off.
    /// Repeated attempts at the same site within 3 minutes count as one urge.
    @discardableResult
    func recordUrge(site: String, url: String, kind: String, at date: Date = Date()) -> Urge {
        if let i = urgeIndex(site: site, within: 180, at: date), kind != "check-in" || urges[i].kind == "check-in" {
            urges[i].attempts += 1
            saveUrges()
            return urges[i]
        }
        let tl = recorder.timeline(before: date)
        let (sit, ev) = TriggerDetector.detect(tl, site: site, at: date)
        let u = Urge(ts: date, site: site, url: url, kind: kind, situation: sit, evidence: ev, timeline: tl)
        urges.append(u)
        saveUrges()
        readUrge(u.id)
        return u
    }

    private func urgeIndex(site: String, within secs: TimeInterval, at date: Date = Date()) -> Int? {
        urges.lastIndex { u in
            date.timeIntervalSince(u.ts) < secs && date >= u.ts.addingTimeInterval(-1) &&
            (site.isEmpty ? u.site.isEmpty : (!u.site.isEmpty && (Domain.matches(site, u.site) || Domain.matches(u.site, site))))
        }
    }

    /// Adds a feeling / thought / outcome to the most recent urge for `site` (within 15 min).
    func updateUrge(site: String, _ change: (inout Urge) -> Void) {
        guard let i = urgeIndex(site: site, within: 900) else { return }
        change(&urges[i])
        saveUrges()
        readUrge(urges[i].id)
    }

    /// Unlock window: attach to the urge that brought you here, or start one.
    func beginUnlockUrge(_ site: String) {
        guard settings.urgeRecorder, urgeIndex(site: site, within: 300) == nil else { return }
        recordUrge(site: site, url: "https://\(site)", kind: "unlock")
    }

    func finishUrge(site: String, outcome: String, feeling: Emotion?, thought: String) {
        updateUrge(site: site) { u in
            u.outcome = outcome
            if let feeling { u.emotion = feeling.rawValue }
            let t = thought.trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty { u.thought = t }
        }
    }

    /// Menu check-in: "what's in my head right now", with the timeline that led here.
    func checkIn(_ e: Emotion?, thought: String) {
        guard settings.urgeRecorder else { return }
        recordUrge(site: "", url: "", kind: "check-in")
        updateUrge(site: "") { u in
            u.outcome = "check-in"
            if let e { u.emotion = e.rawValue }
            if !thought.isEmpty { u.thought = thought }
        }
    }

    func deleteUrge(_ id: UUID) { urges.removeAll { $0.id == id }; saveUrges() }
    func deleteAllUrges() { urges = []; recorder.reset(); saveUrges() }

    private func saveUrges() { if !Self.testMode { UrgeLog.save(urges) } }

    /// The on-device model's read: what you were likely escaping. Re-run when you add a feeling or thought.
    private func readUrge(_ id: UUID) {
        guard !Self.testMode, urgeReader.isAvailable else { return }
        urgeReadGen[id, default: 0] += 1
        let gen = urgeReadGen[id]!
        Task { @MainActor [weak self] in
            guard let self, let u = self.urges.first(where: { $0.id == id }),
                  let (sit, text) = await self.urgeReader.read(u),
                  self.urgeReadGen[id] == gen, let i = self.urges.firstIndex(where: { $0.id == id }) else { return }
            self.urges[i].insight = text
            // Your own words outrank the pattern; without them, keep what the recorder saw.
            if !self.urges[i].thought.isEmpty && sit != .unknown { self.urges[i].situation = sit }
            self.saveUrges()
        }
    }

    /// focusguard://unlock?site=x.com   focusguard://wrong?url=…&title=…
    func handle(url: URL) {
        var q: [String: String] = [:]
        for item in URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [] { q[item.name] = item.value ?? "" }
        switch url.host() {
        case "unlock":
            if let site = q["site"], settings.strict.contains(site) { UnlockWindow.show(site: site) }
        case "wrong":
            if let page = q["url"], !page.isEmpty { allowForWork(url: page, title: q["title"] ?? "") }
        case "feel":
            if let e = q["e"].flatMap(Emotion.init(rawValue:)) {
                logFeeling(e, site: q["site"] ?? "", url: q["url"] ?? "", context: q["ctx"] ?? "block", outcome: "blocked")
                updateUrge(site: q["site"] ?? "") { $0.emotion = e.rawValue }
            }
        case "thought":
            let t = (q["t"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty { updateUrge(site: q["site"] ?? "") { $0.thought = String(t.prefix(1000)) } }
        case "review":
            UrgeReview.show()
        default: break
        }
    }

    // MARK: - Core loop

    private func appActivated(_ app: NSRunningApplication?) {
        defer { lastFrontApp = app }
        guard let app, let bid = app.bundleIdentifier, Browser.from(bundleID: bid) != nil,
              let prev = lastFrontApp, let pbid = prev.bundleIdentifier,
              Browser.from(bundleID: pbid) == nil, pbid != Bundle.main.bundleIdentifier else { return }
        arrival = (prev.localizedName ?? "another app", Date(), lastObservedHost)
    }

    private func rollDay() {
        let today = Self.today
        guard settings.statsDay != today else { return }
        settings.statsDay = today
        settings.blockedToday = 0
        settings.aiCallsToday = 0
        settings.attempts = [:]
        settings.unlockLog = settings.unlockLog.mapValues { $0.filter { Calendar.current.isDateInToday($0) } }
    }

    private func tick() {
        let date = Date()
        let front = NSWorkspace.shared.frontmostApplication
        var sampled = false
        defer { if !sampled && settings.urgeRecorder { recorder.sample(app: front, at: date) } }
        rollDay()
        if settings.pausedUntil != nil || !settings.unlockedUntil.isEmpty { now = date }
        if let p = settings.pausedUntil, p <= date { settings.pausedUntil = nil }
        if settings.unlockedUntil.contains(where: { $0.value <= date }) {
            settings.unlockedUntil = settings.unlockedUntil.filter { $0.value > date }
        }
        for (site, when) in settings.pendingRemoval where when <= date {
            settings.strict.removeAll { $0 == site }
            settings.pendingRemoval[site] = nil
        }
        linkPasses.removeAll { $0.until <= date }
        if let a = arrival, date.timeIntervalSince(a.at) > 10 { arrival = nil }

        guard settings.focusOn || !settings.strict.isEmpty else { if current != nil { current = nil }; return }

        guard let app = NSWorkspace.shared.frontmostApplication,
              let bid = app.bundleIdentifier,
              let browser = Browser.from(bundleID: bid) else { return }
        lastBrowser = browser

        let tab: TabInfo?
        switch browser.activeTab() {
        case .failure(.notPermitted):
            if permissionNeeded != browser { permissionNeeded = browser }
            return
        case .failure:
            return
        case .success(let t):
            if permissionNeeded == browser { permissionNeeded = nil }
            tab = t
        }

        if let tab, BlockPage.isBlockPage(tab.url) { blockPageAction(tab.url, browser: browser) }
        if let tab, settings.urgeRecorder {
            if BlockPage.isBlockPage(tab.url) {
                recorder.sample(app: app, title: "Blocked", host: "focus-guard-block-page", at: date)
            } else {
                recorder.sample(app: app, title: tab.title, host: Domain.normalize(tab.url) ?? "", at: date)
            }
            sampled = true
        }
        guard let tab, !BlockPage.isBlockPage(tab.url),
              let url = URL(string: tab.url),
              let scheme = url.scheme, scheme == "http" || scheme == "https",
              var host = url.host()?.lowercased() else { return }
        if host.hasPrefix("www.") { host.removeFirst(4) }

        var arrivedFrom: String?
        if let a = arrival, host != a.hostBefore {
            arrivedFrom = a.app
            arrival = nil
        }
        lastObservedHost = host

        let page = PageInput(host: host, url: tab.url, title: tab.title)
        let decision = decide(page, arrivedFrom: arrivedFrom)
        let cur = Current(host: host, url: tab.url, title: tab.title, browser: browser.name, decision: decision)
        if current != cur { current = cur }

        let shouldBlock = decision.verdict == .distracting
        log(page, decision: decision, blocked: shouldBlock)

        if shouldBlock {
            var info = BlockPage.Info(host: host, url: tab.url, title: tab.title, reason: decision.reason)
            if decision.source == .strict {
                let site = Domain.firstMatch(host, in: settings.strict) ?? host
                settings.attempts[site, default: 0] += 1
                info.strictSite = site
                info.attempts = settings.attempts[site] ?? 1
                info.unlocksLeft = Self.maxUnlocksPerDay - unlocksToday(site)
                info.wait = unlockWait(site)
            } else {
                info.canCorrect = decision.source == .ai || decision.source == .rule
            }
            // Real urges (not the AI's judgement calls) get the last 10 minutes saved with them.
            if settings.urgeRecorder, decision.source == .strict || decision.source == .yourList
                || (decision.source == .rule && decision.detail == "feed or homepage") {
                let u = recordUrge(site: info.strictSite ?? host, url: tab.url,
                                   kind: decision.source == .strict ? "hard block" : "blocked", at: date)
                info.situation = u.situation.label
                info.evidence = u.evidence
                info.plan = settings.plans[u.situation.rawValue] ?? ""
            }
            if info.canCorrect { lastBlockedPage = (tab.url, tab.title) }
            browser.redirectActiveTab(to: BlockPage.url(info))
            settings.blockedToday += 1
            flash()
        }
    }

    func decide(_ p: PageInput, arrivedFrom: String?) -> Decision {
        if let m = Domain.firstMatch(p.host, in: settings.allowed) {
            return Decision(verdict: .focus, source: .allowList, detail: m, reason: "\(m) is on your never-block list")
        }

        // 1. Hard block — always on, even when Focus is off or on a break.
        if let site = Domain.firstMatch(p.host, in: settings.strict) {
            if let u = settings.unlockedUntil[site], u > Date() {
                return Decision(verdict: .focus, source: .unlocked, reason: "Unlocked for \(Self.remaining(until: u))")
            }
            if passCovers(p) {
                return Decision(verdict: .focus, source: .linkPass, reason: "Link pass: only this post, not the feed")
            }
            if settings.linkPasses, let from = arrivedFrom, ContentLinks.isContentLink(p, site: site) {
                grantPass(p, minutes: 15)
                return Decision(verdict: .focus, source: .linkPass,
                                reason: "Opened from \(from) — you can read this post, nothing else on \(site)")
            }
            return Decision(verdict: .distracting, source: .strict, detail: site, reason: "\(site) is hard-blocked")
        }

        guard isActive else {
            return Decision(verdict: .unknown, source: .off, reason: isPaused ? "On a break" : "Focus is off")
        }

        if let m = Domain.firstMatch(p.host, in: settings.blocked) {
            return Decision(verdict: .distracting, source: .yourList, detail: m, reason: "\(m) is on your block list")
        }

        let key = p.shortURL
        if let c = settings.corrections.last(where: { PageInput(host: p.host, url: $0.url, title: "").shortURL == key }) {
            return Decision(verdict: c.distracting ? .distracting : .focus, source: .correction,
                            reason: "You marked this page as \(c.distracting ? "distracting" : "fine")")
        }
        if let until = workPasses.first(where: { Domain.matches(p.host, $0.key) })?.value, until > Date() {
            return Decision(verdict: .focus, source: .correction,
                            reason: "You said this site is for work. Allowed for \(Self.remaining(until: until))")
        }
        if passCovers(p) {
            return Decision(verdict: .focus, source: .linkPass, reason: "Link pass: opened from another app")
        }

        if let r = Rules.verdict(for: p) {
            return Decision(verdict: r.distracting ? .distracting : .focus, source: .rule, detail: r.kind, reason: r.reason)
        }

        if settings.linkPasses, let from = arrivedFrom {
            grantPass(p, minutes: 30)
            return Decision(verdict: .focus, source: .linkPass,
                            reason: "Opened from \(from) — this page is allowed; browsing on from it is judged normally")
        }

        guard settings.aiEnabled else { return Decision(verdict: .unknown, source: .aiOff) }

        if settings.personalModel, let pred = personal.predict(p, work: settings.work, fromApp: arrivedFrom != nil), pred.confident {
            let distracting = pred.pDistracting >= 0.5
            let sure = Int((distracting ? pred.pDistracting : 1 - pred.pDistracting) * 100)
            var reason = "\(sure)% sure this is \(distracting ? "a distraction" : "fine") for what you're working on"
            if let n = pred.nearest, pred.nearestSim > 0.5, n.distracting == distracting {
                reason += ", like “\(n.title.isEmpty ? n.url : n.title)” which you marked \(n.distracting ? "distracting" : "fine")"
            }
            return Decision(verdict: distracting ? .distracting : .focus, source: .personal,
                            detail: String(format: "p=%.2f", pred.pDistracting), reason: reason)
        }

        if let v = cachedVerdict(for: p) {
            return Decision(verdict: v.distracting ? .distracting : .focus, source: .ai, detail: v.category, reason: v.reason)
        }
        if !inFlight.contains(key) && ai.isAvailable {
            inFlight.insert(key)
            settings.aiCallsToday += 1
            let goal = settings.goal, work = settings.work
            let examples = relevantExamples(for: p.host)
            Task { [weak self] in
                guard let self else { return }
                let v = await self.ai.classify(p, goal: goal, work: work, examples: examples)
                self.inFlight.remove(key)
                // On failure, remember "focus" for 10 min so we don't hammer the model.
                self.aiCache[key] = v ?? AIVerdict(distracting: false, category: "unknown",
                                                    reason: "The model couldn't judge this page; allowed for now.",
                                                    date: Date().addingTimeInterval(-86_400 + 600))
                self.persistCache()
                self.tick()   // act immediately instead of waiting for the next second
            }
        }
        return Decision(verdict: ai.isAvailable ? .checking : .unknown, source: .ai,
                        reason: ai.isAvailable ? "Asking the on-device model…" : ai.statusText)
    }

    /// Page-level cache, with a host-level shortcut once a site has consistently been a work site.
    private func cachedVerdict(for p: PageInput) -> AIVerdict? {
        if let v = aiCache[p.shortURL], v.date.timeIntervalSinceNow > -86_400 { return v }
        let sameHost = aiCache.filter { $0.key.hasPrefix(p.host + "/") && $0.value.date.timeIntervalSinceNow > -86_400 }.map(\.value)
        let workKinds: Set<String> = ["work tool or document", "reference or docs", "search"]
        if sameHost.count >= 3, sameHost.allSatisfy({ !$0.distracting && workKinds.contains($0.category) }) {
            return AIVerdict(distracting: false, category: sameHost[0].category,
                             reason: "\(p.host) has consistently been a work site", date: Date())
        }
        return nil
    }

    private func relevantExamples(for host: String) -> [Correction] {
        let same = settings.corrections.filter { Domain.matches(Domain.normalize($0.url) ?? "", host) }
        let others = settings.corrections.filter { !same.contains($0) }
        return Array(others.suffix(8) + same.suffix(6))
    }

    private func grantPass(_ p: PageInput, minutes: Int) {
        let path = URLComponents(string: p.url)?.path ?? "/"
        linkPasses.append(LinkPass(host: p.host, pathPrefix: path, until: Date().addingTimeInterval(TimeInterval(minutes * 60))))
    }

    private func passCovers(_ p: PageInput) -> Bool {
        let path = URLComponents(string: p.url)?.path ?? "/"
        return linkPasses.contains { $0.host == p.host && $0.until > Date() && path.hasPrefix($0.pathPrefix) }
    }

    private func log(_ p: PageInput, decision: Decision, blocked: Bool) {
        if decision.verdict == .checking { return }
        let rec = DecisionRecord(decision)
        if let first = activity.first, first.url == p.url, !blocked {
            if first.decision != rec { activity[0].decision = rec }
            return
        }
        activity.insert(ActivityEntry(host: p.host, url: p.url, title: p.title, decision: rec,
                                      blocked: blocked, date: Date()), at: 0)
        // Rules' and Apple model's verdicts are weak training labels; your corrections outweigh them.
        if (decision.source == .ai || decision.source == .rule), decision.verdict == .focus || decision.verdict == .distracting,
           !decision.detail.isEmpty, decision.detail != "unknown" {
            personal.add(p, work: settings.work, fromApp: false, distracting: decision.verdict == .distracting,
                         source: decision.source == .ai ? "ai" : "rule")
        }
        if activity.count > 80 { activity.removeLast(activity.count - 80) }
    }

    /// Test-only: fills the activity log so the UI can be rendered offscreen.
    func seedActivityForSnapshot() {
        let samples: [(String, String, Decision, Bool)] = [
            ("https://x.com/home", "Home / X", Decision(verdict: .distracting, source: .strict, reason: "x.com is hard-blocked"), true),
            ("https://www.reddit.com/r/LocalLLaMA/comments/a/bench/", "Benchmarking small models : r/LocalLLaMA",
             Decision(verdict: .focus, source: .ai, detail: "specific article, thread or video", reason: "Thread about benchmarking small models — related to your work."), false),
            ("https://music.youtube.com/", "YouTube Music", Decision(verdict: .focus, source: .ai, detail: "other", reason: "Music streaming in the background."), false),
            ("https://docs.google.com/document/d/1/edit", "Q4 plan - Google Docs", Decision(verdict: .focus, source: .rule, detail: "work tool or document", reason: "docs.google.com is a work tool"), false),
        ]
        for (u, t, d, b) in samples.reversed() {
            activity.insert(ActivityEntry(host: Domain.normalize(u) ?? "", url: u, title: t, decision: DecisionRecord(d), blocked: b, date: Date()), at: 0)
        }
    }

    /// Test-only: sample urges for rendering the review window.
    func seedUrgesForSnapshot() {
        let now = Date()
        func seg(_ minsAgo: Double, _ len: Double, _ app: String, _ title: String, host: String = "", typing: Int = 0) -> Segment {
            Segment(start: now.addingTimeInterval(-minsAgo * 60), end: now.addingTimeInterval(-(minsAgo - len) * 60),
                    app: app, title: title, host: host, typingSecs: typing, activeSecs: Int(len * 50))
        }
        urges = [
            Urge(ts: now.addingTimeInterval(-26 * 3600), site: "x.com", url: "https://x.com/home", kind: "hard block",
                 emotion: "anxious", thought: "the investor update is due and I don't know what to say about churn",
                 outcome: "rode it out", situation: .stuck,
                 evidence: "You'd been in Google Chrome (“Investor update – Google Docs”) for 9 min; typing stopped 2 min before.",
                 insight: "You were escaping not knowing how to frame the churn number — the hard sentence, not the whole update.",
                 timeline: [seg(10, 4, "Google Chrome", "Investor update – Google Docs", host: "docs.google.com", typing: 140),
                            seg(6, 4, "Google Chrome", "Investor update – Google Docs", host: "docs.google.com", typing: 60),
                            seg(2, 2, "Google Chrome", "Investor update – Google Docs", host: "docs.google.com", typing: 0)]),
            Urge(ts: now.addingTimeInterval(-5 * 3600), site: "instagram.com", url: "https://instagram.com", kind: "hard block",
                 emotion: "bored", outcome: "blocked", situation: .message,
                 evidence: "You were in Slack just before (40 s).",
                 timeline: [seg(8, 6, "Xcode", "UrgeReview.swift", typing: 200), seg(1.5, 0.7, "Slack", "#eng-evals")]),
            Urge(ts: now.addingTimeInterval(-40 * 60), site: "x.com", url: "https://x.com/home", kind: "hard block", attempts: 3,
                 emotion: "tired", outcome: "unlocked 5 min", situation: .finished,
                 evidence: "A call in zoom.us ended 3 min before.",
                 timeline: [seg(10, 7, "zoom.us", "Zoom Meeting"), seg(3, 3, "Google Chrome", "Inbox", host: "mail.google.com")]),
        ]
        settings.plans[Situation.stuck.rawValue] = "write the next sentence badly"
    }

    private func flash() {
        justBlocked = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in self?.justBlocked = false }
    }

    private static var today: String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date())
    }

    private func persist() {
        if let d = try? JSONEncoder().encode(settings) { UserDefaults.standard.set(d, forKey: Self.settingsKey) }
    }

    private func persistCache() {
        if let d = try? JSONEncoder().encode(aiCache) { UserDefaults.standard.set(d, forKey: Self.cacheKey) }
    }
}
