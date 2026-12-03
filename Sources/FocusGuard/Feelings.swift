import Foundation

/// What you were feeling when the urge hit. Naming it ("affect labeling") takes some of the
/// pull out of it, and the log shows which feelings drive which sites, at which times.
enum Emotion: String, CaseIterable, Codable, Identifiable {
    case bored, anxious, stressed, tired, avoiding, curious, lonely, other
    var id: String { rawValue }
    var emoji: String {
        switch self {
        case .bored: "😐"; case .anxious: "😰"; case .stressed: "😤"; case .tired: "😴"
        case .avoiding: "🙈"; case .curious: "🤔"; case .lonely: "🫥"; case .other: "💭"
        }
    }
    var label: String { self == .avoiding ? "avoiding something" : rawValue }
}

/// One line of `feelings.jsonl`. Plain JSON so it can be analysed with anything (pandas, jq, a spreadsheet).
struct FeelingEntry: Codable {
    var ts: Date
    var emotion: String
    var site: String       // host, or "" for a check-in from the menu
    var url: String
    var context: String    // "urge" (hard-block page), "block" (focus block page), "unlock", "check-in"
    var outcome: String    // e.g. "blocked", "rode it out", "unlocked 5 min", "kept locked", "gave up"
    var note: String       // unlock reason, if any
    var hour: Int
    var weekday: String
    var focusOn: Bool
}

enum FeelingLog {
    nonisolated static let file = AppState.supportDir.appendingPathComponent("feelings.jsonl")

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = .sortedKeys; return e
    }()
    private static let decoder: JSONDecoder = {
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d
    }()

    static func makeEntry(_ e: Emotion, site: String, url: String, context: String, outcome: String,
                          note: String = "", focusOn: Bool, at date: Date = Date()) -> FeelingEntry {
        let f = DateFormatter(); f.dateFormat = "EEE"; f.locale = Locale(identifier: "en_US_POSIX")
        return FeelingEntry(ts: date, emotion: e.rawValue, site: site, url: url, context: context, outcome: outcome,
                            note: note, hour: Calendar.current.component(.hour, from: date),
                            weekday: f.string(from: date), focusOn: focusOn)
    }

    static func append(_ entry: FeelingEntry, to url: URL = file) {
        guard let data = try? encoder.encode(entry) else { return }
        let line = data + Data("\n".utf8)
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile(); h.write(line); try? h.close()
        } else {
            try? line.write(to: url, options: .atomic)
        }
    }

    static func load(from url: URL = file, days: Int? = nil) -> [FeelingEntry] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        let all = text.split(separator: "\n").compactMap { try? decoder.decode(FeelingEntry.self, from: Data($0.utf8)) }
        guard let days else { return all }
        let cutoff = Date().addingTimeInterval(-Double(days) * 86_400)
        return all.filter { $0.ts >= cutoff }
    }

    /// Short summary for the menu, e.g. "😐 bored 6 · 😰 anxious 3 · most often 3–5 pm".
    static func summary(_ entries: [FeelingEntry]) -> String? {
        guard !entries.isEmpty else { return nil }
        let counts = Dictionary(grouping: entries, by: \.emotion).mapValues(\.count).sorted { $0.value > $1.value }
        let top = counts.prefix(3).map { k, n in "\(Emotion(rawValue: k)?.emoji ?? "") \(Emotion(rawValue: k)?.label ?? k) \(n)" }
        var s = top.joined(separator: " · ")
        if let peak = peakWindow(entries) { s += " · most often \(peak)" }
        return s
    }

    /// The 2-hour window with the most entries.
    static func peakWindow(_ entries: [FeelingEntry]) -> String? {
        guard entries.count >= 3 else { return nil }
        let byHour = Dictionary(grouping: entries, by: \.hour).mapValues(\.count)
        // Window total first; ties go to the window that starts at the busier hour.
        func score(_ h: Int) -> Int { ((byHour[h] ?? 0) + (byHour[(h + 1) % 24] ?? 0)) * 1000 + (byHour[h] ?? 0) }
        let best = (0..<24).max { score($0) < score($1) } ?? 0
        func h(_ x: Int) -> String { let x = x % 24; return x == 0 ? "12 am" : x < 12 ? "\(x) am" : x == 12 ? "12 pm" : "\(x - 12) pm" }
        return "\(h(best))–\(h(best + 2))"
    }

    /// Full post-hoc report, printed by `FocusGuard --feelings [days]`.
    static func report(_ entries: [FeelingEntry]) -> String {
        guard !entries.isEmpty else { return "No feelings logged yet. Pick one on a block page, in the unlock window, or in the menu." }
        var out = ["\(entries.count) entries, \(entries.first!.ts.formatted(date: .abbreviated, time: .omitted)) → \(entries.last!.ts.formatted(date: .abbreviated, time: .omitted))", ""]
        func pad(_ s: String, _ n: Int) -> String { s.padding(toLength: n, withPad: " ", startingAt: 0) }
        func top(_ v: [FeelingEntry], _ key: (FeelingEntry) -> String) -> String {
            Dictionary(grouping: v, by: key).mapValues { $0.count }.sorted { $0.value > $1.value }
                .prefix(3).map { "\($0.key) \($0.value)" }.joined(separator: ", ")
        }
        func table(_ title: String, _ detail: String, by key: (FeelingEntry) -> String,
                   show: (FeelingEntry) -> String = { $0.emotion }) {
            out.append(pad(title, 28) + pad("n", 5) + detail)
            for (k, v) in Dictionary(grouping: entries, by: key).sorted(by: { $0.value.count > $1.value.count }) {
                out.append(pad("  " + k, 28) + pad("\(v.count)", 5) + top(v, show))
            }
            out.append("")
        }
        table("By feeling", "top sites", by: { e in (Emotion(rawValue: e.emotion)?.emoji ?? "") + " " + e.emotion },
              show: { $0.site.isEmpty ? "(check-in)" : $0.site })
        table("By site", "top feelings", by: { $0.site.isEmpty ? "(check-in)" : $0.site })
        table("By outcome", "top feelings", by: { $0.outcome })
        table("By time of day", "top feelings", by: { e in
            switch e.hour { case 5..<12: "morning (5–12)"; case 12..<17: "afternoon (12–5)"; case 17..<22: "evening (5–10)"; default: "night (10–5)" }
        })
        table("By weekday", "top feelings", by: { $0.weekday })
        if let p = peakWindow(entries) { out.append("Peak 2-hour window: \(p)") }
        out.append("Raw data: \(file.path)")
        return out.joined(separator: "\n")
    }
}
