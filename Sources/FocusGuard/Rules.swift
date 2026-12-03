import Foundation

/// Fast, deterministic decisions that run before the model. They're cheap and never wrong
/// in the ways a small model can be (e.g. judging a Google Doc by its title).
enum Rules {
    struct Result { var distracting: Bool; var kind: String; var reason: String }

    /// Domains that are tools for doing work: never sent to the model.
    static let workTools: [String] = [
        "docs.google.com", "drive.google.com", "mail.google.com", "calendar.google.com", "meet.google.com",
        "sheets.google.com", "slides.google.com", "keep.google.com", "console.cloud.google.com",
        "github.com", "gitlab.com", "bitbucket.org", "linear.app", "notion.so", "notion.site",
        "slack.com", "atlassian.net", "asana.com", "trello.com", "figma.com", "miro.com",
        "zoom.us", "office.com", "outlook.office.com", "outlook.live.com", "sharepoint.com",
        "console.aws.amazon.com", "aws.amazon.com", "portal.azure.com", "vercel.com", "render.com",
        "chatgpt.com", "claude.ai", "gemini.google.com", "huggingface.co", "colab.research.google.com",
        "stackoverflow.com", "developer.apple.com", "developer.mozilla.org", "docs.python.org",
        "arxiv.org", "scholar.google.com", "wikipedia.org", "superhuman.com", "granola.ai",
    ]

    /// Music players: background audio helps many people focus, so these are always allowed.
    static let musicSites: [String] = [
        "music.youtube.com", "open.spotify.com", "spotify.com", "music.apple.com", "soundcloud.com",
        "tidal.com", "listen.tidal.com", "deezer.com", "pandora.com", "music.amazon.com", "bandcamp.com",
        "brain.fm", "endel.io", "focusatwill.com", "mynoise.net", "noisli.com", "lofi.cafe",
    ]

    /// Sites whose front page / feed is the distraction, even if individual pages can be useful.
    static let feedSites: [String: [String]] = [
        "reddit.com": ["/", "/r/all", "/r/popular", "/best", "/hot", "/new", "/top", "/rising"],
        "youtube.com": ["/", "/feed/trending", "/feed/subscriptions", "/feed/explore", "/shorts"],
        "news.ycombinator.com": ["/", "/news", "/newest", "/front", "/best"],
        "linkedin.com": ["/", "/feed"],
        "facebook.com": ["/", "/watch", "/reel"],
        "tiktok.com": ["/", "/foryou", "/explore", "/following"],
        "twitch.tv": ["/", "/directory"],
        "netflix.com": ["/", "/browse"],
        "threads.net": ["/"], "threads.com": ["/"], "bsky.app": ["/"], "pinterest.com": ["/"],
    ]

    static func verdict(for page: PageInput) -> Result? {
        if let m = Domain.firstMatch(page.host, in: workTools) {
            return Result(distracting: false, kind: "work tool or document", reason: "\(m) is a work tool")
        }
        if let m = Domain.firstMatch(page.host, in: musicSites) {
            return Result(distracting: false, kind: "music", reason: "\(m) is music — fine to keep playing while you work")
        }
        if Domain.isInternal(page.host) {
            return Result(distracting: false, kind: "work tool or document", reason: "Local development site")
        }
        // Only the site itself (and www./m.), not sibling products like music.youtube.com.
        for (site, paths) in feedSites where [site, "m." + site, "old." + site].contains(page.host) {
            let path = (URLComponents(string: page.url)?.path ?? "/")
            let p = path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
            if p.isEmpty || paths.contains(where: { $0 == "/" ? p == "/" : (p == $0 || p.hasPrefix($0 + "/")) }) {
                return Result(distracting: true, kind: "feed or homepage", reason: "\(site) feed — feeds are built to keep you scrolling")
            }
        }
        return nil
    }
}
