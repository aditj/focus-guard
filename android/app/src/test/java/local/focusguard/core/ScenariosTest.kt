package local.focusguard.core

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.time.ZoneId

/**
 * Port of Scenarios.swift (every case that doesn't need the model), in the same order:
 * one engine walks through the whole story, because link passes carry over between steps.
 */
class ScenariosTest {
    private var t = 1_764_590_400_000L   // 2025-12-01T12:00Z, a fixed "now"
    private lateinit var s: Engine

    @Before fun setUp() {
        s = Engine(Settings(work = "Building AI evaluation benchmarks and a macOS menu bar app in Swift"),
            clock = { t }, zone = ZoneId.of("UTC"))
    }

    private fun check(name: String, url: String, from: String? = null, title: String = "", expect: Verdict, source: DecisionSource? = null): Decision {
        val host = Domain.normalize(url) ?: ""
        val d = s.decide(PageInput(host, url, title), from)
        assertEquals("$name → ${d.label} via ${d.source.label}: ${d.reason}", expect, d.verdict)
        if (source != null) assertEquals("$name (source)", source, d.source)
        return d
    }

    @Test fun scenarios() {
        // — Hard block (x.com, instagram.com)
        check("x.com home", "https://x.com/home", expect = Verdict.distracting, source = DecisionSource.strict)
        check("x.com post typed in the browser", "https://x.com/sama/status/1234567890", expect = Verdict.distracting, source = DecisionSource.strict)
        check("x.com post opened from Slack", "https://x.com/sama/status/1234567890", from = "Slack", expect = Verdict.focus, source = DecisionSource.linkPass)
        check("…same post again (tab switch)", "https://x.com/sama/status/1234567890", expect = Verdict.focus, source = DecisionSource.linkPass)
        check("…its photo view", "https://x.com/sama/status/1234567890/photo/1", expect = Verdict.focus, source = DecisionSource.linkPass)
        check("…then clicking another post", "https://x.com/someone/status/999", expect = Verdict.distracting, source = DecisionSource.strict)
        check("…then the profile", "https://x.com/sama", expect = Verdict.distracting, source = DecisionSource.strict)
        check("x.com profile opened from Slack", "https://x.com/sama", from = "Slack", expect = Verdict.distracting, source = DecisionSource.strict)
        check("instagram reel from Messages", "https://www.instagram.com/reel/Cabc123/", from = "Messages", expect = Verdict.focus, source = DecisionSource.linkPass)
        check("instagram explore", "https://www.instagram.com/explore/", expect = Verdict.distracting, source = DecisionSource.strict)
        s.settings = s.settings.copy(focusOn = false)
        check("x.com while Focus is OFF", "https://x.com/home", expect = Verdict.distracting, source = DecisionSource.strict)
        s.settings = s.settings.copy(focusOn = true)
        s.pause(5)
        check("x.com while on a break", "https://x.com/home", expect = Verdict.distracting, source = DecisionSource.strict)
        check("reddit while on a break", "https://www.reddit.com/", expect = Verdict.unknown, source = DecisionSource.off)
        s.resume()
        s.grantUnlock("x.com", 5)
        check("x.com after mindful unlock", "https://x.com/home", expect = Verdict.focus, source = DecisionSource.unlocked)
        s.lockNow("x.com")
        assertEquals(60, s.unlockWait("x.com"))
        assertEquals(1, s.unlocksToday("x.com"))

        // — Smart blocking
        check("Google Doc about social media", "https://docs.google.com/document/d/1/edit", title = "Social media plan - Google Docs", expect = Verdict.focus, source = DecisionSource.rule)
        check("reddit front page", "https://www.reddit.com/", expect = Verdict.distracting, source = DecisionSource.rule)
        check("reddit front page opened from Slack", "https://www.reddit.com/", from = "Slack", expect = Verdict.distracting, source = DecisionSource.rule)
        check("reddit thread opened from Slack", "https://www.reddit.com/r/nba/comments/q/game_thread/", from = "Slack", title = "GAME THREAD", expect = Verdict.focus, source = DecisionSource.linkPass)
        check("YouTube home", "https://www.youtube.com/", expect = Verdict.distracting, source = DecisionSource.rule)
        check("YouTube Music", "https://music.youtube.com/watch?v=abc", title = "Lofi beats - YouTube Music", expect = Verdict.focus, source = DecisionSource.rule)
        check("Spotify web player", "https://open.spotify.com/playlist/37i9dQZF1DX8NTLI2TtZa6", expect = Verdict.focus, source = DecisionSource.rule)
        check("Apple Music", "https://music.apple.com/us/browse", expect = Verdict.focus, source = DecisionSource.rule)

        // — Corrections
        s.markWrong("https://www.espn.com/nba/story/_/id/1/ai-analytics", "How NBA teams use AI analytics", shouldBlock = false)
        check("corrected page is now allowed", "https://www.espn.com/nba/story/_/id/1/ai-analytics", title = "How NBA teams use AI analytics", expect = Verdict.focus, source = DecisionSource.correction)
    }
}

class EngineTest {
    private var t = 1_764_590_400_000L
    private fun engine(settings: Settings = Settings()) = Engine(settings, clock = { t }, zone = ZoneId.of("UTC"))
    private fun page(url: String, title: String = "") = PageInput(Domain.normalize(url)!!, url, title)

    @Test fun unlockWaitEscalatesAndCapsAtThreePerDay() {
        val e = engine()
        assertEquals(30, e.unlockWait("x.com"))
        e.grantUnlock("x.com", 5); assertEquals(60, e.unlockWait("x.com"))
        e.grantUnlock("x.com", 5); assertEquals(120, e.unlockWait("x.com"))
        e.grantUnlock("x.com", 10)
        assertEquals(3, e.unlocksToday("x.com"))
        val info = e.onBlocked(page("https://x.com/home"), Decision(Verdict.distracting, DecisionSource.strict, "x.com", ""))
        assertEquals(0, info.unlocksLeft)
        assertEquals("x.com", info.strictSite)
        assertEquals(1, info.attempts)
    }

    @Test fun unlockExpires() {
        val e = engine()
        e.grantUnlock("x.com", 5)
        assertEquals(DecisionSource.unlocked, e.decide(page("https://x.com/home"), null).source)
        t += 5 * Engine.MINUTE + 1
        e.housekeeping()
        assertEquals(DecisionSource.strict, e.decide(page("https://x.com/home"), null).source)
    }

    @Test fun countersResetNextDay() {
        val e = engine()
        e.grantUnlock("x.com", 5)
        e.onBlocked(page("https://x.com/home"), Decision(Verdict.distracting, DecisionSource.strict))
        e.housekeeping()
        t += Engine.DAY
        e.housekeeping()
        assertEquals(0, e.unlocksToday("x.com"))
        assertEquals(30, e.unlockWait("x.com"))
        assertTrue(e.settings.attempts.isEmpty())
    }

    @Test fun strictRemovalTakes24Hours() {
        val e = engine()
        e.requestStrictRemoval("instagram.com")
        t += Engine.DAY - 1000; e.housekeeping()
        assertTrue("instagram.com" in e.settings.strict)
        t += 2000; e.housekeeping()
        assertFalse("instagram.com" in e.settings.strict)
        assertEquals(DecisionSource.ai, e.decide(page("https://instagram.com/explore/"), null).source)
    }

    @Test fun neverBlockBeatsHardBlock() {
        val e = engine(Settings(allowed = listOf("x.com")))
        assertEquals(DecisionSource.allowList, e.decide(page("https://x.com/home"), null).source)
    }

    @Test fun blockListOnlyWhileFocusing() {
        val e = engine()
        assertTrue(e.addBlocked("https://www.espn.com/nba"))
        assertEquals(DecisionSource.yourList, e.decide(page("https://espn.com/"), null).source)
        e.pause(15)
        assertEquals(DecisionSource.off, e.decide(page("https://espn.com/"), null).source)
        assertEquals(listOf("x.com", "instagram.com"), e.dnsBlockedDomains())
    }

    @Test fun cannotAddHardBlockedSiteToNeverBlock() {
        val e = engine()
        assertFalse(e.addAllowed("x.com"))
        assertFalse(e.addBlocked("x.com"))
    }

    @Test fun appsAreHardBlockedWithoutLinkPasses() {
        val e = engine()
        assertEquals(Verdict.distracting, e.decideApp("x.com").verdict)
        e.settings = e.settings.copy(focusOn = false)
        assertEquals(Verdict.distracting, e.decideApp("instagram.com").verdict)
        e.grantUnlock("instagram.com", 10)
        assertEquals(DecisionSource.unlocked, e.decideApp("instagram.com").source)
    }

    @Test fun aiIsRequestedOnceAndCached() {
        val e = engine()
        var calls = 0
        e.aiAvailable = { true }
        e.requestAI = { _, _, _, _ -> calls++ }
        val p = page("https://www.reddit.com/r/funny/comments/b/my_cat/", "My cat did a thing : r/funny")
        assertEquals(Verdict.checking, e.decide(p, null).verdict)
        assertEquals(Verdict.checking, e.decide(p, null).verdict)
        assertEquals(1, calls)
        e.storeAIVerdict(p, AIVerdict(true, "entertainment", "Cat video", t))
        val d = e.decide(p, null)
        assertEquals(Verdict.distracting, d.verdict)
        assertEquals(DecisionSource.ai, d.source)
        assertEquals("Cat video", d.reason)
    }

    @Test fun modelFailureAllowsForTenMinutes() {
        val e = engine()
        e.aiAvailable = { true }
        val p = page("https://example.com/a/b")
        e.decide(p, null)
        e.storeAIVerdict(p, null)
        assertEquals(Verdict.focus, e.decide(p, null).verdict)
        t += 11 * Engine.MINUTE
        assertEquals(Verdict.checking, e.decide(p, null).verdict)
    }

    @Test fun modelUnavailableFallsBackToUnknown() {
        val e = engine()
        val d = e.decide(page("https://example.com/a/b"), null)
        assertEquals(Verdict.unknown, d.verdict)
    }

    @Test fun hostOnlyUrlDoesNotTriggerFeedRuleOrPass() {
        val e = engine()
        // The address bar showed only "reddit.com": the path is unknown, so no feed rule…
        val d = e.decide(PageInput("reddit.com", "https://reddit.com", pathKnown = false), null)
        assertEquals(DecisionSource.ai, d.source)
        // …and a hard-blocked site gets no link pass without a visible post path.
        val x = e.decide(PageInput("x.com", "https://x.com", pathKnown = false), "Slack")
        assertEquals(DecisionSource.strict, x.source)
    }
}

class RulesTest {
    private fun p(url: String) = PageInput(Domain.normalize(url)!!, url)

    @Test fun normalize() {
        assertEquals("x.com", Domain.normalize("https://www.X.com/home?x=1"))
        assertEquals("x.com", Domain.normalize("www.x.com"))
        assertEquals("localhost", Domain.normalize("localhost:3000"))
        assertNull(Domain.normalize("nonsense"))
        assertNull(Domain.normalize("  "))
    }

    @Test fun feedsMatchExactHostsOnly() {
        assertTrue(Rules.verdict(p("https://www.youtube.com/shorts/abc"))!!.distracting)
        assertTrue(Rules.verdict(p("https://old.reddit.com/r/all"))!!.distracting)
        assertTrue(Rules.verdict(p("https://www.linkedin.com/feed/"))!!.distracting)
        assertNull(Rules.verdict(p("https://www.reddit.com/r/LocalLLaMA/comments/a/x/")))
        assertNull(Rules.verdict(p("https://www.youtube.com/watch?v=abc")))
        assertFalse(Rules.verdict(p("https://music.youtube.com/"))!!.distracting)
        assertFalse(Rules.verdict(p("https://github.com/"))!!.distracting)
        assertFalse(Rules.verdict(p("http://localhost:8080/"))!!.distracting)
        assertFalse(Rules.verdict(p("https://en.wikipedia.org/wiki/Focus"))!!.distracting)
    }

    @Test fun contentLinks() {
        assertTrue(ContentLinks.isContentLink(p("https://x.com/a/status/123"), "x.com"))
        assertFalse(ContentLinks.isContentLink(p("https://x.com/a/status/abc"), "x.com"))
        assertFalse(ContentLinks.isContentLink(p("https://x.com/a"), "x.com"))
        assertTrue(ContentLinks.isContentLink(p("https://instagram.com/p/xyz/"), "instagram.com"))
        assertFalse(ContentLinks.isContentLink(p("https://instagram.com/explore/"), "instagram.com"))
        assertTrue(ContentLinks.isContentLink(p("https://reddit.com/r/a/comments/1/x"), "reddit.com"))
        assertTrue(ContentLinks.isContentLink(p("https://youtube.com/watch?v=1"), "youtube.com"))
    }

    @Test fun shortURLMatchesSwift() {
        assertEquals("youtube.com/watch?v=abc", PageInput("youtube.com", "https://www.youtube.com/watch?v=abc&t=10").shortURL)
        assertEquals("x.com/home", PageInput("x.com", "https://x.com/home?s=20").shortURL)
    }
}

class PromptTest {
    @Test fun decisionTableMatchesSwift() {
        assertFalse(Prompt.decide("work tool or document", false))
        assertFalse(Prompt.decide("search", false))
        assertTrue(Prompt.decide("feed or homepage", true))
        assertTrue(Prompt.decide("shopping", true))
        assertTrue(Prompt.decide("entertainment", false))
        assertFalse(Prompt.decide("entertainment", true))
        assertTrue(Prompt.decide("specific article, thread or video", false))
        assertFalse(Prompt.decide("specific article, thread or video", true))
    }

    @Test fun parsesThreeLineAnswer() {
        val r = Prompt.parse("reason: A cat video on r/funny, unrelated to the work.\nkind: specific article, thread or video\nrelevance: neither")!!
        assertEquals("specific article, thread or video", r.kind)
        assertEquals("neither", r.relevance)
        assertTrue(Prompt.verdict(r, 0).distracting)
    }

    @Test fun parsesSloppyAnswer() {
        val r = Prompt.parse("**Reason:** Thread about benchmarking small models.\n**Kind:** Thread\n**Relevance:** Related to the user's work.")!!
        assertEquals("specific article, thread or video", r.kind)
        assertEquals("related to the user's work", r.relevance)
        assertFalse(Prompt.verdict(r, 0).distracting)
        assertNull(Prompt.parse("I think it's fine"))
    }

    @Test fun promptIncludesCorrections() {
        val s = Prompt.instructions("feeds", "Swift app", listOf(Correction(url = "https://www.espn.com/nba/x", title = "AI in NBA", distracting = false, date = 0)))
        assertTrue(s.contains("espn.com/nba/x \"AI in NBA\" → focus"))
        assertTrue(s.contains("What the user is working on: Swift app"))
    }
}

class EmotionRecordTest {
    @Test fun shapeMatchesMac() {
        val json = kotlinx.serialization.json.Json { encodeDefaults = true; explicitNulls = false }
        val r = EmotionRecord(EmotionRecord.isoNow(1_764_590_400_123L), "block", Emotion.bored.name, "x.com", "x.com", "https://x.com/home", "strict")
        assertEquals("""{"ts":"2025-12-01T12:00:00Z","event":"block","emotion":"bored","site":"x.com","host":"x.com","url":"https://x.com/home","source":"strict","platform":"android"}""",
            json.encodeToString(EmotionRecord.serializer(), r))
    }
}
