package local.focusguard.ui

import android.accessibilityservice.AccessibilityService
import android.content.Context
import android.content.Intent
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.OnBackPressedCallback
import androidx.activity.compose.setContent
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.scale
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.repeatOnLifecycle
import kotlinx.coroutines.delay
import local.focusguard.Guard
import local.focusguard.core.BlockInfo
import local.focusguard.core.DecisionSource
import local.focusguard.core.Emotion
import local.focusguard.core.Engine
import local.focusguard.service.GuardService

/**
 * Full-screen block screen. For hard blocks it also hosts the mindful-unlock flow
 * (port of UnlockView.swift) and, for every block, the emotion picker.
 */
class BlockActivity : ComponentActivity() {
    private var info by mutableStateOf<BlockInfo?>(null)

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        info = readInfo(intent)
        onBackPressedDispatcher.addCallback(this, object : OnBackPressedCallback(true) {
            override fun handleOnBackPressed() { goHome() }
        })
        setContent { FocusTheme { info?.let { BlockScreen(it, onHome = ::goHome, onDone = ::finish) } } }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        info = readInfo(intent)
    }

    override fun onStart() { super.onStart(); showing = true }
    override fun onStop() { super.onStop(); showing = false }

    /** Leave the blocked page: Home screen (via the service when it's running). */
    private fun goHome() {
        val svc = GuardService.instance
        if (svc != null) svc.performGlobalAction(AccessibilityService.GLOBAL_ACTION_HOME)
        else startActivity(Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_HOME).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        finish()
    }

    private fun readInfo(i: Intent): BlockInfo? {
        val host = i.getStringExtra("host") ?: return null
        return BlockInfo(
            host = host,
            url = i.getStringExtra("url") ?: "",
            title = i.getStringExtra("title") ?: "",
            reason = i.getStringExtra("reason") ?: "",
            source = runCatching { DecisionSource.valueOf(i.getStringExtra("source") ?: "") }.getOrDefault(DecisionSource.rule),
            strictSite = i.getStringExtra("strict"),
            attempts = i.getIntExtra("attempts", 0),
            unlocksLeft = i.getIntExtra("left", 0),
            wait = i.getIntExtra("wait", 30),
            canCorrect = i.getBooleanExtra("correct", false),
        )
    }

    companion object {
        @Volatile var showing = false

        fun intent(ctx: Context, b: BlockInfo): Intent = Intent(ctx, BlockActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_NO_ANIMATION)
            .putExtra("host", b.host).putExtra("url", b.url).putExtra("title", b.title)
            .putExtra("reason", b.reason).putExtra("source", b.source.name)
            .putExtra("strict", b.strictSite).putExtra("attempts", b.attempts)
            .putExtra("left", b.unlocksLeft).putExtra("wait", b.wait).putExtra("correct", b.canCorrect)
    }
}

private val quotes = listOf(
    "The feed will still be there later. This moment won't.",
    "One deep hour beats five scattered ones.",
    "You were about to do something important. Go do it.",
    "Boredom is the doorway to good ideas.",
)

private enum class Step { BLOCKED, INTENTION, HABIT, WAIT, DURATION, EXHAUSTED }
private enum class Reason(val label: String) {
    SPECIFIC("Look up something specific"), POST("Post or reply to someone"), BORED("Just checking / bored")
}

@Composable
private fun BlockScreen(info: BlockInfo, onHome: () -> Unit, onDone: () -> Unit) {
    val site = info.strictSite
    var step by remember(info) { mutableStateOf(Step.BLOCKED) }
    var emotion by remember(info) { mutableStateOf<Emotion?>(null) }
    var note by remember(info) { mutableStateOf("") }
    var reason by remember(info) { mutableStateOf<Reason?>(null) }
    var intention by remember(info) { mutableStateOf("") }
    var total by remember(info) { mutableIntStateOf(info.wait) }
    val quote = remember(info) { quotes.random() }
    val engine = Guard.engine

    fun logBlockEmotion(e: Emotion) {
        emotion = e
        Guard.logEmotion("block", e, site ?: info.host, info.host, info.url, info.source.name, note)
    }

    Surface(Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) {
        Column(
            Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(horizontal = 28.dp, vertical = 48.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(16.dp),
        ) {
            when (step) {
                Step.BLOCKED -> {
                    Breathe(84.dp)
                    Text(buildString { append(info.host); append(" is blocked") },
                        style = MaterialTheme.typography.headlineMedium, fontWeight = FontWeight.SemiBold, textAlign = TextAlign.Center)
                    SourceChip(info.source.label, info.reason)
                    if (site != null) {
                        Text("You felt a pull just now. That's a habit loop, not a need — and it fades in about a minute if you don't feed it.",
                            textAlign = TextAlign.Center)
                        Card(Modifier.fillMaxWidth()) {
                            Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                                Text("1. Notice it. What were you reaching for?", fontWeight = FontWeight.SemiBold)
                                Text("2. Breathe with the circle, three slow breaths.")
                                Text("3. Go back to the one thing you were doing before this.")
                            }
                        }
                    } else {
                        Text(quote, style = MaterialTheme.typography.titleMedium, textAlign = TextAlign.Center)
                    }

                    EmotionPicker(emotion, note, onNote = { note = it }, onPick = ::logBlockEmotion)

                    if (site != null) {
                        val left = maxOf(info.unlocksLeft, 0)
                        Text("Attempts today: ${info.attempts} · Unlocks left: $left" +
                            if (left > 0) " · Next unlock needs a ${info.wait}s wait" else "",
                            style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
                            textAlign = TextAlign.Center)
                    }
                    Button(onHome, Modifier.fillMaxWidth().height(52.dp)) { Text("Back to what I was doing") }
                    if (site != null) {
                        TextButton(onClick = {
                            step = if (engine.unlocksToday(site) >= Engine.MAX_UNLOCKS_PER_DAY) Step.EXHAUSTED else Step.INTENTION
                            total = engine.unlockWait(site)
                        }, enabled = info.unlocksLeft > 0) {
                            Text(if (info.unlocksLeft > 0) "I really need it — unlock…" else "No unlocks left today")
                        }
                    } else if (info.canCorrect) {
                        TextButton(onClick = {
                            Guard.markWrong(info.url, info.title, shouldBlock = false)
                            onDone()   // back to the browser; the page is now allowed
                        }) { Text("Wrong — this is for work") }
                    }
                }

                Step.INTENTION -> {
                    val s = site!!
                    Header("Why do you want $s?",
                        "Attempts today: ${Guard.settings.value.attempts[s] ?: 0} · Unlocks used: ${engine.unlocksToday(s)}/${Engine.MAX_UNLOCKS_PER_DAY}")
                    Reason.entries.forEach { r ->
                        Row(
                            Modifier.fillMaxWidth().clip(RoundedCornerShape(12.dp))
                                .background(MaterialTheme.colorScheme.surfaceVariant.copy(alpha = if (reason == r) 1f else 0.4f))
                                .selectable(reason == r) { reason = r }.padding(14.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            RadioButton(reason == r, onClick = { reason = r })
                            Text(r.label)
                        }
                    }
                    if (reason != null && reason != Reason.BORED) {
                        OutlinedTextField(intention, { intention = it }, Modifier.fillMaxWidth(), minLines = 2,
                            placeholder = { Text("Exactly what will you do? e.g. “reply to Sam’s thread about the launch”") })
                    }
                    if (emotion == null) EmotionPicker(null, note, onNote = { note = it }, onPick = { emotion = it }, compact = true)
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                        TextButton(onHome) { Text("Never mind") }
                        Button(
                            onClick = { if (reason == Reason.BORED) step = Step.HABIT else step = Step.WAIT },
                            enabled = reason != null && (reason == Reason.BORED || intention.trim().length >= 12),
                        ) { Text("Continue") }
                    }
                }

                Step.HABIT -> {
                    Header("That's the habit talking",
                        "Urges rise, peak and fade within a minute or two when you don't act on them. Every time you ride one out, the loop gets weaker.")
                    Button(onHome, Modifier.fillMaxWidth().height(52.dp)) { Text("Ride it out — close") }
                    TextButton(onClick = { total *= 2; step = Step.WAIT }) { Text("Unlock anyway (wait doubles)") }
                }

                Step.WAIT -> WaitStep(site!!, total, intention, onDone = { step = Step.DURATION }, onCancel = onHome)

                Step.DURATION -> {
                    val s = site!!
                    Header("Still want in?", "Pick a short window. $s locks itself again automatically.")
                    Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                        listOf(5, 10).forEach { m ->
                            OutlinedButton(onClick = {
                                engine.grantUnlock(s, m)
                                Guard.logEmotion("unlock", emotion ?: Emotion.other, s, info.host, info.url, info.source.name,
                                    note.ifBlank { intention.ifBlank { reason?.label ?: "" } })
                                onDone()
                            }, Modifier.weight(1f).height(52.dp)) { Text("$m minutes") }
                        }
                    }
                    Button(onHome, Modifier.fillMaxWidth().height(52.dp)) { Text("Actually, no — keep it locked") }
                }

                Step.EXHAUSTED -> {
                    Header("No unlocks left today",
                        "You've used all ${Engine.MAX_UNLOCKS_PER_DAY} unlocks for $site. It opens up again tomorrow.")
                    Button(onHome, Modifier.fillMaxWidth()) { Text("OK") }
                }
            }
        }
    }
}

/** The timer only runs while this screen is in front (RESUMED), like the Mac window. */
@Composable
private fun WaitStep(site: String, total: Int, intention: String, onDone: () -> Unit, onCancel: () -> Unit) {
    var remaining by remember { mutableIntStateOf(total) }
    var paused by remember { mutableStateOf(false) }
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    LaunchedEffect(Unit) {
        lifecycle.repeatOnLifecycle(Lifecycle.State.RESUMED) {
            paused = false
            try {
                while (remaining > 0) { delay(1000); remaining -= 1 }
                onDone()
            } finally { paused = true }
        }
    }
    Header("Breathe while you wait",
        if (paused) "Paused — the timer only runs while this screen is in front."
        else "Stay with it. If you still need $site after this, it's yours.")
    Box(Modifier.size(190.dp), contentAlignment = Alignment.Center) {
        CircularProgressIndicator(
            progress = { (total - remaining).toFloat() / maxOf(total, 1) },
            modifier = Modifier.fillMaxSize(), strokeWidth = 6.dp, strokeCap = StrokeCap.Round,
            trackColor = MaterialTheme.colorScheme.surfaceVariant,
        )
        Breathe(150.dp)
        Text("$remaining", fontSize = 40.sp, fontWeight = FontWeight.SemiBold)
    }
    if (intention.isNotBlank()) Text("Your intention: “$intention”", textAlign = TextAlign.Center,
        color = MaterialTheme.colorScheme.onSurfaceVariant)
    TextButton(onCancel) { Text("I don't need it anymore") }
}

@Composable
fun EmotionPicker(selected: Emotion?, note: String, onNote: (String) -> Unit, onPick: (Emotion) -> Unit, compact: Boolean = false) {
    Column(Modifier.fillMaxWidth(), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Text(if (selected == null) "What are you feeling right now?" else "Noted — thanks for checking in.",
            style = if (compact) MaterialTheme.typography.bodyMedium else MaterialTheme.typography.titleSmall)
        @OptIn(ExperimentalLayoutApi::class)
        FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.CenterHorizontally)) {
            Emotion.entries.forEach { e ->
                FilterChip(selected = selected == e, onClick = { if (selected == null || e != selected) onPick(e) },
                    label = { Text(e.label) })
            }
        }
        if (selected == Emotion.other || (selected == null && !compact && note.isNotEmpty())) {
            OutlinedTextField(note, onNote, Modifier.fillMaxWidth(), singleLine = true, placeholder = { Text("Name it (optional)") })
        }
    }
}

@Composable
private fun SourceChip(source: String, reason: String) {
    Surface(shape = RoundedCornerShape(50), color = MaterialTheme.colorScheme.primaryContainer) {
        Text("$source · $reason", Modifier.padding(horizontal = 14.dp, vertical = 6.dp),
            style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.onPrimaryContainer, textAlign = TextAlign.Center)
    }
}

@Composable
private fun Header(title: String, sub: String) {
    Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Text(title, style = MaterialTheme.typography.headlineSmall, fontWeight = FontWeight.SemiBold, textAlign = TextAlign.Center)
        Text(sub, textAlign = TextAlign.Center, color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

@Composable
private fun Breathe(size: androidx.compose.ui.unit.Dp) {
    val t = rememberInfiniteTransition(label = "breathe")
    val s by t.animateFloat(0.55f, 1f, infiniteRepeatable(tween(4000, easing = FastOutSlowInEasing), RepeatMode.Reverse), label = "s")
    Box(Modifier.size(size).scale(s).clip(CircleShape).background(MaterialTheme.colorScheme.primary.copy(alpha = 0.22f)))
}
