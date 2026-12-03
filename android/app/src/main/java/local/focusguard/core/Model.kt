package local.focusguard.core

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import java.time.Instant
import java.time.temporal.ChronoUnit
import java.util.UUID

@Serializable
enum class Verdict { focus, distracting, checking, unknown }

/** Raw values match the Mac app's DecisionSource so logs line up. */
@Serializable
enum class DecisionSource(val label: String) {
    strict("Hard block"),
    yourList("Your block list"),
    allowList("Never-block list"),
    rule("Built-in rule"),
    ai("On-device AI"),
    aiOff("Smart blocking off"),
    correction("Your correction"),
    linkPass("Link pass"),
    unlocked("Unlocked"),
    off("Focus off"),
}

@Serializable
data class Decision(
    val verdict: Verdict,
    val source: DecisionSource,
    val detail: String = "",   // page kind, matched rule, etc.
    val reason: String = "",   // human explanation
) {
    val label: String
        get() = when (verdict) {
            Verdict.focus -> "Focus"
            Verdict.distracting -> "Distracting"
            Verdict.checking -> "Checking…"
            Verdict.unknown -> "Not judged"
        }
}

data class PageInput(
    val host: String,
    val url: String,
    val title: String = "",
    /** False when the browser only showed a host (no path): path-based rules then don't apply. */
    val pathKnown: Boolean = true,
) {
    /** URL without scheme / query noise, short enough for the prompt. Same as the Swift version. */
    val shortURL: String
        get() {
            var s = host + Url.path(url)
            Url.query(url).firstOrNull { it.first in listOf("v", "id", "q") }?.let { (k, v) -> s += "?$k=$v" }
            return s.take(160)
        }
}

@Serializable
data class AIVerdict(
    val distracting: Boolean,
    val category: String,
    val reason: String = "",
    val date: Long,
)

@Serializable
data class Correction(
    val id: String = UUID.randomUUID().toString(),
    val url: String,
    val title: String,
    val distracting: Boolean,
    val date: Long,
)

@Serializable
data class ActivityEntry(
    val id: String = UUID.randomUUID().toString(),
    val host: String,
    val url: String,
    val title: String,
    val decision: Decision,
    val blocked: Boolean,
    val date: Long,
    val corrected: Boolean = false,
)

/** Port of Settings.swift. Dates are epoch milliseconds. */
@Serializable
data class Settings(
    val focusOn: Boolean = true,
    /** Hard-blocked: always on (even when Focus is off or on a break). Unlocking takes effort. */
    val strict: List<String> = listOf("x.com", "instagram.com"),
    /** Blocked while Focus is on; a break lifts it. */
    val blocked: List<String> = emptyList(),
    val allowed: List<String> = emptyList(),
    val aiEnabled: Boolean = true,
    val goal: String = "Social media feeds, entertainment and video sites, celebrity gossip, sports news, online shopping and games.",
    /** What the user is working on today; gives the model context for "is this thread relevant?". */
    val work: String = "",
    /** Let a single post/thread through when it was opened from another app (e.g. a Slack link). */
    val linkPasses: Boolean = true,
    val pausedUntil: Long? = null,
    /** Optional local-VPN DNS blocker for listed domains. */
    val dnsBlock: Boolean = false,

    // Day-scoped counters
    val statsDay: String = "",
    val blockedToday: Int = 0,
    val aiCallsToday: Int = 0,
    val attempts: Map<String, Int> = emptyMap(),

    // Hard-block state
    val unlockLog: Map<String, List<Long>> = emptyMap(),
    val unlockedUntil: Map<String, Long> = emptyMap(),
    val pendingRemoval: Map<String, Long> = emptyMap(),

    /** Pages the user marked as wrongly judged. Used as examples for the model. */
    val corrections: List<Correction> = emptyList(),
)

/** The emotions offered on the block screen. Same set and spelling as the Mac app. */
enum class Emotion(val label: String) {
    bored("Bored"), anxious("Anxious"), tired("Tired"), avoiding("Avoiding"),
    curious("Curious"), lonely("Lonely"), stressed("Stressed"), other("Other"),
}

/**
 * One line of emotions.jsonl. Shared shape with the Mac app so both logs can be analysed together;
 * see emotion-log-shape.md in the session notes / README.
 */
@Serializable
data class EmotionRecord(
    val ts: String,
    val event: String,            // "block" | "unlock"
    val emotion: String,          // Emotion name
    val site: String,
    val host: String,
    val url: String,
    val source: String,           // DecisionSource name
    val platform: String = "android",
    val note: String? = null,
) {
    companion object {
        fun isoNow(nowMillis: Long): String = Instant.ofEpochMilli(nowMillis).truncatedTo(ChronoUnit.SECONDS).toString()
    }
}

/** What the block screen needs to know. */
data class BlockInfo(
    val host: String,
    val url: String,
    val title: String,
    val reason: String,
    val source: DecisionSource,
    val strictSite: String? = null,
    val attempts: Int = 0,
    val unlocksLeft: Int = 0,
    val wait: Int = 30,
    val canCorrect: Boolean = false,
)

/** One line of corrections.jsonl: same format as the Mac app's eval files. */
@Serializable
data class EvalCase(val url: String, val title: String, val label: String)

@Serializable
data class LinkPass(val host: String, @SerialName("pathPrefix") val pathPrefix: String, val until: Long)
