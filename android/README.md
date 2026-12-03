# Focus Guard for Android

The Android port of the Focus Guard macOS menu bar app (`../Sources/FocusGuard`). Same three tiers, same decision order, same rules, same unlock friction, and same log formats.

| Tier | What it does | How hard it is to get around |
|---|---|---|
| **Hard block** (x.com, instagram.com, **and their apps**) | Always on, even when Focus is off or you're on a break | Pick a reason, then wait 30s (60s, 120s… after each unlock). The timer pauses if you leave the screen. You get a 5 or 10 min window, at most 3 times a day. Removing a site takes 24 h. |
| **Block while focusing** | Your own list | A break lifts it |
| **Smart blocking** | Gemini Nano judges each **page**, not each domain | Tap "Wrong" to correct it |

## Decision order

1. Never-block list
2. Hard block (unlock or link pass, otherwise blocked)
3. Focus off or on a break → allowed
4. Block list
5. Your corrections (exact page)
6. A link pass already granted
7. Built-in rules: work tools and music sites are always allowed, and feeds (reddit.com/, youtube.com/, LinkedIn feed…) are always blocked. Only exact hosts count, so music.youtube.com isn't treated as YouTube.
8. Opened from another app (Slack, Messages…) → that page is allowed
9. On-device model: Gemini Nano writes a reason, then picks a page kind and a relevance label. Code makes the final call with the same table as the Mac app. If the model isn't available, the page isn't judged (allowed), and rules and lists still apply.

Every decision shows its source and reason: in the app under **Now** and **Recent** (tap a row), and on the block screen.

## Install

### Build it

```bash
cd android
export JAVA_HOME=/opt/homebrew/opt/openjdk@17      # JDK 17 (brew install openjdk@17)
./gradlew assembleDebug                             # → app/build/outputs/apk/debug/app-debug.apk
./gradlew testDebugUnitTest                         # decision-logic tests (ported from Scenarios.swift)
```

The Android SDK is expected at `~/Library/Android/sdk`, as set in `local.properties`. To install it instead with Homebrew: `brew install --cask android-commandlinetools`, then `sdkmanager "platforms;android-36" "build-tools;36.0.0" "platform-tools"`.

### Option A: adb (USB)

1. On the phone, go to **Settings → About phone** and tap **Build number** 7 times. Then go to **Settings → System → Developer options** and turn on **USB debugging**.
2. Plug the phone in and accept the "Allow USB debugging?" prompt.
3. Install:

```bash
~/Library/Android/sdk/platform-tools/adb install -r app/build/outputs/apk/debug/app-debug.apk
```

Wireless works too: Developer options → Wireless debugging → Pair device with pairing code, then `adb pair <ip>:<port>` and `adb connect <ip>:<port>`.

### Option B: sideload

Copy `app-debug.apk` to the phone (Google Drive, USB file transfer, Quick Share…) and open it. Allow your file manager or browser to **Install unknown apps** when Android asks.

## Permissions to grant (in this order)

Open Focus Guard. The **Set up** card has a button for each.

1. **Accessibility** → *Downloaded apps* (or *Installed apps*) → **Focus Guard** → On. This lets it read the browser's address bar and notice the X and Instagram apps.
   - Android 13+ blocks this for sideloaded apps at first ("Restricted setting"). Go to **Settings → Apps → Focus Guard → ⋮ (top right) → Allow restricted settings**, then turn Accessibility on again. With adb you can skip this: `adb shell settings put secure enabled_accessibility_services local.focusguard.app/local.focusguard.service.GuardService` followed by `adb shell settings put secure accessibility_enabled 1`.
2. **Display over other apps** → Focus Guard → Allow. This lets the block screen open on top of the browser.
3. **Battery optimization exemption** → Allow, so Android doesn't kill the guard in the background.
4. Optional: **DNS blocker**. Turn it on under Smart blocking and accept the VPN prompt. Private DNS must be **Off** or **Automatic** (Settings → Network → Private DNS), because a Private DNS hostname bypasses it.

## On-device model (Gemini Nano)

The app uses the ML Kit GenAI Prompt API (`com.google.mlkit:genai-prompt`), backed by AICore. Gemini Nano is supported on the Pixel 9 and 10 series and recent flagship Galaxy phones.

- **Smart blocking** shows the model status. If it says "can be downloaded", tap **Download Gemini Nano**. Use **Try the model** to classify any URL and title and check that it works.
- Prompt and decision table are the Mac app's (`core/Prompt.kt`). Apple's API forces enum output with a schema. On Android the model answers in three fixed lines (`reason:`, `kind:`, `relevance:`), and a tolerant parser snaps each line to the same enums.
- If the model is unavailable, or AICore refuses background calls on your build, pages the rules don't cover show "Not judged" and are allowed. Everything else (hard blocks, lists, rules, link passes) works without the model.

## Emotion log

Every block screen asks "What are you feeling right now?" with the choices bored, anxious, tired, avoiding, curious, lonely, stressed and other. Each pick appends a line to `emotions.jsonl`. Unlocks log too, with the emotion and intention. Use **Logs → Export emotion log** to share the file.

```json
{"ts":"2026-12-01T18:02:11Z","event":"block","emotion":"bored","site":"x.com","host":"x.com","url":"https://x.com/home","source":"strict","platform":"android"}
```

Fields: `ts` (ISO-8601 UTC), `event` (`block`/`unlock`), `emotion`, `site`, `host`, `url` (`app:<package>` for native apps), `source` (the Mac `DecisionSource` raw value), `platform`, and an optional `note`. The shape is defined in `EmotionRecord` (`core/Model.kt`). If the Mac app settles on a different shape, change that one class to match.

Corrections are also appended to `corrections.jsonl` (`{"url","title","label"}`), the same format as `../eval/*.jsonl`.

## How it works on Android

| Mac | Android |
|---|---|
| AppleScript reads the active tab | `GuardService` (AccessibilityService) reads the address bar of Chrome (and Beta/Dev), Brave, Edge, Samsung Internet and Firefox |
| — | The **X** (`com.twitter.android`) and **Instagram** (`com.instagram.android`) apps count as x.com and instagram.com |
| Redirects the tab to blocked.html | Opens the full-screen `BlockActivity`. "Back to what I was doing" goes Home. If the screen can't open, it sends you Home. |
| Unlock window | Unlock flow inside the block screen. The wait pauses whenever the screen isn't in front. |
| /etc/hosts network block | Optional `DnsVpnService`, a local VPN that only carries DNS |
| Apple Foundation Models | Gemini Nano through ML Kit GenAI |

Code layout: `core/` is pure Kotlin (Engine, Rules, Prompt, Domain, Model) and is what the unit tests cover. `service/` holds the accessibility service and the DNS VPN. `ui/` holds the Compose screens. `Guard.kt` handles app state and storage.

## Limits

- **Native-app link passes.** The X and Instagram apps don't expose the URL, so a post opened in the app is always hard-blocked. To get link passes for posts shared in Slack, turn off **Settings → Apps → X (or Instagram) → Open by default → Open supported links**. Links then open in the browser, where the content-link rule applies.
- **"Opened from another app"** uses the Mac heuristic: a browser comes to the front straight from a non-launcher app and lands on a new site within 10 s.
- **Address bar.** If a browser shows only the domain (no path), path-based rules and link passes can't apply. The page then goes to the model, and hard blocks still hold. Page titles aren't readable from the address bar, so the model sees the URL only.
- **DNS blocker** works on whole domains, so it ignores link passes and page-level decisions. Android also caches DNS answers for a short time after an unlock.
- Unlike the Mac app, the browser-reading service can be turned off in Accessibility settings. Android has no stronger lock without device-owner mode.
