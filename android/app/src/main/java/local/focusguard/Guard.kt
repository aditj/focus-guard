package local.focusguard

import android.app.Application
import android.content.Context
import android.content.Intent
import android.util.Log
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.builtins.MapSerializer
import kotlinx.serialization.builtins.serializer
import kotlinx.serialization.json.Json
import local.focusguard.ai.NanoClassifier
import local.focusguard.core.AIVerdict
import local.focusguard.core.ActivityEntry
import local.focusguard.core.Decision
import local.focusguard.core.Emotion
import local.focusguard.core.EmotionRecord
import local.focusguard.core.Engine
import local.focusguard.core.EvalCase
import local.focusguard.core.PageInput
import local.focusguard.core.Settings
import local.focusguard.core.Verdict
import local.focusguard.service.DnsVpnService
import java.io.File

class FocusGuardApp : Application() {
    override fun onCreate() {
        super.onCreate()
        Guard.init(this)
    }
}

/** What the accessibility service last saw. */
data class Current(val host: String, val url: String, val title: String, val app: String, val decision: Decision)

/**
 * App-wide state: the decision [Engine], persistence, the activity log and the emotion log.
 * The Android counterpart of AppState.swift (minus the browser polling, which lives in GuardService).
 */
object Guard {
    private const val TAG = "FocusGuard"
    val json = Json { ignoreUnknownKeys = true; encodeDefaults = true; explicitNulls = false }

    lateinit var app: Context; private set
    val engine = Engine()
    val ai = NanoClassifier()
    val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)

    private val _settings = MutableStateFlow(Settings())
    val settings: StateFlow<Settings> = _settings
    private val _activity = MutableStateFlow<List<ActivityEntry>>(emptyList())
    val activity: StateFlow<List<ActivityEntry>> = _activity
    private val _current = MutableStateFlow<Current?>(null)
    val current: StateFlow<Current?> = _current
    /** Ticks every second while something time-based is showing, so the UI can recompute. */
    val now = MutableStateFlow(System.currentTimeMillis())

    /** Re-evaluate the current page (set by the accessibility service). */
    var reevaluate: () -> Unit = {}

    private val prefs by lazy { app.getSharedPreferences("focusguard", Context.MODE_PRIVATE) }
    private val cacheSer = MapSerializer(String.serializer(), AIVerdict.serializer())
    private val activitySer = ListSerializer(ActivityEntry.serializer())

    fun init(context: Context) {
        app = context.applicationContext
        prefs.getString("settings.v1", null)?.let { s ->
            runCatching { engine.settings = json.decodeFromString(Settings.serializer(), s) }
                .onFailure { Log.w(TAG, "settings unreadable, using defaults", it) }
        }
        prefs.getString("aiCache.v2", null)?.let { s ->
            runCatching { engine.aiCache.putAll(json.decodeFromString(cacheSer, s).filter { it.value.date > System.currentTimeMillis() - Engine.DAY }) }
        }
        prefs.getString("activity.v1", null)?.let { s -> runCatching { _activity.value = json.decodeFromString(activitySer, s) } }
        _settings.value = engine.settings

        engine.onSettingsChanged = { s ->
            val dnsChanged = s.dnsBlock != _settings.value.dnsBlock
            _settings.value = s
            prefs.edit().putString("settings.v1", json.encodeToString(Settings.serializer(), s)).apply()
            if (dnsChanged) DnsVpnService.refresh(app)
        }
        if (engine.settings.dnsBlock) DnsVpnService.refresh(app)
        engine.onEvalCase = { appendLine("corrections.jsonl", json.encodeToString(EvalCase.serializer(), it)) }
        engine.aiAvailable = { ai.isAvailable }
        engine.aiStatus = { ai.statusText }
        engine.requestAI = { page, goal, work, examples ->
            scope.launch {
                val v = withContext(Dispatchers.Default) { ai.classify(page, goal, work, examples) }
                engine.storeAIVerdict(page, v)
                persistCache()
                reevaluate()   // act immediately instead of waiting for the next event
            }
        }
        scope.launch { ai.refresh() }
    }

    fun update(block: Engine.() -> Unit) { engine.block() }

    fun setSettings(transform: (Settings) -> Settings) { engine.settings = transform(engine.settings) }

    fun contextChanged() { engine.contextChanged(); persistCache() }

    fun setCurrent(c: Current?) { if (_current.value != c) _current.value = c }

    fun log(p: PageInput, decision: Decision, blocked: Boolean) {
        if (decision.verdict == Verdict.checking) return
        val list = _activity.value
        val first = list.firstOrNull()
        if (first != null && first.url == p.url && !blocked) {
            if (first.decision != decision) _activity.value = listOf(first.copy(decision = decision)) + list.drop(1)
            return
        }
        _activity.value = (listOf(ActivityEntry(host = p.host, url = p.url, title = p.title, decision = decision,
            blocked = blocked, date = System.currentTimeMillis())) + list).take(80)
        prefs.edit().putString("activity.v1", json.encodeToString(activitySer, _activity.value)).apply()
    }

    fun markWrong(url: String, title: String, shouldBlock: Boolean) {
        engine.markWrong(url, title, shouldBlock)
        persistCache()
        _activity.value = _activity.value.map { if (it.url == url) it.copy(corrected = true) else it }
    }

    fun logEmotion(event: String, emotion: Emotion, site: String, host: String, url: String, source: String, note: String? = null) {
        val rec = EmotionRecord(EmotionRecord.isoNow(System.currentTimeMillis()), event, emotion.name, site, host, url, source,
            note = note?.takeIf { it.isNotBlank() })
        appendLine("emotions.jsonl", json.encodeToString(EmotionRecord.serializer(), rec))
    }

    fun file(name: String): File = File(app.filesDir, name)

    private fun appendLine(name: String, line: String) {
        runCatching { file(name).appendText(line + "\n") }.onFailure { Log.w(TAG, "append $name failed", it) }
    }

    private fun persistCache() {
        prefs.edit().putString("aiCache.v2", json.encodeToString(cacheSer, engine.aiCache.toMap())).apply()
    }

    fun shareFile(context: Context, name: String) {
        val f = file(name)
        if (!f.exists()) f.writeText("")
        val text = f.readText()
        val send = Intent(Intent.ACTION_SEND).apply {
            type = "text/plain"
            putExtra(Intent.EXTRA_SUBJECT, "Focus Guard $name")
            putExtra(Intent.EXTRA_TEXT, text)
        }
        context.startActivity(Intent.createChooser(send, "Export $name").addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
    }
}
