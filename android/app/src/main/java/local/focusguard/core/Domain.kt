package local.focusguard.core

import java.net.URI

/** Port of Domain.swift, plus the small URL helpers the Swift code got from URLComponents. */
object Domain {
    /** Turns "https://www.X.com/home?x=1" or "www.x.com" into "x.com". */
    fun normalize(input: String): String? {
        var s = input.trim().lowercase()
        if (s.isEmpty()) return null
        if (!s.contains("://")) s = "https://$s"
        var host = Url.host(s) ?: return null
        if (host.startsWith("www.")) host = host.removePrefix("www.")
        if (!host.contains(".") && host != "localhost") return null
        return host
    }

    /** True if `host` is `domain` or any subdomain of it. */
    fun matches(host: String, domain: String): Boolean = host == domain || host.endsWith(".$domain")

    fun firstMatch(host: String, list: List<String>): String? = list.firstOrNull { matches(host, it) }

    /** Hosts the AI should never be asked about. */
    fun isInternal(host: String): Boolean {
        if (host == "localhost" || host.endsWith(".local") || host.endsWith(".localhost")) return true
        if (host.all { it.isDigit() || it == '.' } || host.contains(":")) return true
        return false
    }
}

object Url {
    private fun parse(url: String): URI? = try {
        URI(url.trim().replace(" ", "%20"))
    } catch (_: Exception) {
        // Browsers sometimes show characters URI rejects; fall back to a hand split.
        null
    }

    fun host(url: String): String? {
        parse(url)?.host?.let { if (it.isNotEmpty()) return it.lowercase() }
        val afterScheme = url.substringAfter("://", url)
        val h = afterScheme.substringBefore('/').substringBefore('?').substringBefore('#').substringAfter('@').substringBefore(':')
        return h.lowercase().takeIf { it.isNotEmpty() }
    }

    /** The path, "" when there is none (like URLComponents.path). */
    fun path(url: String): String {
        parse(url)?.let { return it.rawPath ?: "" }
        val afterScheme = url.substringAfter("://", url)
        val rest = afterScheme.substringAfter('/', "")
        val p = rest.substringBefore('?').substringBefore('#')
        return if (afterScheme.contains('/')) "/$p" else ""
    }

    fun query(url: String): List<Pair<String, String>> {
        val q = parse(url)?.rawQuery ?: url.substringAfter('?', "").substringBefore('#').takeIf { it.isNotEmpty() } ?: return emptyList()
        return q.split('&').filter { it.isNotEmpty() }.map {
            val k = it.substringBefore('=')
            val v = if (it.contains('=')) it.substringAfter('=') else ""
            k to v
        }
    }
}
