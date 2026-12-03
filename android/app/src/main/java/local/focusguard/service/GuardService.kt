package local.focusguard.service

import android.accessibilityservice.AccessibilityService
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import android.view.inputmethod.InputMethodManager
import local.focusguard.Current
import local.focusguard.Guard
import local.focusguard.core.BlockInfo
import local.focusguard.core.Decision
import local.focusguard.core.PageInput
import local.focusguard.core.Url
import local.focusguard.core.Verdict
import local.focusguard.ui.BlockActivity

/**
 * Watches the foreground app. In a browser it reads the address bar; for the X and Instagram apps
 * it treats the app itself as the site. Blocked → full-screen block screen (or Home as a fallback).
 *
 * "Opened from another app" uses the same heuristic as the Mac app: a browser comes to the front
 * straight from a non-browser, non-launcher app (Slack, Messages…) and lands on a new site within 10 s.
 */
class GuardService : AccessibilityService() {

    data class Browser(val pkg: String, val name: String, val urlBarIds: List<String>)

    private val handler = Handler(Looper.getMainLooper())
    private var foregroundPkg: String? = null
    private var launchers: Set<String> = emptySet()
    private var keyboards: Set<String> = emptySet()

    private data class Arrival(val app: String, val at: Long, val hostBefore: String?)
    private var arrival: Arrival? = null
    private var lastObservedHost: String? = null
    private var lastPage: PageInput? = null
    private var lastPageBrowser: Browser? = null
    private var lastEvalKey: String? = null
    private var lastEvalAt = 0L
    private var lastBlockKey: String? = null
    private var lastBlockAt = 0L

    private val ticker = object : Runnable {
        override fun run() {
            Guard.update { housekeeping() }
            Guard.now.value = System.currentTimeMillis()
            arrival?.let { if (System.currentTimeMillis() - it.at > 10_000) arrival = null }
            // Re-check what's in front (unlock windows expire, AI verdicts arrive, breaks end).
            evaluateForeground(force = true)
            handler.postDelayed(this, 2_000)
        }
    }

    override fun onServiceConnected() {
        super.onServiceConnected()
        instance = this
        launchers = packageManager.queryIntentActivities(
            Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_HOME), PackageManager.MATCH_DEFAULT_ONLY
        ).map { it.activityInfo.packageName }.toSet()
        keyboards = runCatching {
            (getSystemService(INPUT_METHOD_SERVICE) as InputMethodManager).enabledInputMethodList.map { it.packageName }.toSet()
        }.getOrDefault(emptySet())
        Guard.reevaluate = { handler.post { evaluateForeground(force = true) } }
        handler.post(ticker)
    }

    override fun onDestroy() {
        handler.removeCallbacksAndMessages(null)
        if (instance === this) instance = null
        Guard.reevaluate = {}
        super.onDestroy()
    }

    override fun onInterrupt() {}

    override fun onAccessibilityEvent(event: AccessibilityEvent) {
        val pkg = event.packageName?.toString() ?: return
        if (pkg in keyboards || pkg == "com.android.systemui") return

        if (event.eventType == AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED && pkg != foregroundPkg) {
            appSwitched(from = foregroundPkg, to = pkg)
            foregroundPkg = pkg
            lastEvalKey = null   // fresh look when coming back (re-block the same page)
        }
        if (pkg != foregroundPkg) return
        if (BROWSERS.containsKey(pkg) || APP_SITES.containsKey(pkg)) {
            // Content changes fire constantly while a page loads; coalesce them.
            handler.removeCallbacks(debounced)
            handler.postDelayed(debounced, if (event.eventType == AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED) 50 else 350)
        }
    }

    private val debounced = Runnable { evaluateForeground(force = false) }

    private fun appSwitched(from: String?, to: String) {
        if (!BROWSERS.containsKey(to) || from == null) return
        if (BROWSERS.containsKey(from) || from in launchers || from == packageName) return
        val label = runCatching { packageManager.getApplicationLabel(packageManager.getApplicationInfo(from, 0)).toString() }
            .getOrDefault("another app")
        arrival = Arrival(label, System.currentTimeMillis(), lastObservedHost)
    }

    private fun evaluateForeground(force: Boolean) {
        val pkg = foregroundPkg ?: return
        APP_SITES[pkg]?.let { site -> evaluateApp(pkg, site); return }
        val browser = BROWSERS[pkg] ?: return
        val root = rootInActiveWindow ?: return
        val raw = readUrl(root, browser) ?: return
        val page = toPage(raw) ?: return
        val key = pkg + "|" + page.url
        val t = System.currentTimeMillis()
        if (!force && key == lastEvalKey && t - lastEvalAt < 1_500) return
        lastEvalKey = key; lastEvalAt = t

        var arrivedFrom: String? = null
        arrival?.let { a -> if (page.host != a.hostBefore) { arrivedFrom = a.app; arrival = null } }
        lastObservedHost = page.host
        lastPage = page; lastPageBrowser = browser

        val decision = Guard.engine.decide(page, arrivedFrom)
        Guard.setCurrent(Current(page.host, page.url, page.title, browser.name, decision))
        val shouldBlock = decision.verdict == Verdict.distracting
        Guard.log(page, decision, shouldBlock)
        if (shouldBlock) block(page, decision)
    }

    private fun evaluateApp(pkg: String, site: String) {
        val page = PageInput(site, "app:$pkg", APP_NAMES[pkg] ?: site, pathKnown = false)
        val decision = Guard.engine.decideApp(site)
        Guard.setCurrent(Current(site, page.url, page.title, APP_NAMES[pkg] ?: pkg, decision))
        val shouldBlock = decision.verdict == Verdict.distracting
        Guard.log(page, decision, shouldBlock)
        if (shouldBlock) block(page, decision)
    }

    private fun block(page: PageInput, d: Decision) {
        if (BlockActivity.showing) return
        val key = page.url
        val t = System.currentTimeMillis()
        if (key == lastBlockKey && t - lastBlockAt < 1_000) return
        lastBlockKey = key; lastBlockAt = t
        val info: BlockInfo = Guard.engine.onBlocked(page, d)
        try {
            startActivity(BlockActivity.intent(this, info).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        } catch (e: Exception) {
            Log.w(TAG, "block screen failed, sending Home", e)
            performGlobalAction(GLOBAL_ACTION_HOME)
        }
    }

    /** The address bar's text, or null while the user is typing in it. */
    private fun readUrl(root: AccessibilityNodeInfo, b: Browser): String? {
        for (id in b.urlBarIds) {
            val nodes = runCatching { root.findAccessibilityNodeInfosByViewId(id) }.getOrNull().orEmpty()
            val n = nodes.firstOrNull() ?: continue
            if (n.isFocused && n.className?.contains("EditText") == true) return null
            val text = n.text?.toString()?.trim().orEmpty()
            if (text.isNotEmpty() && !text.contains(' ')) return text
        }
        return null
    }

    private fun toPage(raw: String): PageInput? {
        val lower = raw.lowercase()
        if (lower.startsWith("chrome://") || lower.startsWith("about:") || lower.startsWith("edge://") ||
            lower.startsWith("file://") || lower.startsWith("content://") || lower.startsWith("internet://")) return null
        val url = if (raw.contains("://")) raw else "https://$raw"
        var host = Url.host(url) ?: return null
        if (!host.contains('.') && host != "localhost") return null
        if (host.startsWith("www.")) host = host.removePrefix("www.")
        val afterScheme = url.substringAfter("://")
        val pathKnown = afterScheme.contains('/')
        return PageInput(host, url, "", pathKnown)
    }

    companion object {
        private const val TAG = "FocusGuard.Service"
        @Volatile var instance: GuardService? = null

        val BROWSERS: Map<String, Browser> = listOf(
            Browser("com.android.chrome", "Chrome", listOf("com.android.chrome:id/url_bar")),
            Browser("com.chrome.beta", "Chrome Beta", listOf("com.chrome.beta:id/url_bar")),
            Browser("com.chrome.dev", "Chrome Dev", listOf("com.chrome.dev:id/url_bar")),
            Browser("com.brave.browser", "Brave", listOf("com.brave.browser:id/url_bar")),
            Browser("com.microsoft.emmx", "Edge", listOf("com.microsoft.emmx:id/url_bar")),
            Browser("com.sec.android.app.sbrowser", "Samsung Internet", listOf(
                "com.sec.android.app.sbrowser:id/location_bar_edit_text",
                "com.sec.android.app.sbrowser:id/custom_tab_toolbar_url_bar_text")),
            Browser("org.mozilla.firefox", "Firefox", listOf(
                "org.mozilla.firefox:id/mozac_browser_toolbar_url_view",
                "org.mozilla.firefox:id/url_bar_title")),
        ).associateBy { it.pkg }

        /** Native apps treated as their site. */
        val APP_SITES = mapOf(
            "com.twitter.android" to "x.com",
            "com.instagram.android" to "instagram.com",
        )
        val APP_NAMES = mapOf("com.twitter.android" to "X app", "com.instagram.android" to "Instagram app")
    }
}
