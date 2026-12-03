import AppKit
import SwiftUI

/// Window host for the mindful-unlock flow of a hard-blocked site.
@MainActor
enum UnlockWindow {
    private static var window: NSWindow?

    static func show(site: String) {
        let w = window ?? NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 600),
                                   styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.title = "Unlock \(site)"
        w.contentView = NSHostingView(rootView: UnlockView(site: site, close: { close() })
            .environmentObject(AppState.shared))
        w.center()
        window = w
        AppState.shared.beginUnlockUrge(site)
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }

    static func close() { window?.close() }
}

/// Friction by design:
///  1. Name your intention (vague or "just bored" is called out).
///  2. Wait 30s, doubling with each unlock today. The timer pauses if you look away.
///  3. Short, fixed window (5 or 10 min), max 3 unlocks per day.
struct UnlockView: View {
    @EnvironmentObject var state: AppState
    let site: String
    let close: () -> Void

    private enum Step { case intention, habit, wait, duration, exhausted }
    private enum Reason: String, CaseIterable { case specific = "Look up something specific", post = "Post or reply to someone", bored = "Just checking / bored" }

    @ViewState private var step: Step = .intention
    @ViewState private var reason: Reason?
    @ViewState private var intention = ""
    @ViewState private var remaining = 30
    @ViewState private var total = 30
    @ViewState private var paused = false
    @ViewState private var breatheIn = false
    @ViewState private var feeling: Emotion?
    @ViewState private var thought = ""

    var body: some View {
        VStack(spacing: 16) {
            switch step {
            case .intention: intentionStep
            case .habit: habitStep
            case .wait: waitStep
            case .duration: durationStep
            case .exhausted: exhaustedStep
            }
        }
        .padding(28)
        .frame(width: 440, height: 600)
        .onAppear {
            if state.unlocksToday(site) >= AppState.maxUnlocksPerDay { step = .exhausted }
            total = state.unlockWait(site); remaining = total
        }
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
            guard step == .wait else { return }
            paused = !NSApp.isActive
            if !paused && remaining > 0 { remaining -= 1 }
            if remaining == 0 { step = .duration }
        }
    }

    // MARK: Steps

    private var intentionStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            header("lock.fill", "Why do you want \(site)?",
                   "Attempts today: \(state.settings.attempts[site] ?? 0) · Unlocks used: \(state.unlocksToday(site))/\(AppState.maxUnlocksPerDay)")
            ForEach(Reason.allCases, id: \.self) { r in
                Button { reason = r } label: {
                    HStack {
                        Image(systemName: reason == r ? "largecircle.fill.circle" : "circle")
                        Text(r.rawValue)
                        Spacer()
                    }
                    .padding(10)
                    .background(Color.primary.opacity(reason == r ? 0.08 : 0.03), in: RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("What are you feeling right now?").font(.caption).foregroundStyle(.secondary)
                FeelingChips(selected: $feeling)
                TextField("What's in your head? What are you putting off?", text: $thought, axis: .vertical)
                    .textFieldStyle(.roundedBorder).lineLimit(1...2).padding(.top, 2)
            }
            if let u = state.urges.last(where: { Domain.matches(site, $0.site) || Domain.matches($0.site, site) }),
               Date().timeIntervalSince(u.ts) < 900, u.situation != .unknown {
                let plan = state.settings.plans[u.situation.rawValue] ?? ""
                Text(plan.isEmpty ? "Looks like: \(u.situation.label.lowercased())." : "Looks like: \(u.situation.label.lowercased()). Your plan: \(plan).")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if reason != nil && reason != .bored {
                TextField("Exactly what will you do? e.g. “reply to Sam’s thread about the launch”", text: $intention, axis: .vertical)
                    .textFieldStyle(.roundedBorder).lineLimit(2...3)
            }
            Spacer()
            HStack {
                Button("Never mind") { finish("gave up") }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Continue") {
                    if reason == .bored { step = .habit } else { startWait() }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(reason == nil || (reason != .bored && intention.trimmingCharacters(in: .whitespaces).count < 12))
            }
        }
    }

    private var habitStep: some View {
        VStack(spacing: 14) {
            header("leaf.fill", "That's the habit talking",
                   "Urges rise, peak and fade within a minute or two when you don't act on them. Every time you ride one out, the loop gets weaker.")
            Spacer()
            Button { finish("rode it out") } label: { Text("Ride it out — close").frame(maxWidth: .infinity) }
                .controlSize(.large).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            Button("Unlock anyway (wait doubles)") { total *= 2; startWait() }
                .buttonStyle(.borderless).foregroundStyle(.secondary)
        }
    }

    private var waitStep: some View {
        VStack(spacing: 14) {
            header("wind", "Breathe while you wait", paused ? "Paused — the timer only runs while this window is in front." : "Stay with it. If you still need \(site) after this, it's yours.")
            ZStack {
                Circle().stroke(Color.primary.opacity(0.08), lineWidth: 6)
                Circle().trim(from: 0, to: CGFloat(total - remaining) / CGFloat(max(total, 1)))
                    .stroke(Color.indigo, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.linear(duration: 1), value: remaining)
                Circle().fill(Color.indigo.opacity(0.18))
                    .scaleEffect(breatheIn ? 0.85 : 0.45)
                    .animation(.easeInOut(duration: 4).repeatForever(autoreverses: true), value: breatheIn)
                VStack(spacing: 2) {
                    Text("\(remaining)").font(.system(size: 34, weight: .semibold, design: .rounded)).monospacedDigit()
                    Text(breatheIn ? "breathe in… out…" : "").font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(width: 170, height: 170)
            .onAppear { breatheIn = true }
            if !intention.isEmpty {
                Text("Your intention: “\(intention)”").font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            Spacer()
            Button("I don't need it anymore") { finish("let it pass while waiting") }.keyboardShortcut(.cancelAction)
        }
    }

    private var durationStep: some View {
        VStack(spacing: 14) {
            header("lock.open.fill", "Still want in?", "Pick a short window. \(site) locks itself again automatically.")
            Spacer()
            HStack(spacing: 10) {
                ForEach([5, 10], id: \.self) { m in
                    Button { state.grantUnlock(site, minutes: m); finish("unlocked \(m) min") } label: {
                        Text("\(m) minutes").frame(maxWidth: .infinity)
                    }
                    .controlSize(.large)
                }
            }
            Button { finish("kept locked") } label: { Text("Actually, no — keep it locked").frame(maxWidth: .infinity) }
                .controlSize(.large).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
        }
    }

    private var exhaustedStep: some View {
        VStack(spacing: 14) {
            header("moon.zzz.fill", "No unlocks left today",
                   "You've used all \(AppState.maxUnlocksPerDay) unlocks for \(site). It opens up again tomorrow.")
            Spacer()
            Button("OK") { close() }.keyboardShortcut(.defaultAction).controlSize(.large)
        }
    }

    private func startWait() { remaining = total; step = .wait }

    /// Logs how the urge ended, with the feeling picked at the start, then closes.
    private func finish(_ outcome: String) {
        state.finishUrge(site: site, outcome: outcome, feeling: feeling, thought: thought)
        if let feeling {
            state.logFeeling(feeling, site: site, context: "unlock", outcome: outcome,
                             note: [reason?.rawValue, intention].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ": "))
        }
        close()
    }

    private func header(_ icon: String, _ title: String, _ sub: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: icon).font(.system(size: 26)).foregroundStyle(.indigo)
            Text(title).font(.title3.weight(.semibold)).multilineTextAlignment(.center)
            Text(sub).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
    }
}

/// A wrap of emotion chips; shared by the unlock window and the menu.
struct FeelingChips: View {
    @Binding var selected: Emotion?
    var onPick: ((Emotion) -> Void)? = nil

    var body: some View {
        let rows = [Array(Emotion.allCases.prefix(4)), Array(Emotion.allCases.dropFirst(4))]
        VStack(alignment: .leading, spacing: 5) {
            ForEach(rows.indices, id: \.self) { r in
                HStack(spacing: 5) {
                    ForEach(rows[r]) { e in
                        Button { selected = e; onPick?(e) } label: {
                            Text("\(e.emoji) \(e == .avoiding ? "avoiding" : e.label)")
                                .font(.caption).lineLimit(1)
                                .padding(.horizontal, 8).padding(.vertical, 4)
                                .frame(maxWidth: .infinity)
                                .background(Color.indigo.opacity(selected == e ? 0.22 : 0.06), in: Capsule())
                                .overlay(Capsule().stroke(Color.indigo.opacity(selected == e ? 0.6 : 0), lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }
}
