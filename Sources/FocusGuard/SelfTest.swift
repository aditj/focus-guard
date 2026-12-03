import Foundation

/// `FocusGuard --selftest`            quick smoke test of the pipeline.
/// `FocusGuard --eval cases.jsonl [--model-only]`  accuracy of model variants on labeled pages.
enum SelfTest {
    @MainActor static func runIfRequested() {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--eval"), i + 1 < args.count {
            Task { @MainActor in
                await eval(path: args[i + 1], modelOnly: args.contains("--model-only"))
                exit(0)
            }
        } else if let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count, args.contains("review") {
            DispatchQueue.main.async { Snapshot.runReview(out: args[i + 1]) }
        } else if let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count {
            if let t = args.firstIndex(of: "--tab"), t + 1 < args.count, let tab = MenuTab(rawValue: args[t + 1]) { MenuView.initialTab = tab }
            DispatchQueue.main.async { Snapshot.run(out: args[i + 1]) }
        } else if args.contains("--personal-eval") {
            Task { @MainActor in
                personalEval()
                exit(0)
            }
        } else if let i = args.firstIndex(of: "--feelings") {
            let days = (i + 1 < args.count) ? Int(args[i + 1]) : nil
            print(FeelingLog.report(FeelingLog.load(days: days)))
            exit(0)
        } else if let i = args.firstIndex(of: "--urges") {
            let days = (i + 1 < args.count) ? Int(args[i + 1]) : nil
            let cutoff = Date().addingTimeInterval(-Double(days ?? 30) * 86_400)
            let s = AppState.shared.settings
            print(UrgeLog.report(UrgeLog.load().filter { $0.ts >= cutoff }, plans: s.plans))
            exit(0)
        } else if args.contains("--scenarios") {
            Task { @MainActor in
                await Scenarios.run()
                exit(0)
            }
        } else if args.contains("--selftest") {
            Task { @MainActor in
                await eval(path: nil, modelOnly: false)
                exit(0)
            }
        }
    }

    struct Case: Decodable { var url: String; var title: String; var label: String }

    static let evalWork = "Building AI evaluation benchmarks and a macOS menu bar app in Swift"

    @MainActor static func eval(path: String?, modelOnly: Bool) async {
        var cases: [Case] = []
        if let path, let text = try? String(contentsOfFile: path, encoding: .utf8) {
            cases = text.split(separator: "\n").compactMap { try? JSONDecoder().decode(Case.self, from: Data($0.utf8)) }
        } else {
            cases = [Case(url: "https://docs.google.com/document/d/1/edit", title: "Social media plan - Google Docs", label: "focus"),
                     Case(url: "https://www.reddit.com/", title: "Reddit", label: "distracting"),
                     Case(url: "https://github.com/a/b/pull/1", title: "Fix bug", label: "focus")]
        }

        let variants: [(String, AIClassifier.Config, Bool)] = modelOnly || path == nil
            ? [("new (model only)", .init(), false)]
            : [("v1: domain+title, tagging model", .init(useCase: .contentTagging, reasoning: false, fullContext: false, decomposed: false), false),
               ("v2 + rules layer", .init(useCase: .contentTagging, reasoning: true, fullContext: true, decomposed: false), true),
               ("v3 decomposed, tagging (model only)", .init(useCase: .contentTagging), false),
               ("v3 decomposed, general (model only)", .init(useCase: .general), false),
               ("v3 decomposed, general + rules layer", .init(useCase: .general), true),
               ("v3 decomposed, tagging + rules layer", .init(useCase: .contentTagging), true)]

        let goal = Settings().goal
        for (name, cfg, withRules) in variants {
            let ai = AIClassifier(config: cfg)
            if !ai.isAvailable { print("AI unavailable: \(ai.statusText)"); return }
            var correct = 0, ms: [Double] = [], misses: [String] = []
            for c in cases {
                let host = Domain.normalize(c.url) ?? ""
                let page = PageInput(host: host, url: c.url, title: c.title)
                var distracting: Bool?
                var why = ""
                if withRules, let r = Rules.verdict(for: page) {
                    distracting = r.distracting; why = "rule: " + r.reason
                } else {
                    let t0 = Date()
                    let v = await ai.classify(page, goal: goal, work: evalWork)
                    ms.append(Date().timeIntervalSince(t0) * 1000)
                    distracting = v?.distracting
                    why = v.map { "\($0.category) — \($0.reason)" } ?? "error"
                }
                let got = (distracting ?? false) ? "distracting" : "focus"
                if got == c.label { correct += 1 } else { misses.append("   ✗ \(page.shortURL)  [\(c.title.prefix(50))]  want \(c.label), got \(got): \(why.prefix(110))") }
            }
            ms.sort()
            let p50 = ms.isEmpty ? 0 : ms[ms.count / 2]
            print(String(format: "\n%@\n   accuracy %d/%d (%.0f%%)   model calls %d   median %.0f ms",
                         name, correct, cases.count, 100 * Double(correct) / Double(max(cases.count, 1)), ms.count, p50))
            misses.forEach { print($0) }
        }
    }

    // MARK: - Personal model

    /// Trains the personal model on one labeled set and tests it on pages it has never seen.
    @MainActor static func personalEval() {
        func load(_ path: String) -> [Case] {
            guard let t = try? String(contentsOfFile: path, encoding: .utf8) else { return [] }
            return t.split(separator: "\n").compactMap { try? JSONDecoder().decode(Case.self, from: Data($0.utf8)) }
        }
        func page(_ c: Case) -> PageInput { PageInput(host: Domain.normalize(c.url) ?? "", url: c.url, title: c.title) }

        let train = load("eval/cases.jsonl"), test = load("eval/holdout.jsonl")
        let m = PersonalModel(file: nil)
        guard m.isAvailable else { print("Sentence embeddings unavailable"); return }
        for c in train { m.add(page(c), work: evalWork, fromApp: false, distracting: c.label == "distracting", source: "correction") }
        m.trainNow()
        var right = 0, confident = 0, confidentRight = 0
        for c in test {
            guard let p = m.predict(page(c), work: evalWork, fromApp: false) else { continue }
            let ok = (p.pDistracting > 0.5) == (c.label == "distracting")
            right += ok ? 1 : 0
            if p.confident { confident += 1; confidentRight += ok ? 1 : 0 }
            print("\(ok ? "✓" : "✗") \(String(format: "%.2f", p.pDistracting)) \(p.confident ? "sure  " : "unsure") \(c.title.prefix(60))")
        }
        print("\nTrained on \(train.count) pages, tested on \(test.count) unseen pages")
        print("All predictions: \(right)/\(test.count)")
        print("Confident (would decide without Apple's model): \(confident)/\(test.count), of which correct \(confidentRight)")

        print("\n— Context: the same kind of page, judged by what you're working on")
        let r = contextCheck()
        for line in r.lines { print(line) }
        print(r.passed ? "Context check passed" : "Context check FAILED")
    }

    /// LinkedIn profiles are work while hiring and a distraction while coding.
    @MainActor static func contextCheck() -> (passed: Bool, lines: [String]) {
        let hiring = "Hiring senior machine learning engineers for my team"
        let coding = "Building a macOS menu bar app in Swift"
        let m = PersonalModel(file: nil)
        func add(_ url: String, _ title: String, _ work: String, _ distracting: Bool, _ src: String = "correction") {
            m.add(PageInput(host: Domain.normalize(url) ?? "", url: url, title: title), work: work, fromApp: false, distracting: distracting, source: src)
        }
        for w in [hiring, coding] {
            add("https://docs.google.com/document/d/1/edit", "Q4 plan - Google Docs", w, false, "rule")
            add("https://github.com/a/b/pull/1", "Fix crash on launch by a · Pull Request #1", w, false, "rule")
            add("https://www.youtube.com/watch?v=x", "Top 10 football goals of 2026 - YouTube", w, true, "ai")
            add("https://www.espn.com/nba/", "NBA scores and highlights - ESPN", w, true, "ai")
            add("https://www.linkedin.com/feed/", "Feed | LinkedIn", w, true)
        }
        add("https://www.linkedin.com/in/priya-sharma-12/", "Priya Sharma - Machine Learning Engineer at Meta | LinkedIn", hiring, false)
        add("https://www.linkedin.com/in/marco-rossi/", "Marco Rossi - Research Scientist at DeepMind | LinkedIn", hiring, false)
        add("https://www.linkedin.com/in/priya-sharma-12/", "Priya Sharma - Machine Learning Engineer at Meta | LinkedIn", coding, true)
        add("https://www.linkedin.com/in/marco-rossi/", "Marco Rossi - Research Scientist at DeepMind | LinkedIn", coding, true)
        m.trainNow()
        let unseen = PageInput(host: "linkedin.com", url: "https://www.linkedin.com/in/wei-chen-ml/", title: "Wei Chen - Applied Scientist at Amazon | LinkedIn")
        var lines: [String] = [], passed = true
        for (w, wantDistracting) in [(hiring, false), (coding, true)] {
            let p = m.predict(unseen, work: w, fromApp: false)
            let ok = p.map { ($0.pDistracting > 0.5) == wantDistracting } ?? false
            passed = passed && ok
            lines.append("\(ok ? "✓" : "✗") unseen profile while “\(w)” → \(p.map { String(format: "%.2f distracting", $0.pDistracting) } ?? "no prediction")")
        }
        return (passed, lines)
    }
}
