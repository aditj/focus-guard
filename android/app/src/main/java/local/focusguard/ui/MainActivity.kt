package local.focusguard.ui

import android.annotation.SuppressLint
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.net.VpnService
import android.os.Bundle
import android.os.PowerManager
import android.provider.Settings as AndroidSettings
import android.text.format.DateUtils
import androidx.activity.ComponentActivity
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.repeatOnLifecycle
import kotlinx.coroutines.launch
import local.focusguard.Guard
import local.focusguard.ai.NanoClassifier
import local.focusguard.core.ActivityEntry
import local.focusguard.core.Engine
import local.focusguard.core.PageInput
import local.focusguard.core.Verdict
import local.focusguard.service.GuardService

class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContent { FocusTheme { MainScreen() } }
    }
}

private data class Perms(val accessibility: Boolean, val overlay: Boolean, val battery: Boolean)

private fun readPerms(ctx: Context): Perms {
    val me = ComponentName(ctx, GuardService::class.java).flattenToString()
    val enabled = AndroidSettings.Secure.getString(ctx.contentResolver, AndroidSettings.Secure.ENABLED_ACCESSIBILITY_SERVICES).orEmpty()
    val pm = ctx.getSystemService(Context.POWER_SERVICE) as PowerManager
    return Perms(
        accessibility = enabled.split(':').any { it.equals(me, ignoreCase = true) },
        overlay = AndroidSettings.canDrawOverlays(ctx),
        battery = pm.isIgnoringBatteryOptimizations(ctx.packageName),
    )
}

@SuppressLint("BatteryLife")
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun MainScreen() {
    val ctx = LocalContext.current
    val settings by Guard.settings.collectAsStateWithLifecycle()
    val current by Guard.current.collectAsStateWithLifecycle()
    val activity by Guard.activity.collectAsStateWithLifecycle()
    val now by Guard.now.collectAsStateWithLifecycle()
    val aiState by Guard.ai.state.collectAsStateWithLifecycle()
    val engine = Guard.engine
    val scope = rememberCoroutineScope()

    var perms by remember { mutableStateOf(readPerms(ctx)) }
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    LaunchedEffect(Unit) {
        lifecycle.repeatOnLifecycle(Lifecycle.State.RESUMED) {
            perms = readPerms(ctx)
            Guard.update { housekeeping() }
            Guard.ai.refresh()
            while (true) { kotlinx.coroutines.delay(1000); Guard.now.value = System.currentTimeMillis() }
        }
    }
    val vpnConsent = rememberLauncherForActivityResult(ActivityResultContracts.StartActivityForResult()) { r ->
        if (r.resultCode == android.app.Activity.RESULT_OK) Guard.setSettings { it.copy(dnsBlock = true) }
    }

    Scaffold(topBar = { TopAppBar(title = { Text("Focus Guard") }) }) { pad ->
        LazyColumn(Modifier.padding(pad).fillMaxSize(), contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
            if (!perms.accessibility || !perms.overlay || !perms.battery) item {
                Section("Set up") {
                    PermRow("Accessibility", "Reads the browser's address bar and spots the X / Instagram apps.", perms.accessibility) {
                        ctx.startActivity(Intent(AndroidSettings.ACTION_ACCESSIBILITY_SETTINGS))
                    }
                    PermRow("Display over other apps", "Lets the block screen open on top of the browser.", perms.overlay) {
                        ctx.startActivity(Intent(AndroidSettings.ACTION_MANAGE_OVERLAY_PERMISSION, Uri.parse("package:${ctx.packageName}")))
                    }
                    PermRow("Ignore battery optimization", "Keeps the guard running in the background.", perms.battery) {
                        ctx.startActivity(Intent(AndroidSettings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS, Uri.parse("package:${ctx.packageName}")))
                    }
                }
            }

            item {
                Section("Now") {
                    val c = current
                    if (c == null) Text("Nothing judged yet. Open a page in Chrome, Brave, Edge, Samsung Internet or Firefox.",
                        color = MaterialTheme.colorScheme.onSurfaceVariant)
                    else {
                        Text("${c.app} · ${c.host}", fontWeight = FontWeight.SemiBold)
                        DecisionLine(c.decision.label, c.decision.source.label, c.decision.reason, c.decision.verdict)
                    }
                    Text("Blocked today: ${settings.blockedToday} · model calls: ${settings.aiCallsToday}",
                        style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
            }

            item {
                Section("Focus") {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text("Focus mode", Modifier.weight(1f))
                        Switch(settings.focusOn, { on -> Guard.setSettings { it.copy(focusOn = on) } })
                    }
                    key(now) {
                        if (engine.isPaused) {
                            Row(verticalAlignment = Alignment.CenterVertically) {
                                Text("On a break · ${engine.remaining(settings.pausedUntil)} left", Modifier.weight(1f))
                                TextButton({ Guard.update { resume() } }) { Text("Resume") }
                            }
                        } else if (settings.focusOn) {
                            Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                                Text("Take a break:", Modifier.weight(1f))
                                listOf(5, 15, 30).forEach { m -> OutlinedButton({ Guard.update { pause(m) } }) { Text("${m}m") } }
                            }
                        }
                        Text("Breaks and Focus off never lift hard blocks.", style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant)
                        engine.activeUnlocks.forEach { (site, until) ->
                            Row(verticalAlignment = Alignment.CenterVertically) {
                                Text("$site unlocked · ${engine.remaining(until)}", Modifier.weight(1f))
                                TextButton({ Guard.update { lockNow(site) } }) { Text("Lock now") }
                            }
                        }
                    }
                    var work by remember(settings.work) { mutableStateOf(settings.work) }
                    OutlinedTextField(work, { work = it }, Modifier.fillMaxWidth(), label = { Text("What are you working on today?") },
                        minLines = 2, trailingIcon = {
                            if (work != settings.work) TextButton({ Guard.setSettings { it.copy(work = work.trim()) }; Guard.contextChanged() }) { Text("Save") }
                        })
                }
            }

            item {
                Section("Hard block") {
                    Text("Always on, even with Focus off. Unlocking takes a reason, a 30/60/120s wait and gives 5–10 min, at most ${Engine.MAX_UNLOCKS_PER_DAY}× a day. Removing a site takes 24 h. The X and Instagram apps count too.",
                        style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    settings.strict.forEach { d ->
                        val pending = settings.pendingRemoval[d]
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Column(Modifier.weight(1f)) {
                                Text(d)
                                Text("Attempts today: ${settings.attempts[d] ?: 0} · unlocks ${engine.unlocksToday(d)}/${Engine.MAX_UNLOCKS_PER_DAY}" +
                                    (pending?.let { " · removed in ${engine.remaining(it)}" } ?: ""),
                                    style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                            }
                            if (pending != null) TextButton({ Guard.update { cancelStrictRemoval(d) } }) { Text("Keep") }
                            else TextButton({ Guard.update { requestStrictRemoval(d) } }) { Text("Remove (24 h)") }
                        }
                    }
                    AddField("Add a site to hard block") { Guard.engine.addStrict(it) }
                }
            }

            item {
                Section("Block while focusing") {
                    settings.blocked.forEach { d -> ListRow(d) { Guard.update { removeBlocked(d) } } }
                    AddField("Add a site") { Guard.engine.addBlocked(it) }
                }
            }

            item {
                Section("Never block") {
                    settings.allowed.forEach { d -> ListRow(d) { Guard.update { removeAllowed(d) } } }
                    AddField("Add a site") { Guard.engine.addAllowed(it) }
                }
            }

            item {
                Section("Smart blocking") {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Column(Modifier.weight(1f)) {
                            Text("Judge each page with the on-device model")
                            Text(Guard.ai.statusText, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                        Switch(settings.aiEnabled, { on -> Guard.setSettings { it.copy(aiEnabled = on) } })
                    }
                    if (aiState == NanoClassifier.State.DOWNLOADABLE) {
                        OutlinedButton({ scope.launch { Guard.ai.download() } }) { Text("Download Gemini Nano") }
                    }
                    if (aiState == NanoClassifier.State.AVAILABLE) ModelTest()
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Column(Modifier.weight(1f)) {
                            Text("Link passes")
                            Text("A page opened from another app (Slack, Messages) is allowed. On hard-blocked sites only single posts qualify; feeds never do.",
                                style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                        Switch(settings.linkPasses, { on -> Guard.setSettings { it.copy(linkPasses = on) } })
                    }
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Column(Modifier.weight(1f)) {
                            Text("DNS blocker (optional)")
                            Text("A local VPN refuses listed domains in every app. Whole domains only, so link passes don't apply. Turn off Private DNS for it to work.",
                                style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                        Switch(settings.dnsBlock, { on ->
                            if (!on) Guard.setSettings { it.copy(dnsBlock = false) }
                            else {
                                val consent = VpnService.prepare(ctx)
                                if (consent != null) vpnConsent.launch(consent) else Guard.setSettings { it.copy(dnsBlock = true) }
                            }
                        })
                    }
                }
            }

            item {
                Section("Logs") {
                    Text("Same JSONL format as the Mac app.", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        OutlinedButton({ Guard.shareFile(ctx, "emotions.jsonl") }) { Text("Export emotion log") }
                        OutlinedButton({ Guard.shareFile(ctx, "corrections.jsonl") }) { Text("Export corrections") }
                    }
                }
            }

            item { Text("Recent", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold) }
            if (activity.isEmpty()) item { Text("No pages judged yet.", color = MaterialTheme.colorScheme.onSurfaceVariant) }
            items(activity, key = { it.id }) { RecentRow(it) }
        }
    }
}

@Composable
private fun RecentRow(e: ActivityEntry) {
    var open by remember { mutableStateOf(false) }
    Card(Modifier.fillMaxWidth().clickable { open = !open }) {
        Column(Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(if (e.blocked) "⛔" else if (e.decision.verdict == Verdict.focus) "✓" else "·", Modifier.width(24.dp))
                Column(Modifier.weight(1f)) {
                    Text(e.title.ifEmpty { e.host }, maxLines = 1, overflow = TextOverflow.Ellipsis, fontWeight = FontWeight.Medium)
                    Text("${e.decision.label} · ${e.decision.source.label} · ${DateUtils.getRelativeTimeSpanString(e.date)}",
                        style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
            }
            if (open) {
                Text(e.url, style = MaterialTheme.typography.bodySmall, maxLines = 2, overflow = TextOverflow.Ellipsis)
                if (e.decision.detail.isNotEmpty()) Text("Kind: ${e.decision.detail}", style = MaterialTheme.typography.bodySmall)
                Text("Why: ${e.decision.reason.ifEmpty { "—" }}", style = MaterialTheme.typography.bodySmall)
                val judged = e.decision.verdict == Verdict.focus || e.decision.verdict == Verdict.distracting
                if (e.corrected) Text("Corrected — thanks.", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.primary)
                else if (judged && !e.url.startsWith("app:")) TextButton({
                    Guard.markWrong(e.url, e.title, shouldBlock = e.decision.verdict == Verdict.focus)
                }) { Text(if (e.decision.verdict == Verdict.focus) "Wrong — should be blocked" else "Wrong — it's for work") }
            }
        }
    }
}

@Composable
private fun ModelTest() {
    var url by remember { mutableStateOf("https://www.reddit.com/r/funny/comments/b/my_cat/") }
    var title by remember { mutableStateOf("My cat did a thing : r/funny") }
    var result by remember { mutableStateOf("") }
    val scope = rememberCoroutineScope()
    Text("Try the model", style = MaterialTheme.typography.labelLarge)
    OutlinedTextField(url, { url = it }, Modifier.fillMaxWidth(), singleLine = true, label = { Text("URL") })
    OutlinedTextField(title, { title = it }, Modifier.fillMaxWidth(), singleLine = true, label = { Text("Page title") })
    Row(verticalAlignment = Alignment.CenterVertically) {
        OutlinedButton({
            result = "Asking…"
            scope.launch {
                val s = Guard.settings.value
                val host = local.focusguard.core.Domain.normalize(url) ?: ""
                val v = Guard.ai.classify(PageInput(host, url, title), s.goal, s.work, s.corrections.takeLast(12))
                result = v?.let { "${if (it.distracting) "Distracting" else "Focus"} · ${it.category} — ${it.reason}" } ?: "No answer (${Guard.ai.statusText})"
            }
        }) { Text("Classify") }
    }
    if (result.isNotEmpty()) Text(result, style = MaterialTheme.typography.bodySmall)
}

@Composable
private fun DecisionLine(label: String, source: String, reason: String, v: Verdict) {
    val color = when (v) {
        Verdict.distracting -> MaterialTheme.colorScheme.error
        Verdict.focus -> MaterialTheme.colorScheme.primary
        else -> MaterialTheme.colorScheme.onSurfaceVariant
    }
    Text("$label · $source", color = color, fontWeight = FontWeight.Medium)
    if (reason.isNotEmpty()) Text(reason, style = MaterialTheme.typography.bodySmall)
}

@Composable
private fun Section(title: String, content: @Composable ColumnScope.() -> Unit) {
    Card(Modifier.fillMaxWidth()) {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text(title, style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
            content()
        }
    }
}

@Composable
private fun PermRow(title: String, sub: String, granted: Boolean, open: () -> Unit) {
    Row(verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.weight(1f)) {
            Text((if (granted) "✓ " else "• ") + title, fontWeight = FontWeight.Medium)
            Text(sub, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        if (!granted) Button(open) { Text("Grant") }
    }
}

@Composable
private fun ListRow(d: String, remove: () -> Unit) {
    Row(verticalAlignment = Alignment.CenterVertically) {
        Text(d, Modifier.weight(1f))
        TextButton(remove) { Text("Remove") }
    }
}

@Composable
private fun AddField(hint: String, add: (String) -> Boolean) {
    var text by remember { mutableStateOf("") }
    var error by remember { mutableStateOf(false) }
    OutlinedTextField(text, { text = it; error = false }, Modifier.fillMaxWidth(), singleLine = true,
        label = { Text(hint) }, isError = error,
        supportingText = if (error) {{ Text("Not a domain, or already listed") }} else null,
        trailingIcon = { TextButton({ if (add(text)) text = "" else error = true }, enabled = text.isNotBlank()) { Text("Add") } })
}
