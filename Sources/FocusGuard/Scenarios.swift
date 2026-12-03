import Foundation

/// `FocusGuard --scenarios` — end-to-end checks of the decision flow (uses throwaway settings).
enum Scenarios {
    @MainActor static func run() async {
        let s = AppState.shared
        s.settings = Settings()
        s.settings.work = "Building AI evaluation benchmarks and a macOS menu bar app in Swift"
        var fails = 0
        func check(_ name: String, _ url: String, from: String? = nil, title: String = "", expect: Verdict, source: DecisionSource? = nil) {
            let host = Domain.normalize(url) ?? ""
            let d = s.decide(PageInput(host: host, url: url, title: title), arrivedFrom: from)
            let ok = d.verdict == expect && (source == nil || d.source == source)
            if !ok { fails += 1 }
            print("\(ok ? "✓" : "✗") \(name.padding(toLength: 52, withPad: " ", startingAt: 0)) → \(d.label) via \(d.source.label): \(d.reason)")
        }

        print("— Hard block (x.com, instagram.com)")
        check("x.com home", "https://x.com/home", expect: .distracting, source: .strict)
        check("x.com post typed in the browser", "https://x.com/sama/status/1234567890", expect: .distracting, source: .strict)
        check("x.com post opened from Slack", "https://x.com/sama/status/1234567890", from: "Slack", expect: .focus, source: .linkPass)
        check("…same post again (tab switch)", "https://x.com/sama/status/1234567890", expect: .focus, source: .linkPass)
        check("…its photo view", "https://x.com/sama/status/1234567890/photo/1", expect: .focus, source: .linkPass)
        check("…then clicking another post", "https://x.com/someone/status/999", expect: .distracting, source: .strict)
        check("…then the profile", "https://x.com/sama", expect: .distracting, source: .strict)
        check("x.com profile opened from Slack", "https://x.com/sama", from: "Slack", expect: .distracting, source: .strict)
        check("instagram reel from Messages", "https://www.instagram.com/reel/Cabc123/", from: "Messages", expect: .focus, source: .linkPass)
        check("instagram explore", "https://www.instagram.com/explore/", expect: .distracting, source: .strict)
        s.settings.focusOn = false
        check("x.com while Focus is OFF", "https://x.com/home", expect: .distracting, source: .strict)
        s.settings.focusOn = true
        s.pause(minutes: 5)
        check("x.com while on a break", "https://x.com/home", expect: .distracting, source: .strict)
        check("reddit while on a break", "https://www.reddit.com/", expect: .unknown, source: .off)
        s.resume()
        s.grantUnlock("x.com", minutes: 5)
        check("x.com after mindful unlock", "https://x.com/home", expect: .focus, source: .unlocked)
        s.lockNow("x.com")
        print("   unlock waits today: \(s.unlockWait("x.com"))s next, \(s.unlocksToday("x.com")) used")

        print("— Smart blocking")
        check("Google Doc about social media", "https://docs.google.com/document/d/1/edit", title: "Social media plan - Google Docs", expect: .focus, source: .rule)
        check("reddit front page", "https://www.reddit.com/", expect: .distracting, source: .rule)
        check("reddit front page opened from Slack", "https://www.reddit.com/", from: "Slack", expect: .distracting, source: .rule)
        check("reddit thread opened from Slack", "https://www.reddit.com/r/nba/comments/q/game_thread/", from: "Slack", title: "GAME THREAD", expect: .focus, source: .linkPass)
        check("YouTube home", "https://www.youtube.com/", expect: .distracting, source: .rule)
        check("YouTube Music", "https://music.youtube.com/watch?v=abc", title: "Lofi beats - YouTube Music", expect: .focus, source: .rule)
        check("Spotify web player", "https://open.spotify.com/playlist/37i9dQZF1DX8NTLI2TtZa6", expect: .focus, source: .rule)
        check("Apple Music", "https://music.apple.com/us/browse", expect: .focus, source: .rule)

        print("— Corrections")
        s.markWrong(url: "https://www.espn.com/nba/story/_/id/1/ai-analytics", title: "How NBA teams use AI analytics", shouldBlock: false)
        check("corrected page is now allowed", "https://www.espn.com/nba/story/_/id/1/ai-analytics", title: "How NBA teams use AI analytics", expect: .focus, source: .correction)

        let correctionsBefore = s.settings.corrections
        let clicked = BlockPage.url(BlockPage.Info(host: "amazon.in", url: "https://www.amazon.in/Filament/dp/B0B1LX44DL",
                                                   title: "Filament", reason: "Shopping", canCorrect: true)) + "&act=wrong"
        s.blockPageAction(clicked, browser: nil)   // nil: never touch a real browser in tests
        check("block page button: another product on the same site is allowed", "https://www.amazon.in/Other-Filament/dp/B0G5GNKTY4",
              title: "Other filament", expect: .focus, source: .correction)
        check("…and its subdomains", "https://smile.amazon.in/gp/cart", expect: .focus, source: .correction)
        s.workPasses["amazon.in"] = Date().addingTimeInterval(-1)
        let expired = s.decide(PageInput(host: "www.amazon.in", url: "https://www.amazon.in/Third/dp/B0X", title: ""), arrivedFrom: nil)
        print("\(expired.source != .correction ? "✓" : "✗") pass expires after the hour → \(expired.source.label)")
        if expired.source == .correction { fails += 1 }
        s.workPasses = [:]; s.settings.corrections = correctionsBefore

        print("— Blocked sites you add")
        s.addBlocked("news.google.com")
        check("Google News home", "https://news.google.com/home?hl=en-IN&gl=IN&ceid=IN:en", expect: .distracting, source: .yourList)

        print("— Feelings log")
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("feelings-test-\(UUID()).jsonl")
        let base = Calendar.current.date(bySettingHour: 15, minute: 0, second: 0, of: Date())!
        for (e, site, out) in [(Emotion.bored, "x.com", "rode it out"), (.bored, "x.com", "unlocked 5 min"),
                               (.anxious, "news.google.com", "blocked"), (.bored, "instagram.com", "blocked")] {
            FeelingLog.append(FeelingLog.makeEntry(e, site: site, url: "", context: "urge", outcome: out, focusOn: true, at: base), to: tmp)
        }
        let loaded = FeelingLog.load(from: tmp)
        let summary = FeelingLog.summary(loaded) ?? ""
        let report = FeelingLog.report(loaded)
        try? FileManager.default.removeItem(at: tmp)
        for (name, ok) in [("4 entries round-trip through JSONL", loaded.count == 4),
                           ("summary leads with bored ×3", summary.hasPrefix("😐 bored 3")),
                           ("peak window is 3–5 pm", summary.contains("3 pm–5 pm")),
                           ("report breaks down by site", report.contains("x.com") && report.contains("By outcome"))] {
            if !ok { fails += 1 }
            print("\(ok ? "✓" : "✗") \(name.padding(toLength: 52, withPad: " ", startingAt: 0)) \(ok ? "" : "→ " + summary)")
        }

        print("— Urge recorder (what led to it)")
        do {
            let t0 = Date()
            /// Feeds `secs` one-second samples of an app into a fresh recorder.
            func run(_ steps: [(String, String, String, Int, Bool)], gapBefore: [Int: Int] = [:]) -> (Situation, String) {
                let r = ContextRecorder()
                var t = t0
                for (i, (app, title, host, secs, typing)) in steps.enumerated() {
                    if let g = gapBefore[i] { t = t.addingTimeInterval(TimeInterval(g)) }
                    for k in 0..<secs {
                        t = t.addingTimeInterval(1)
                        r.add(app: app, title: title, host: host, typing: typing && k % 2 == 0, active: true, at: t)
                    }
                }
                return TriggerDetector.detect(r.timeline(before: t), site: "x.com", at: t)
            }
            let chrome = "Google Chrome"
            let cases: [(String, Situation, [(String, String, String, Int, Bool)], [Int: Int])] = [
                ("typing stops in a doc → stuck", .stuck,
                 [(chrome, "Plan – Google Docs", "docs.google.com", 300, true), (chrome, "Plan – Google Docs", "docs.google.com", 150, false),
                  (chrome, "X", "x.com", 2, false)], [:]),
                ("Slack right before → message", .message,
                 [("Xcode", "App.swift", "", 200, true), ("Slack", "#eng", "", 30, false), (chrome, "X", "x.com", 2, false)], [:]),
                ("Zoom call ended → just finished", .finished,
                 [("zoom.us", "Zoom Meeting", "", 300, false), (chrome, "Inbox", "mail.example.com", 120, false), (chrome, "X", "x.com", 2, false)], [:]),
                ("back from 10 min away → returning", .returning,
                 [("Xcode", "App.swift", "", 120, true), ("Xcode", "App.swift", "", 20, false), (chrome, "X", "x.com", 2, false)], [1: 600]),
                ("terminal, nothing typed → waiting", .waiting,
                 [("Xcode", "App.swift", "", 60, true), ("Terminal", "swift build", "", 45, false), (chrome, "X", "x.com", 2, false)], [:]),
                ("8 window switches → scattered", .restless,
                 (0..<8).map { i in (i % 2 == 0 ? "Finder" : "Preview", "w\(i)", "", 12, false) } + [(chrome, "X", "x.com", 2, false)], [:]),
                ("no history → not enough recorded", .unknown, [(chrome, "X", "x.com", 3, false)], [:]),
            ]
            for (name, want, steps, gaps) in cases {
                let (got, why) = run(steps, gapBefore: gaps)
                let ok = got == want
                if !ok { fails += 1 }
                print("\(ok ? "✓" : "✗") \(name.padding(toLength: 52, withPad: " ", startingAt: 0)) → \(got.label): \(why)")
            }
            // Store round trip + dedupe.
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("urges-test-\(UUID()).json")
            let u = Urge(ts: Date(), site: "x.com", url: "", kind: "hard block", emotion: "bored", thought: "don't know how to start",
                         situation: .stuck, evidence: "e", timeline: [Segment(start: Date(), end: Date(), app: "Xcode", title: "a")])
            let old = Urge(ts: Date().addingTimeInterval(-40 * 86_400), site: "x.com", url: "", kind: "hard block", situation: .autopilot, evidence: "", timeline: [])
            UrgeLog.save([old, u], to: tmp)
            let back = UrgeLog.load(from: tmp)
            let perms = (try? FileManager.default.attributesOfItem(atPath: tmp.path)[.posixPermissions] as? Int) ?? 0
            try? FileManager.default.removeItem(at: tmp)
            let a = s.recordUrge(site: "x.com", url: "https://x.com/home", kind: "hard block")
            let b = s.recordUrge(site: "x.com", url: "https://x.com/home", kind: "hard block")
            s.updateUrge(site: "x.com") { $0.thought = "avoiding the hard email" }
            for (name, ok) in [("saved urge loads back with thought + timeline", back.count == 1 && back[0].thought == u.thought && back[0].timeline.count == 1),
                               ("urges older than 30 days are dropped", !back.contains { $0.id == old.id }),
                               ("file is readable only by you (0600)", perms == 0o600),
                               ("3 tries within 3 min count as one urge", a.id == b.id && (s.urges.last?.attempts ?? 0) == 2),
                               ("thought from the block page attaches to it", s.urges.last?.thought == "avoiding the hard email")] {
                if !ok { fails += 1 }
                print("\(ok ? "✓" : "✗") \(name)")
            }
            let page = BlockPage.url(.init(host: "x.com", url: "", title: "", reason: "r", strictSite: "x.com",
                                           situation: Situation.stuck.label, evidence: "typing stopped", plan: "write it badly"))
            let pok = page.contains("sit=Stuck") && page.contains("plan=write")
            if !pok { fails += 1 }
            print("\(pok ? "✓" : "✗") block page carries what led here + your plan")
        }

        print("— Personal model (learns from corrections, uses your work context)")
        let ctx = SelfTest.contextCheck()
        for line in ctx.lines { print(line) }
        if !ctx.passed { fails += 1 }

        print("— On-device AI (page-level, uses your work context)")
        let ai = s.ai
        for (url, title, want) in [
            ("https://www.reddit.com/r/LocalLLaMA/comments/a/benchmarking_small_models/", "Benchmarking small models on Apple silicon : r/LocalLLaMA", false),
            ("https://www.reddit.com/r/funny/comments/b/my_cat/", "My cat did a thing : r/funny", true),
            ("https://www.youtube.com/watch?v=abc", "SwiftUI MenuBarExtra tutorial - YouTube", false),
            ("https://www.youtube.com/watch?v=def", "Top 10 football goals of 2026 - YouTube", true),
        ] {
            let p = PageInput(host: Domain.normalize(url)!, url: url, title: title)
            let v = await ai.classify(p, goal: s.settings.goal, work: s.settings.work, examples: s.settings.corrections)
            let ok = v?.distracting == want
            if !ok { fails += 1 }
            print("\(ok ? "✓" : "✗") \(title.padding(toLength: 52, withPad: " ", startingAt: 0)) → \(v.map { $0.distracting ? "Distracting" : "Focus" } ?? "error"): \(v?.reason ?? "")")
        }
        do {
            let now = Date()
            let u = Urge(ts: now, site: "x.com", url: "", kind: "hard block", emotion: "anxious",
                         thought: "the investor update is due and I don't know what to say about churn",
                         situation: .stuck, evidence: "You'd been in Google Docs for 9 min; typing stopped 2 min before.",
                         timeline: [Segment(start: now.addingTimeInterval(-540), end: now.addingTimeInterval(-120), app: "Google Chrome",
                                            title: "Investor update – Google Docs", host: "docs.google.com", typingSecs: 200, activeSecs: 400)])
            let r = await s.urgeReader.read(u)
            let ok = r.map { !$0.1.isEmpty } ?? false
            if !ok { fails += 1 }
            print("\(ok ? "✓" : "✗") model's read of an urge → \(r?.0.label ?? "none"): \(r?.1 ?? "no answer")")
        }
        print(fails == 0 ? "\nAll scenarios passed" : "\n\(fails) scenario(s) FAILED")
        UserDefaults.standard.removeObject(forKey: "settings.scenarios")
        UserDefaults.standard.removeObject(forKey: "aiCache.scenarios")
    }
}
