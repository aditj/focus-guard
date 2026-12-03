import Foundation

struct Settings: Codable, Equatable {
    var focusOn = true
    /// Hard-blocked: always on (even when Focus is off or on a break). Unlocking takes effort.
    var strict = ["x.com", "instagram.com"]
    /// Blocked while Focus is on; a break lifts it.
    var blocked: [String] = []
    var allowed: [String] = []
    var aiEnabled = true
    var goal = "Social media feeds, entertainment and video sites, celebrity gossip, sports news, online shopping and games."
    /// What the user is working on today; gives the model context for "is this thread relevant?".
    var work = ""
    /// Let a single post/thread through when it was opened from another app (e.g. a Slack link).
    var linkPasses = true
    /// Let the personal model (trained on your corrections) decide when it's confident.
    var personalModel = true
    /// Keep the last 15 min of app/window activity in memory and save it when an urge hits.
    var urgeRecorder = true
    /// "When <situation>, I'll …" — keyed by Situation.rawValue.
    var plans: [String: String] = [:]
    var pausedUntil: Date?

    // Day-scoped counters
    var statsDay = ""
    var blockedToday = 0
    var aiCallsToday = 0
    var attempts: [String: Int] = [:]          // strict site → attempts today

    // Hard-block state
    var unlockLog: [String: [Date]] = [:]      // strict site → unlock times (today)
    var unlockedUntil: [String: Date] = [:]
    var pendingRemoval: [String: Date] = [:]   // strict site → when removal takes effect

    /// Pages the user marked as wrongly judged. Used as examples for the model and as an eval set.
    var corrections: [Correction] = []

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Settings()
        func v<T: Decodable>(_ k: CodingKeys, _ def: T) -> T { (try? c.decodeIfPresent(T.self, forKey: k)) ?? def }
        focusOn = v(.focusOn, d.focusOn)
        blocked = v(.blocked, d.blocked)
        if c.contains(.strict) {
            strict = v(.strict, d.strict)
        } else {
            // Migrating from v1: x.com / instagram.com move from the normal list to hard block.
            strict = d.strict
            blocked.removeAll { strict.contains($0) }
        }
        allowed = v(.allowed, d.allowed)
        aiEnabled = v(.aiEnabled, d.aiEnabled)
        goal = v(.goal, d.goal)
        work = v(.work, d.work)
        linkPasses = v(.linkPasses, d.linkPasses)
        personalModel = v(.personalModel, d.personalModel)
        urgeRecorder = v(.urgeRecorder, d.urgeRecorder)
        plans = v(.plans, d.plans)
        pausedUntil = v(.pausedUntil, d.pausedUntil)
        statsDay = v(.statsDay, d.statsDay)
        blockedToday = v(.blockedToday, d.blockedToday)
        aiCallsToday = v(.aiCallsToday, d.aiCallsToday)
        attempts = v(.attempts, d.attempts)
        unlockLog = v(.unlockLog, d.unlockLog)
        unlockedUntil = v(.unlockedUntil, d.unlockedUntil)
        pendingRemoval = v(.pendingRemoval, d.pendingRemoval)
        corrections = v(.corrections, d.corrections)
    }
}

/// Recognises "a specific post" URLs on hard-blocked sites, as opposed to feeds/profiles.
enum ContentLinks {
    static func isContentLink(_ page: PageInput, site: String) -> Bool {
        let parts = (URLComponents(string: page.url)?.path ?? "").split(separator: "/").map(String.init)
        switch site {
        case "x.com", "twitter.com":
            return parts.count >= 3 && parts[1] == "status" && parts[2].allSatisfy(\.isNumber)
        case "instagram.com":
            return parts.count >= 2 && ["p", "reel", "reels", "tv"].contains(parts[0])
        case "facebook.com":
            return parts.contains("posts") || parts.contains("videos") || parts.first == "permalink.php"
        case "linkedin.com":
            return parts.first == "posts" || parts.first == "pulse" || (parts.first == "feed" && parts.count >= 3)
        case "reddit.com":
            return parts.contains("comments")
        case "youtube.com", "youtu.be":
            return parts.first == "watch" || site == "youtu.be"
        case "tiktok.com":
            return parts.contains("video")
        default:
            return parts.count >= 2
        }
    }
}
