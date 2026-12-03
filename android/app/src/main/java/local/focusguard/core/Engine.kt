package local.focusguard.core

import java.time.Instant
import java.time.ZoneId

/**
 * Port of the decision logic in AppState.swift (decide, unlocks, corrections, link passes).
 * Pure Kotlin with an injectable clock, so the Scenarios.swift checks run as unit tests.
 *
 * Decision order: never-block list → hard block (unlock or link pass) → Focus off / break →
 * block list → corrections → link pass already granted → built-in rules → new link pass → AI.
 */
class Engine(
    settings: Settings = Settings(),
    private val clock: () -> Long = System::currentTimeMillis,
    private val zone: ZoneId = ZoneId.systemDefault(),
) {
    /** Hooks the Android layer fills in. Defaults keep the engine usable on its own (tests). */
    var onSettingsChanged: (Settings) -> Unit = {}
    var onEvalCase: (EvalCase) -> Unit = {}
    var aiAvailable: () -> Boolean = { false }
    var aiStatus: () -> String = { "On-device model unavailable" }
    /** Called once per page that needs the model; the host must call [storeAIVerdict] when done. */
    var requestAI: (page: PageInput, goal: String, work: String, examples: List<Correction>) -> Unit = { _, _, _, _ -> }

    var settings: Settings = settings
        set(value) {
            if (value != field) { field = value; onSettingsChanged(value) }
        }

    val aiCache = mutableMapOf<String, AIVerdict>()
    private val inFlight = mutableSetOf<String>()
    private val linkPasses = mutableListOf<LinkPass>()

    fun now(): Long = clock()

    // region Derived state

    val isPaused: Boolean get() = (settings.pausedUntil ?: 0L) > now()
    val isActive: Boolean get() = settings.focusOn && !isPaused

    fun remaining(until: Long?): String {
        if (until == null || until <= now()) return ""
        val s = ((until - now()) / 1000).toInt()
        return when {
            s >= 3600 -> "${s / 3600}h ${(s % 3600) / 60}m"
            s >= 60 -> "${s / 60}:${"%02d".format(s % 60)}"
            else -> "${s}s"
        }
    }

    val activeUnlocks: List<Pair<String, Long>>
        get() = settings.unlockedUntil.filter { it.value > now() }.toList().sortedBy { it.first }

    /** Domains the optional DNS blocker should refuse right now. */
    fun dnsBlockedDomains(): List<String> {
        val strict = settings.strict.filter { (settings.unlockedUntil[it] ?: 0L) <= now() }
        return if (isActive) strict + settings.blocked else strict
    }

    // endregion
    // region List actions

    fun addStrict(raw: String): Boolean {
        val d = Domain.normalize(raw) ?: return false
        if (d in settings.strict) return false
        settings = settings.copy(strict = settings.strict + d, blocked = settings.blocked - d, allowed = settings.allowed - d)
        return true
    }

    fun addBlocked(raw: String): Boolean {
        val d = Domain.normalize(raw) ?: return false
        if (d in settings.blocked || d in settings.strict) return false
        settings = settings.copy(blocked = settings.blocked + d, allowed = settings.allowed - d)
        return true
    }

    fun addAllowed(raw: String): Boolean {
        val d = Domain.normalize(raw) ?: return false
        if (d in settings.allowed || d in settings.strict) return false
        settings = settings.copy(allowed = settings.allowed + d, blocked = settings.blocked - d)
        return true
    }

    fun removeBlocked(d: String) { settings = settings.copy(blocked = settings.blocked - d) }
    fun removeAllowed(d: String) { settings = settings.copy(allowed = settings.allowed - d) }

    /** Hard-blocked sites can't be removed on impulse: removal takes effect after 24 hours. */
    fun requestStrictRemoval(d: String) { settings = settings.copy(pendingRemoval = settings.pendingRemoval + (d to now() + DAY)) }
    fun cancelStrictRemoval(d: String) { settings = settings.copy(pendingRemoval = settings.pendingRemoval - d) }

    fun pause(minutes: Int) { settings = settings.copy(pausedUntil = now() + minutes * MINUTE) }
    fun resume() { settings = settings.copy(pausedUntil = null) }

    fun contextChanged() { aiCache.clear() }

    // endregion
    // region Hard-block unlocks

    private fun isToday(t: Long): Boolean =
        Instant.ofEpochMilli(t).atZone(zone).toLocalDate() == Instant.ofEpochMilli(now()).atZone(zone).toLocalDate()

    fun unlocksToday(site: String): Int = (settings.unlockLog[site] ?: emptyList()).count { isToday(it) }

    /** 30s, then 60s, 120s… The more you unlock, the longer you wait. */
    fun unlockWait(site: String): Int = 30 shl minOf(unlocksToday(site), 4)

    fun grantUnlock(site: String, minutes: Int) {
        val log = settings.unlockLog[site].orEmpty() + now()
        settings = settings.copy(
            unlockLog = settings.unlockLog + (site to log),
            unlockedUntil = settings.unlockedUntil + (site to now() + minutes * MINUTE),
        )
    }

    fun lockNow(site: String) { settings = settings.copy(unlockedUntil = settings.unlockedUntil - site) }

    // endregion
    // region Corrections ("this was wrong")

    fun markWrong(url: String, title: String, shouldBlock: Boolean) {
        val host = Domain.normalize(url) ?: return
        val key = PageInput(host, url).shortURL
        var list = settings.corrections.filterNot { PageInput(host, it.url).shortURL == key } +
            Correction(url = url, title = title, distracting = shouldBlock, date = now())
        if (list.size > 300) list = list.takeLast(300)
        settings = settings.copy(corrections = list)
        // Re-judge this site's other pages with the new example in mind.
        aiCache.keys.removeAll { Domain.matches(Domain.normalize(it) ?: "", host) }
        onEvalCase(EvalCase(url, title, if (shouldBlock) "distracting" else "focus"))
    }

    // endregion
    // region Housekeeping (the Mac app's tick(), minus the browser polling)

    fun today(): String = Instant.ofEpochMilli(now()).atZone(zone).toLocalDate().toString()

    fun housekeeping() {
        var s = settings
        val t = now()
        val today = today()
        if (s.statsDay != today) {
            s = s.copy(statsDay = today, blockedToday = 0, aiCallsToday = 0, attempts = emptyMap(),
                unlockLog = s.unlockLog.mapValues { (_, v) -> v.filter { isToday(it) } })
        }
        if (s.pausedUntil != null && s.pausedUntil!! <= t) s = s.copy(pausedUntil = null)
        if (s.unlockedUntil.any { it.value <= t }) s = s.copy(unlockedUntil = s.unlockedUntil.filter { it.value > t })
        for ((site, at) in s.pendingRemoval) {
            if (at <= t) s = s.copy(strict = s.strict - site, pendingRemoval = s.pendingRemoval - site)
        }
        settings = s
        linkPasses.removeAll { it.until <= t }
    }

    // endregion
    // region Core decision

    fun decide(p: PageInput, arrivedFrom: String?): Decision {
        val s = settings
        Domain.firstMatch(p.host, s.allowed)?.let {
            return Decision(Verdict.focus, DecisionSource.allowList, it, "$it is on your never-block list")
        }

        // 1. Hard block — always on, even when Focus is off or on a break.
        Domain.firstMatch(p.host, s.strict)?.let { site ->
            val u = s.unlockedUntil[site]
            if (u != null && u > now()) return Decision(Verdict.focus, DecisionSource.unlocked, reason = "Unlocked for ${remaining(u)}")
            if (passCovers(p)) return Decision(Verdict.focus, DecisionSource.linkPass, reason = "Link pass: only this post, not the feed")
            if (s.linkPasses && arrivedFrom != null && ContentLinks.isContentLink(p, site)) {
                grantPass(p, minutes = 15)
                return Decision(Verdict.focus, DecisionSource.linkPass,
                    reason = "Opened from $arrivedFrom — you can read this post, nothing else on $site")
            }
            return Decision(Verdict.distracting, DecisionSource.strict, site, "$site is hard-blocked")
        }

        if (!isActive) return Decision(Verdict.unknown, DecisionSource.off, reason = if (isPaused) "On a break" else "Focus is off")

        Domain.firstMatch(p.host, s.blocked)?.let {
            return Decision(Verdict.distracting, DecisionSource.yourList, it, "$it is on your block list")
        }

        val key = p.shortURL
        s.corrections.lastOrNull { PageInput(p.host, it.url).shortURL == key }?.let { c ->
            return Decision(if (c.distracting) Verdict.distracting else Verdict.focus, DecisionSource.correction,
                reason = "You marked this page as ${if (c.distracting) "distracting" else "fine"}")
        }
        if (passCovers(p)) return Decision(Verdict.focus, DecisionSource.linkPass, reason = "Link pass: opened from another app")

        Rules.verdict(p)?.let { r ->
            return Decision(if (r.distracting) Verdict.distracting else Verdict.focus, DecisionSource.rule, r.kind, r.reason)
        }

        if (s.linkPasses && arrivedFrom != null) {
            grantPass(p, minutes = 30)
            return Decision(Verdict.focus, DecisionSource.linkPass,
                reason = "Opened from $arrivedFrom — this page is allowed; browsing on from it is judged normally")
        }

        if (!s.aiEnabled) return Decision(Verdict.unknown, DecisionSource.aiOff)

        cachedVerdict(p)?.let { v ->
            return Decision(if (v.distracting) Verdict.distracting else Verdict.focus, DecisionSource.ai, v.category, v.reason)
        }
        val available = aiAvailable()
        if (available && key !in inFlight) {
            inFlight += key
            settings = settings.copy(aiCallsToday = settings.aiCallsToday + 1)
            requestAI(p, s.goal, s.work, relevantExamples(p.host))
        }
        return Decision(if (available) Verdict.checking else Verdict.unknown, DecisionSource.ai,
            reason = if (available) "Asking the on-device model…" else aiStatus())
    }

    /** A native app (X, Instagram) in the foreground. There's no URL to inspect, so no link pass. */
    fun decideApp(site: String): Decision {
        if (Domain.firstMatch(site, settings.allowed) != null) return Decision(Verdict.focus, DecisionSource.allowList, site, "$site is on your never-block list")
        val strict = Domain.firstMatch(site, settings.strict)
        if (strict != null) {
            val u = settings.unlockedUntil[strict]
            if (u != null && u > now()) return Decision(Verdict.focus, DecisionSource.unlocked, reason = "Unlocked for ${remaining(u)}")
            return Decision(Verdict.distracting, DecisionSource.strict, strict, "The $strict app is hard-blocked")
        }
        if (!isActive) return Decision(Verdict.unknown, DecisionSource.off, reason = if (isPaused) "On a break" else "Focus is off")
        Domain.firstMatch(site, settings.blocked)?.let {
            return Decision(Verdict.distracting, DecisionSource.yourList, it, "$it is on your block list")
        }
        return Decision(Verdict.unknown, DecisionSource.off, reason = "Not on a list")
    }

    /** Stores the model's verdict (or null on failure → "allowed for now" for 10 minutes). */
    fun storeAIVerdict(page: PageInput, v: AIVerdict?) {
        val key = page.shortURL
        inFlight -= key
        aiCache[key] = v ?: AIVerdict(false, "unknown", "The model couldn't judge this page; allowed for now.",
            date = now() - DAY + 10 * MINUTE)
    }

    /** Bookkeeping when a page is blocked; returns what the block screen shows. Mirrors tick(). */
    fun onBlocked(page: PageInput, d: Decision): BlockInfo {
        settings = settings.copy(blockedToday = settings.blockedToday + 1)
        if (d.source == DecisionSource.strict) {
            val site = Domain.firstMatch(page.host, settings.strict) ?: page.host
            val n = (settings.attempts[site] ?: 0) + 1
            settings = settings.copy(attempts = settings.attempts + (site to n))
            return BlockInfo(page.host, page.url, page.title, d.reason, d.source, strictSite = site, attempts = n,
                unlocksLeft = MAX_UNLOCKS_PER_DAY - unlocksToday(site), wait = unlockWait(site))
        }
        return BlockInfo(page.host, page.url, page.title, d.reason, d.source,
            canCorrect = d.source == DecisionSource.ai || d.source == DecisionSource.rule)
    }

    /** Page-level cache, with a host-level shortcut once a site has consistently been a work site. */
    private fun cachedVerdict(p: PageInput): AIVerdict? {
        val fresh = { v: AIVerdict -> v.date > now() - DAY }
        aiCache[p.shortURL]?.let { if (fresh(it)) return it }
        val sameHost = aiCache.filter { it.key.startsWith(p.host + "/") && fresh(it.value) }.values.toList()
        val workKinds = setOf("work tool or document", "reference or docs", "search")
        if (sameHost.size >= 3 && sameHost.all { !it.distracting && it.category in workKinds }) {
            return AIVerdict(false, sameHost[0].category, "${p.host} has consistently been a work site", now())
        }
        return null
    }

    private fun relevantExamples(host: String): List<Correction> {
        val same = settings.corrections.filter { Domain.matches(Domain.normalize(it.url) ?: "", host) }
        val others = settings.corrections.filterNot { it in same }
        return others.takeLast(8) + same.takeLast(6)
    }

    private fun grantPass(p: PageInput, minutes: Int) {
        val path = Url.path(p.url).ifEmpty { "/" }
        linkPasses += LinkPass(p.host, path, now() + minutes * MINUTE)
    }

    private fun passCovers(p: PageInput): Boolean {
        if (!p.pathKnown) return false
        val path = Url.path(p.url).ifEmpty { "/" }
        return linkPasses.any { it.host == p.host && it.until > now() && path.startsWith(it.pathPrefix) }
    }

    // endregion

    companion object {
        const val MAX_UNLOCKS_PER_DAY = 3
        const val MINUTE = 60_000L
        const val DAY = 86_400_000L
    }
}
