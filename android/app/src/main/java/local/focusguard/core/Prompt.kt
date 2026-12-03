package local.focusguard.core

/**
 * The prompt and decision table from AIClassifier.swift. The Mac app uses guided generation with an
 * enum schema; Gemini Nano through ML Kit gets the same fields as a fixed three-line format, and
 * [parse] maps each line back onto the same enums. Code — not the model — makes the final call.
 */
object Prompt {
    val kinds = listOf(
        "work tool or document", "reference or docs", "search",
        "specific article, thread or video", "feed or homepage",
        "entertainment", "shopping", "other",
    )
    val relevances = listOf("related to the user's work", "technical or educational", "neither")

    fun instructions(goal: String, work: String, examples: List<Correction>): String {
        val sb = StringBuilder(
            """
            You are the judge inside a focus app. For ONE web page, decide if the user should see it right now.

            What the user is working on: ${work.ifEmpty { "not specified (knowledge work on a computer or phone)" }}
            What distracts the user: $goal

            Rules, in order:
            1. Tools for doing work are ALWAYS focus: documents, spreadsheets, slides, drives, email, calendars, team chat, code hosting, issue trackers, cloud consoles, design tools, AI assistants. The topic or title of a document never makes it distracting (a Google Doc titled "Social media plan" is work).
            2. Search engines, documentation, encyclopedias, Q&A sites and research papers are focus.
            3. Home pages and endless feeds of social, video, news, forum and entertainment sites are distracting (e.g. reddit.com/, youtube.com/, a news front page, a LinkedIn feed).
            4. A single article, thread or video is focus only if it is technical, educational, or related to what the user is working on. Otherwise it is distracting.
            5. If still unsure, treat it as related to the user's work.
            """.trimIndent()
        )
        val recent = examples.takeLast(12)
        if (recent.isNotEmpty()) {
            sb.append("\n\nThe user corrected you before. Follow these decisions for similar pages:")
            for (e in recent) {
                val host = Url.host(e.url)?.removePrefix("www.") ?: ""
                sb.append("\n- ${PageInput(host, e.url).shortURL} \"${e.title.take(80)}\" → ${if (e.distracting) "distracting" else "focus"}")
            }
        }
        return sb.toString()
    }

    /** Output format: the model writes the reason first, then the two labels (same order as the Mac schema). */
    fun outputFormat(): String = """
        Answer with exactly three lines and nothing else:
        reason: <one short sentence: what this page is and whether it helps the user's work right now>
        kind: <one of: ${kinds.joinToString(" | ")}>
        relevance: <is the page's subject related to what the user is working on, or technical/educational? one of: ${relevances.joinToString(" | ")}>
    """.trimIndent()

    fun pagePrompt(page: PageInput): String {
        val title = page.title.ifEmpty { "(none)" }.take(200)
        val url = if (page.pathKnown) page.shortURL else "${page.host} (path not visible)"
        return "URL: $url\nPage title: $title"
    }

    fun full(page: PageInput, goal: String, work: String, examples: List<Correction>): String =
        instructions(goal, work, examples) + "\n\n" + outputFormat() + "\n\n" + pagePrompt(page)

    data class Parsed(val reason: String, val kind: String, val relevance: String)

    /** Tolerant parser: finds each labelled line and snaps the value to the nearest allowed option. */
    fun parse(text: String): Parsed? {
        val lines = text.lines().map { it.trim().trimStart('-', '*', ' ').replace("**", "") }
        fun field(name: String): String? = lines.firstOrNull { it.lowercase().startsWith("$name:") }
            ?.substringAfter(':')?.trim()?.trim('"', '<', '>', '.', ' ')
        val kindRaw = field("kind") ?: return null
        val kind = snap(kindRaw, kinds) ?: return null
        val rel = snap(field("relevance") ?: "", relevances) ?: "neither"
        return Parsed(field("reason") ?: "", kind, rel)
    }

    private fun snap(raw: String, options: List<String>): String? {
        val r = raw.lowercase()
        options.firstOrNull { it == r }?.let { return it }
        options.firstOrNull { r.contains(it) }?.let { return it }
        // Partial answers like "article" or "feed" or "related".
        val keys = linkedMapOf(
            "neither" to "neither", "unrelated" to "neither", "not related" to "neither",
            "work tool" to "work tool or document", "document" to "work tool or document",
            "reference" to "reference or docs", "docs" to "reference or docs", "search" to "search",
            "article" to "specific article, thread or video", "thread" to "specific article, thread or video",
            "video" to "specific article, thread or video", "feed" to "feed or homepage", "homepage" to "feed or homepage",
            "entertainment" to "entertainment", "shopping" to "shopping",
            "related" to "related to the user's work", "technical" to "technical or educational",
            "educational" to "technical or educational", "neither" to "neither", "other" to "other",
        )
        for ((k, v) in keys) if (r.contains(k) && v in options) return v
        return null
    }

    /**
     * The decision table. Small models describe pages well but are inconsistent at the
     * final yes/no, so the yes/no is made here from what they described.
     */
    fun decide(kind: String, relevant: Boolean): Boolean = when (kind) {
        "work tool or document", "reference or docs", "search" -> false
        "feed or homepage", "shopping" -> true
        "entertainment" -> !relevant
        else -> !relevant          // specific article/thread/video, other
    }

    fun verdict(parsed: Parsed, now: Long): AIVerdict =
        AIVerdict(decide(parsed.kind, parsed.relevance != "neither"), parsed.kind, parsed.reason, now)
}
