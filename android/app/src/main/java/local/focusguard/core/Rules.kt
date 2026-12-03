package local.focusguard.core

/**
 * Port of Rules.swift. Fast, deterministic decisions that run before the model. They're cheap
 * and never wrong in the ways a small model can be (e.g. judging a Google Doc by its title).
 */
object Rules {
    data class Result(val distracting: Boolean, val kind: String, val reason: String)

    /** Domains that are tools for doing work: never sent to the model. */
    val workTools = listOf(
        "docs.google.com", "drive.google.com", "mail.google.com", "calendar.google.com", "meet.google.com",
        "sheets.google.com", "slides.google.com", "keep.google.com", "console.cloud.google.com",
        "github.com", "gitlab.com", "bitbucket.org", "linear.app", "notion.so", "notion.site",
        "slack.com", "atlassian.net", "asana.com", "trello.com", "figma.com", "miro.com",
        "zoom.us", "office.com", "outlook.office.com", "outlook.live.com", "sharepoint.com",
        "console.aws.amazon.com", "aws.amazon.com", "portal.azure.com", "vercel.com", "render.com",
        "chatgpt.com", "claude.ai", "gemini.google.com", "huggingface.co", "colab.research.google.com",
        "stackoverflow.com", "developer.apple.com", "developer.mozilla.org", "docs.python.org",
        "arxiv.org", "scholar.google.com", "wikipedia.org", "superhuman.com", "granola.ai",
    )

    /** Music players: background audio helps many people focus, so these are always allowed. */
    val musicSites = listOf(
        "music.youtube.com", "open.spotify.com", "spotify.com", "music.apple.com", "soundcloud.com",
        "tidal.com", "listen.tidal.com", "deezer.com", "pandora.com", "music.amazon.com", "bandcamp.com",
        "brain.fm", "endel.io", "focusatwill.com", "mynoise.net", "noisli.com", "lofi.cafe",
    )

    /** Sites whose front page / feed is the distraction, even if individual pages can be useful. */
    val feedSites: Map<String, List<String>> = linkedMapOf(
        "reddit.com" to listOf("/", "/r/all", "/r/popular", "/best", "/hot", "/new", "/top", "/rising"),
        "youtube.com" to listOf("/", "/feed/trending", "/feed/subscriptions", "/feed/explore", "/shorts"),
        "news.ycombinator.com" to listOf("/", "/news", "/newest", "/front", "/best"),
        "linkedin.com" to listOf("/", "/feed"),
        "facebook.com" to listOf("/", "/watch", "/reel"),
        "tiktok.com" to listOf("/", "/foryou", "/explore", "/following"),
        "twitch.tv" to listOf("/", "/directory"),
        "netflix.com" to listOf("/", "/browse"),
        "threads.net" to listOf("/"), "threads.com" to listOf("/"), "bsky.app" to listOf("/"), "pinterest.com" to listOf("/"),
    )

    fun verdict(page: PageInput): Result? {
        Domain.firstMatch(page.host, workTools)?.let {
            return Result(false, "work tool or document", "$it is a work tool")
        }
        Domain.firstMatch(page.host, musicSites)?.let {
            return Result(false, "music", "$it is music — fine to keep playing while you work")
        }
        if (Domain.isInternal(page.host)) return Result(false, "work tool or document", "Local development site")

        // Only the site itself (and m./old.), not sibling products like music.youtube.com.
        // When the browser only shows the host, the path is unknown: don't guess it's the feed.
        if (!page.pathKnown) return null
        for ((site, paths) in feedSites) {
            if (page.host != site && page.host != "m.$site" && page.host != "old.$site") continue
            val path = Url.path(page.url).ifEmpty { "/" }
            val p = if (path.length > 1 && path.endsWith("/")) path.dropLast(1) else path
            if (p.isEmpty() || paths.any { if (it == "/") p == "/" else (p == it || p.startsWith("$it/")) }) {
                return Result(true, "feed or homepage", "$site feed — feeds are built to keep you scrolling")
            }
        }
        return null
    }
}

/** Port of ContentLinks in Settings.swift: "a specific post" URLs, as opposed to feeds/profiles. */
object ContentLinks {
    fun isContentLink(page: PageInput, site: String): Boolean {
        if (!page.pathKnown) return false
        val parts = Url.path(page.url).split('/').filter { it.isNotEmpty() }
        return when (site) {
            "x.com", "twitter.com" -> parts.size >= 3 && parts[1] == "status" && parts[2].isNotEmpty() && parts[2].all { it.isDigit() }
            "instagram.com" -> parts.size >= 2 && parts[0] in listOf("p", "reel", "reels", "tv")
            "facebook.com" -> "posts" in parts || "videos" in parts || parts.firstOrNull() == "permalink.php"
            "linkedin.com" -> parts.firstOrNull() == "posts" || parts.firstOrNull() == "pulse" || (parts.firstOrNull() == "feed" && parts.size >= 3)
            "reddit.com" -> "comments" in parts
            "youtube.com", "youtu.be" -> parts.firstOrNull() == "watch" || site == "youtu.be"
            "tiktok.com" -> "video" in parts
            else -> parts.size >= 2
        }
    }
}
