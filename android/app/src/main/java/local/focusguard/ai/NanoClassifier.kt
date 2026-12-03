package local.focusguard.ai

import android.util.Log
import com.google.mlkit.genai.common.DownloadStatus
import com.google.mlkit.genai.common.FeatureStatus
import com.google.mlkit.genai.common.GenAiException
import com.google.mlkit.genai.prompt.Generation
import com.google.mlkit.genai.prompt.GenerativeModel
import com.google.mlkit.genai.prompt.TextPart
import com.google.mlkit.genai.prompt.generateContentRequest
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import local.focusguard.core.AIVerdict
import local.focusguard.core.Correction
import local.focusguard.core.PageInput
import local.focusguard.core.Prompt

/**
 * Gemini Nano (AICore) through the ML Kit GenAI Prompt API. Nothing leaves the phone.
 * Mirrors AIClassifier.swift: reason → kind → relevance, then code decides.
 */
class NanoClassifier {
    enum class State { CHECKING, AVAILABLE, DOWNLOADABLE, DOWNLOADING, UNAVAILABLE }

    private val _state = MutableStateFlow(State.CHECKING)
    val state: StateFlow<State> = _state
    private val _detail = MutableStateFlow("")
    val detail: StateFlow<String> = _detail

    private val model: GenerativeModel? = try { Generation.getClient() } catch (t: Throwable) { null }

    val isAvailable: Boolean get() = _state.value == State.AVAILABLE

    val statusText: String
        get() = when (_state.value) {
            State.AVAILABLE -> "Gemini Nano on-device · ready"
            State.DOWNLOADABLE -> "Gemini Nano can be downloaded — open Focus Guard → Smart blocking"
            State.DOWNLOADING -> "Gemini Nano is downloading — try again soon"
            State.CHECKING -> "Checking the on-device model…"
            State.UNAVAILABLE -> "This phone can't run Gemini Nano — using rules and lists only"
        } + (_detail.value.takeIf { it.isNotEmpty() }?.let { " ($it)" } ?: "")

    suspend fun refresh() {
        val m = model ?: run { _state.value = State.UNAVAILABLE; return }
        _state.value = try {
            when (m.checkStatus()) {
                FeatureStatus.AVAILABLE -> State.AVAILABLE
                FeatureStatus.DOWNLOADABLE -> State.DOWNLOADABLE
                FeatureStatus.DOWNLOADING -> State.DOWNLOADING
                else -> State.UNAVAILABLE
            }
        } catch (t: Throwable) {
            Log.w(TAG, "checkStatus failed", t)
            _detail.value = t.message ?: t.javaClass.simpleName
            State.UNAVAILABLE
        }
        if (_state.value == State.AVAILABLE) runCatching { m.warmup() }
    }

    suspend fun download() {
        val m = model ?: return
        try {
            m.download().collect { s ->
                when (s) {
                    is DownloadStatus.DownloadStarted -> _state.value = State.DOWNLOADING
                    is DownloadStatus.DownloadCompleted -> _state.value = State.AVAILABLE
                    is DownloadStatus.DownloadFailed -> { _detail.value = s.e.message ?: "download failed"; _state.value = State.DOWNLOADABLE }
                    else -> {}
                }
            }
        } catch (t: Throwable) {
            _detail.value = t.message ?: "download failed"
        }
        refresh()
    }

    /** Returns null when the model can't decide (unavailable / error). Callers then allow. */
    suspend fun classify(page: PageInput, goal: String, work: String, examples: List<Correction>): AIVerdict? {
        val m = model ?: return null
        if (!isAvailable) return null
        val req = generateContentRequest(TextPart(Prompt.full(page, goal, work, examples))) {
            temperature = 0f
            topK = 1
            candidateCount = 1
            maxOutputTokens = 120
        }
        return try {
            val text = m.generateContent(req).candidates.firstOrNull()?.text ?: return null
            val parsed = Prompt.parse(text) ?: run { Log.w(TAG, "unparsed: $text"); return null }
            Prompt.verdict(parsed, System.currentTimeMillis())
        } catch (e: GenAiException) {
            Log.w(TAG, "generate failed: ${e.errorCode}", e)
            _detail.value = e.message ?: "error ${e.errorCode}"
            null
        } catch (t: Throwable) {
            Log.w(TAG, "generate failed", t)
            null
        }
    }

    companion object { private const val TAG = "FocusGuard.AI" }
}
