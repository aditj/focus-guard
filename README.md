# Focus Guard

A macOS menu bar app that watches your browser and blocks distractions. It works in three tiers.

| Tier | What it does | How hard it is to get around |
|---|---|---|
| **Hard block** (x.com, instagram.com) | Always on, even when Focus is off or you're on a break | Unlocking means naming a reason, then waiting 30s (60s, 120s… after each unlock). The timer pauses if you look away. You get a 5 or 10 min window, at most 3 times a day. Removing a site from the list takes 24 h. |
| **Block while focusing** | Your own list | A break lifts it |
| **Smart blocking** | Apple's on-device model judges each **page**, not each domain, against what you're working on | Click "Wrong" to correct it, and it learns |

**Link passes.** When you open an x.com post or a Reddit thread from another app (Slack, Mail, Messages), you can read *that page*. Clicking through to anything else on the site, or opening a feed, is blocked again.

**Feelings.** Block pages, the unlock window, and Today → "Log a feeling" ask what you were feeling (bored, anxious, stressed, tired, avoiding something, curious, lonely, other). Each pick is one line in `~/Library/Application Support/FocusGuard/feelings.jsonl` with the time, site, URL, context and outcome (rode it out, unlocked 5 min, kept locked…). The menu shows the week's top feelings and peak hours. `FocusGuard --feelings [days]` prints a breakdown by feeling, site, outcome, time of day and weekday.

**Urge recorder.** Keeps the last 15 minutes of which app and window was in front, and whether you were typing (not what), in memory only. When a hard block, your block list or a feed blocks you, or you open the unlock window, the 10 minutes before are saved with the urge to `urges.json` (mode 0600, kept 30 days). Password managers' window titles are never recorded. Recording window titles outside the browser needs Accessibility permission. From that timeline it guesses what set you off: you'd just sat back down, a message pulled you out, you'd just finished something, you were stuck (typing stopped), you were waiting on something, you were already scattered, it was late, or nothing obvious (autopilot). The block page shows this guess, your plan for that situation, and a box for what's in your head. Apple's on-device model then reads the timeline, the feeling you picked and your words, and writes one line about what you were likely escaping. Today → "Weekly review…" lists every urge with its timeline and lets you write a "when X, I'll …" plan per situation. `FocusGuard --urges [days]` prints the same in a terminal.

## Decision order

1. Never-block list
2. Hard block (unlock or link pass, otherwise blocked)
3. Focus off / on a break → allowed
4. Block list
5. Your corrections (exact page)
6. Built-in rules: work tools are always allowed (Docs, Gmail, GitHub, Slack…), and feeds are always blocked (reddit.com/, youtube.com/, LinkedIn feed…)
7. Opened from another app → that page is allowed
8. Your personal model, when it's ≥90% sure (see below)
9. On-device AI. It writes a short reason, then labels what kind of page this is and whether it relates to your work. Code makes the final call from those labels.

Every decision shows its source and reason. Click any row under Today → Recent to see them.

## Personal model

Apple's model can't be fine-tuned on macOS 27, so Focus Guard trains a small model of its own in front of it: a weighted logistic regression over an on-device sentence embedding of the page, the embedding of what you're working on (and its interaction with the page), hashed site/section features, whether the page came from another app, and the time of day. Each correction is a strong label (weight 5); rule and Apple-model verdicts are weak labels. It retrains from scratch on every correction (well under a second) and only decides when it's ≥90% sure. Data: `~/Library/Application Support/FocusGuard/personal-model.jsonl`.

`FocusGuard --personal-eval` trains it on `eval/cases.jsonl` and tests on the 24 unseen pages in `eval/holdout.jsonl`: 23/24 correct, and the 7 it was confident about were all right. A context check confirms an unseen LinkedIn profile comes out as fine while "hiring ML engineers" (0.05) and as a distraction while "building a Swift app" (0.98).

## Accuracy

`FocusGuard --eval file.jsonl` compares prompt variants on labeled pages:

| Setup | 50 test pages (tuned on) | 24 held-out pages |
|---|---|---|
| v1: domain + title, one-shot verdict | 66% | 67% |
| v3: rules + page-level, decomposed, general model | **100%** (18 model calls) | **100%** (21 model calls) |

Every correction you make is appended to `~/Library/Application Support/FocusGuard/corrections.jsonl`, in the same format as the test files. Re-run the eval with that file after changing prompts or rules, so improvements can be measured rather than guessed.

## Requirements

**Mac app**
- macOS 26 or later (the urge recorder and personal model were built and tested on macOS 27)
- A Mac with Apple Intelligence, turned on in System Settings → Apple Intelligence & Siri. Smart blocking and the urge read use Apple's on-device model. Without it, hard blocks, your lists, built-in rules and the personal model still work, and pages the model would judge are allowed.
- Swift 6 and the Command Line Tools (`xcode-select --install`). The full Xcode app isn't needed.
- Safari, Chrome, Arc, Brave, Edge or another Chromium browser. Firefox can't report its current tab, so it's covered only by "Block at network level".

**Android app** (in [`android/`](android/README.md))
- Android 8.0 or later. Smart blocking needs Gemini Nano: Pixel 9 and 10 series, and recent flagship Galaxy phones.
- To build: JDK 17 and the Android SDK (platform 36).

## Install

```bash
git clone https://github.com/aditj/focus-guard.git
cd focus-guard
./build.sh
cp -R "dist/Focus Guard.app" /Applications/
open "/Applications/Focus Guard.app"
```

The app is signed ad hoc on your own Mac, so Gatekeeper doesn't block it. If you rebuild, macOS may ask again for the Automation and Accessibility permissions.

## Build & run

```bash
./build.sh                                   # Command Line Tools are enough; no Xcode needed
.build/release/FocusGuard --feelings 30      # what you were feeling, last 30 days
.build/release/FocusGuard --urges 7          # urges, what led to them, your plans
open "dist/Focus Guard.app"
.build/release/FocusGuard --scenarios        # end-to-end decision checks (throwaway settings)
.build/release/FocusGuard --eval eval/cases.jsonl
```

The first time a browser is in front, allow Focus Guard under System Settings → Privacy & Security → Automation.

## Limits

- Firefox can't be read over AppleScript. Turn on network-level blocking to cover it, which applies to listed sites only.
- "Opened from another app" works by spotting a browser that comes to the front from another app and lands on a new site within 10 s. It's a heuristic, not proof of where the link came from.
- Each ad hoc rebuild may make macOS ask for Automation permission again.

## License

MIT. See [LICENSE](LICENSE).
