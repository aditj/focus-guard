import SwiftUI

/// SwiftUI's `@State` is a compiler macro in this SDK, and its plugin only ships with full Xcode.
/// Using the underlying property-wrapper type via an alias lets the app build with Command Line Tools alone.
typealias ViewState = SwiftUI.State

enum MenuTab: String, CaseIterable { case today = "Today", sites = "Sites", settings = "Settings" }
typealias Tab = MenuTab

struct MenuView: View {
    @EnvironmentObject var state: AppState
    static var initialTab: MenuTab = .today   // lets --snapshot render other tabs
    @ViewState private var tab: MenuTab = MenuView.initialTab

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Header()
            ForEach(state.activeUnlocks, id: \.site) { u in UnlockBanner(site: u.site, until: u.until) }
            if let b = state.permissionNeeded { PermissionBanner(browser: b) }
            Picker("", selection: $tab) {
                ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Group {
                switch tab {
                case .today: TodayTab()
                case .sites: SitesTab()
                case .settings: SettingsTab()
                }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)

            Divider()
            HStack {
                Text("On-device · nothing leaves your Mac")
                    .font(.caption2).foregroundStyle(.tertiary)
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
                    .buttonStyle(.borderless).font(.caption).keyboardShortcut("q")
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
        }
        .frame(width: 370)
    }
}

// MARK: - Header & banners

private struct Header: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle().fill(tint.opacity(0.15)).frame(width: 38, height: 38)
                Image(systemName: state.menuIcon).font(.system(size: 17, weight: .semibold)).foregroundStyle(tint)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.headline)
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer()
            if state.isPaused {
                Button("Resume") { state.resume() }.controlSize(.small)
            }
            Toggle("", isOn: $state.settings.focusOn)
                .toggleStyle(.switch).labelsHidden().controlSize(.small)
                .help("Smart blocking and your block list. Hard-blocked sites stay blocked either way.")
        }
        .padding(.horizontal, 14).padding(.top, 14)
    }

    private var tint: Color {
        !state.settings.focusOn ? .secondary : state.isPaused ? .orange : .indigo
    }

    private var title: String {
        !state.settings.focusOn ? "Focus is off" : state.isPaused ? "On a break" : "Focusing"
    }

    private var subtitle: String {
        let n = state.settings.strict.count
        let hard = n == 0 ? "" : "\(n) site\(n == 1 ? "" : "s") hard-blocked"
        if !state.settings.focusOn { return hard.isEmpty ? "Nothing is being blocked" : hard + " · everything else allowed" }
        if state.isPaused { return "Back in \(state.pauseRemaining)" + (hard.isEmpty ? "" : " · " + hard + " still") }
        return [hard, state.settings.aiEnabled ? "smart blocking on" : ""].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

private struct UnlockBanner: View {
    @EnvironmentObject var state: AppState
    let site: String
    let until: Date

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "lock.open.fill").foregroundStyle(.orange)
            Text("\(site) unlocked").font(.callout.weight(.medium))
            Text(AppState.remaining(until: until)).font(.callout).monospacedDigit().foregroundStyle(.secondary)
            Spacer()
            Button("Lock now") { state.lockNow(site) }.controlSize(.small)
        }
        .padding(10)
        .background(.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
        .padding(.horizontal, 14).padding(.top, 10)
    }
}

private struct PermissionBanner: View {
    @EnvironmentObject var state: AppState
    let browser: Browser

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 6) {
                Text("Focus Guard can't see \(browser.name) tabs").font(.callout.weight(.semibold))
                Text("Allow it under Privacy & Security → Automation → Focus Guard → \(browser.name).")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Open Settings") { state.openAutomationSettings() }.controlSize(.small)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
        .padding(.horizontal, 14).padding(.top, 10)
    }
}

// MARK: - Today

private struct TodayTab: View {
    @EnvironmentObject var state: AppState
    @ViewState private var workDraft = ""
    @ViewState private var editingWork = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            workField
            NowCard()

            HStack(spacing: 8) {
                StatTile(value: "\(state.settings.blockedToday)", label: "blocked")
                StatTile(value: "\(state.settings.attempts.values.reduce(0, +))", label: "hard-block urges")
                StatTile(value: "\(state.settings.aiCallsToday)", label: "AI checks")
            }

            FeelingCard()

            if state.settings.focusOn && !state.isPaused {
                VStack(alignment: .leading, spacing: 6) {
                    SectionLabel("Take a break")
                    HStack(spacing: 6) {
                        ForEach([5, 15, 30, 60], id: \.self) { m in
                            Button(m < 60 ? "\(m) min" : "1 hour") { state.pause(minutes: m) }
                                .controlSize(.small).frame(maxWidth: .infinity)
                        }
                    }
                    if !state.settings.strict.isEmpty {
                        Text("Breaks don't lift hard blocks.").font(.caption2).foregroundStyle(.tertiary)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                SectionLabel("Recent · click a row to see why")
                if state.activity.isEmpty {
                    Text("Browse in Safari, Chrome, Arc, Brave or Edge and pages show up here.")
                        .font(.caption).foregroundStyle(.secondary).padding(.vertical, 6)
                } else {
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(state.activity.prefix(30)) { ActivityRow(entry: $0) }
                        }
                    }
                    // A ScrollView in a menu-bar window collapses to zero unless it has a concrete height.
                    .frame(height: min(CGFloat(state.activity.prefix(30).count) * 38 + 4, 230))
                }
            }
        }
        .padding(.horizontal, 14).padding(.bottom, 12)
        .onAppear { workDraft = state.settings.work }
    }

    private var workField: some View {
        HStack(spacing: 6) {
            Image(systemName: "target").foregroundStyle(.indigo)
            TextField("What are you working on today?", text: $workDraft, onEditingChanged: { editingWork = $0 })
                .textFieldStyle(.plain)
                .onSubmit(saveWork)
            if workDraft != state.settings.work {
                Button("Save", action: saveWork).controlSize(.small)
            }
        }
        .padding(8)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
        .help("The AI uses this to decide whether a thread, article or video is relevant to you.")
    }

    private func saveWork() {
        state.settings.work = workDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        state.contextChanged()
    }
}

private struct NowCard: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                if let c = state.current {
                    SiteBadge(host: c.host)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(c.host).font(.callout.weight(.semibold)).lineLimit(1)
                        Text(c.title.isEmpty ? c.browser : c.title)
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    VerdictPill(verdict: c.decision.verdict, label: c.decision.label)
                } else {
                    Image(systemName: "safari").font(.title3).foregroundStyle(.secondary).frame(width: 28)
                    Text("Watching your browser…").font(.callout).foregroundStyle(.secondary)
                    Spacer()
                }
            }
            if let c = state.current, !c.decision.reason.isEmpty {
                Explanation(source: c.decision.source, kind: c.decision.detail, reason: c.decision.reason)
                if [.ai, .rule, .correction].contains(c.decision.source), c.decision.verdict != .checking {
                    FeedbackButtons(url: c.url, title: c.title, host: c.host,
                                    isDistracting: c.decision.verdict == .distracting)
                }
            }
        }
        .padding(10)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
    }
}

private struct ActivityRow: View {
    @EnvironmentObject var state: AppState
    let entry: ActivityEntry
    @ViewState private var hover = false
    @ViewState private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                SiteBadge(host: entry.host, size: 20)
                VStack(alignment: .leading, spacing: 0) {
                    Text(entry.title.isEmpty ? entry.host : entry.title).font(.callout).lineLimit(1)
                    Text("\(entry.host) · \(entry.blocked ? "blocked" : entry.decision.verdict == .distracting ? "distracting" : "allowed") by \(entry.decision.source.label.replacingOccurrences(of: "On-device", with: "on-device").replacingOccurrences(of: "Built-in", with: "built-in").replacingOccurrences(of: "Your", with: "your").replacingOccurrences(of: "Hard", with: "hard").replacingOccurrences(of: "Link", with: "link"))\(entry.corrected ? " · corrected" : "")")
                        .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                Text(entry.date, style: .time).font(.caption2).foregroundStyle(.tertiary)
                Circle().fill(color).frame(width: 7, height: 7)
            }
            if expanded {
                Explanation(source: entry.decision.source, kind: entry.decision.detail, reason: entry.decision.reason)
                if [.ai, .rule, .correction].contains(entry.decision.source) && !entry.corrected {
                    FeedbackButtons(url: entry.url, title: entry.title, host: entry.host,
                                    isDistracting: entry.decision.verdict == .distracting)
                }
            }
        }
        .padding(.vertical, 5).padding(.horizontal, 6)
        .background(hover || expanded ? Color.primary.opacity(0.05) : .clear, in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture { withAnimation(.easeOut(duration: 0.15)) { expanded.toggle() } }
    }

    private var color: Color {
        switch entry.decision.verdict {
        case .distracting: return .red
        case .focus: return .green
        default: return .gray
        }
    }
}

/// "Why was this decided?" — source, page kind and the model's own reason.
private struct Explanation: View {
    let source: DecisionSource
    let kind: String
    let reason: String

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
                Image(systemName: icon).font(.caption2)
                Text(source.label).font(.caption2.weight(.semibold))
                if !kind.isEmpty && source == .ai { Text("· \(kind)").font(.caption2) }
            }
            .foregroundStyle(.secondary)
            Text(reason).font(.caption).foregroundStyle(.primary.opacity(0.85))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.leading, 2)
    }

    private var icon: String {
        switch source {
        case .ai: return "sparkles"
        case .strict: return "lock.fill"
        case .rule: return "list.bullet.rectangle"
        case .correction: return "person.fill.checkmark"
        case .linkPass: return "link"
        case .unlocked: return "lock.open"
        default: return "info.circle"
        }
    }
}

/// Teaching the model: corrections become examples in its prompt and rows in an eval file.
private struct FeedbackButtons: View {
    @EnvironmentObject var state: AppState
    let url: String
    let title: String
    let host: String
    let isDistracting: Bool
    @ViewState private var done = false

    var body: some View {
        HStack(spacing: 6) {
            if done {
                Label("Thanks — the model will learn from this", systemImage: "checkmark").font(.caption).foregroundStyle(.green)
            } else {
                Button(isDistracting ? "Wrong — it's fine" : "Wrong — it's distracting") {
                    state.markWrong(url: url, title: title, shouldBlock: !isDistracting)
                    done = true
                }
                Button(isDistracting ? "Always allow \(host)" : "Always block \(host)") {
                    if isDistracting { state.addAllowed(host) } else { state.addBlocked(host) }
                    done = true
                }
            }
        }
        .controlSize(.mini)
    }
}

// MARK: - Sites

private struct SitesTab: View {
    @EnvironmentObject var state: AppState
    @ViewState private var showAllowed = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        SectionLabel("Hard block")
                        Image(systemName: "lock.fill").font(.caption2).foregroundStyle(.secondary)
                    }
                    Text("Always on, even on breaks. Unlocking takes a reason, a wait and is limited to 3× a day. Removing takes 24 h.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    AddField(placeholder: "Add a site to hard-block") { state.addStrict($0) }
                    ForEach(state.settings.strict, id: \.self) { d in StrictRow(domain: d) }
                }

                VStack(alignment: .leading, spacing: 6) {
                    SectionLabel("Block while focusing")
                    AddField(placeholder: "Add a site, e.g. reddit.com") { state.addBlocked($0) }
                    if state.settings.blocked.isEmpty {
                        Text("Empty — smart blocking decides everything else page by page.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(state.settings.blocked, id: \.self) { d in
                        DomainRow(domain: d) { state.removeBlocked(d) }
                    }
                }

                if state.networkOutOfDate {
                    Button { state.setNetworkBlock(true) } label: {
                        Label("Update network block with these sites", systemImage: "arrow.triangle.2.circlepath")
                    }
                    .controlSize(.small)
                }

                DisclosureGroup(isExpanded: $showAllowed) {
                    VStack(alignment: .leading, spacing: 6) {
                        AddField(placeholder: "A site that's never blocked") { state.addAllowed($0) }
                        ForEach(state.settings.allowed, id: \.self) { d in
                            DomainRow(domain: d) { state.removeAllowed(d) }
                        }
                    }
                    .padding(.top, 6)
                } label: {
                    SectionLabel("Never block (\(state.settings.allowed.count))")
                }
            }
        }
        .frame(height: 400)
        .padding(.horizontal, 14).padding(.bottom, 12)
    }
}

private struct StrictRow: View {
    @EnvironmentObject var state: AppState
    let domain: String

    var body: some View {
        HStack(spacing: 8) {
            SiteBadge(host: domain, size: 20)
            VStack(alignment: .leading, spacing: 0) {
                Text(domain).font(.callout)
                if let when = state.settings.pendingRemoval[domain] {
                    Text("Unblocks in \(AppState.remaining(until: when))").font(.caption2).foregroundStyle(.orange)
                } else {
                    Text("\(state.settings.attempts[domain] ?? 0) urges today · \(state.unlocksToday(domain))/\(AppState.maxUnlocksPerDay) unlocks")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if state.settings.pendingRemoval[domain] != nil {
                Button("Keep blocking") { state.cancelStrictRemoval(domain) }.controlSize(.small)
            } else {
                Menu {
                    Button("Unlock for a few minutes…") { UnlockWindow.show(site: domain) }
                        .disabled(state.unlocksToday(domain) >= AppState.maxUnlocksPerDay)
                    Divider()
                    Button("Remove (takes effect in 24 h)") { state.requestStrictRemoval(domain) }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            }
        }
        .padding(.vertical, 4).padding(.horizontal, 6)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 6))
    }
}

private struct AddField: View {
    let placeholder: String
    let onAdd: (String) -> Bool
    @ViewState private var text = ""
    @ViewState private var shake = false

    var body: some View {
        HStack(spacing: 6) {
            TextField(placeholder, text: $text)
                .textFieldStyle(.roundedBorder)
                .onSubmit(submit)
                .offset(x: shake ? 4 : 0)
            Button(action: submit) { Image(systemName: "plus") }
                .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
        }
    }

    private func submit() {
        if onAdd(text) {
            text = ""
        } else {
            withAnimation(.default.repeatCount(3, autoreverses: true).speed(4)) { shake = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { shake = false }
        }
    }
}

private struct DomainRow: View {
    let domain: String
    let onRemove: () -> Void
    @ViewState private var hover = false

    var body: some View {
        HStack(spacing: 8) {
            SiteBadge(host: domain, size: 20)
            Text(domain).font(.callout)
            Text("+ subdomains").font(.caption2).foregroundStyle(.tertiary)
            Spacer()
            Button(action: onRemove) {
                Image(systemName: "xmark.circle.fill").foregroundStyle(hover ? .secondary : .tertiary)
            }
            .buttonStyle(.borderless)
            .help("Remove \(domain)")
        }
        .padding(.vertical, 4).padding(.horizontal, 6)
        .background(hover ? Color.primary.opacity(0.05) : .clear, in: RoundedRectangle(cornerRadius: 6))
        .onHover { hover = $0 }
    }
}

// MARK: - Settings

private struct SettingsTab: View {
    @EnvironmentObject var state: AppState
    @ViewState private var goalDraft = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    Toggle(isOn: $state.settings.aiEnabled) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Smart blocking").font(.callout.weight(.semibold))
                            Text("The on-device AI judges each page that isn't on a list — a Reddit thread about your work is fine, the front page isn't.")
                                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .toggleStyle(.switch).controlSize(.small)

                    HStack(spacing: 5) {
                        Circle().fill(state.ai.isAvailable ? Color.green : .orange).frame(width: 6, height: 6)
                        Text(state.ai.statusText).font(.caption2).foregroundStyle(.secondary)
                    }

                    if state.settings.aiEnabled {
                        Text("What distracts you?").font(.caption.weight(.medium)).padding(.top, 4)
                        TextEditor(text: $goalDraft)
                            .font(.callout)
                            .frame(height: 60)
                            .scrollContentBackground(.hidden)
                            .padding(4)
                            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
                        if goalDraft != state.settings.goal {
                            HStack {
                                Spacer()
                                Button("Revert") { goalDraft = state.settings.goal }.controlSize(.small)
                                Button("Save") {
                                    state.settings.goal = goalDraft
                                    state.contextChanged()
                                }
                                .controlSize(.small).keyboardShortcut(.defaultAction)
                            }
                        }
                        HStack {
                            Text("\(state.settings.corrections.count) correction\(state.settings.corrections.count == 1 ? "" : "s") teaching the model")
                                .font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            if !state.settings.corrections.isEmpty {
                                Button("Clear") { state.settings.corrections.removeAll(); state.contextChanged() }
                                    .controlSize(.mini)
                            }
                        }
                        PersonalModelCard()
                    }
                }

                Divider()

                Toggle(isOn: $state.settings.linkPasses) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Let shared links through").font(.callout.weight(.semibold))
                        Text("Open an x.com post from Slack and you see that post — nothing else. Feeds stay blocked.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .toggleStyle(.switch).controlSize(.small)

                Divider()

                VStack(alignment: .leading, spacing: 4) {
                    Toggle(isOn: Binding(
                        get: { !state.networkApplied.isEmpty },
                        set: { state.setNetworkBlock($0) })
                    ) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Block at network level").font(.callout.weight(.semibold))
                            Text("Blocked sites stop working in every app and browser, including Firefox. Asks for your password. Ignores unlocks and link passes.")
                                .font(.caption).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .toggleStyle(.switch).controlSize(.small)
                    if let e = state.networkError {
                        Text(e).font(.caption2).foregroundStyle(.red)
                    }
                }

                Divider()

                HStack {
                    Text("Open at login").font(.callout.weight(.semibold))
                    Spacer()
                    Toggle("", isOn: Binding(get: { state.launchAtLogin }, set: { state.launchAtLogin = $0 }))
                        .toggleStyle(.switch).controlSize(.small).labelsHidden()
                }
            }
        }
        .frame(height: 440)
        .padding(.horizontal, 14).padding(.bottom, 12)
        .onAppear { goalDraft = state.settings.goal }
    }
}

// MARK: - Small pieces

private struct SectionLabel: View {
    let text: String
    init(_ t: String) { text = t }
    var body: some View {
        Text(text.uppercased()).font(.caption2.weight(.semibold)).foregroundStyle(.secondary).tracking(0.5)
    }
}

private struct StatTile: View {
    let value: String
    let label: String
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(value).font(.title3.weight(.semibold)).monospacedDigit()
            Text(label).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
    }
}

private struct VerdictPill: View {
    let verdict: Verdict
    let label: String
    var body: some View {
        HStack(spacing: 4) {
            if verdict == .checking { ProgressView().controlSize(.mini) }
            Text(label)
        }
        .font(.caption.weight(.medium))
        .padding(.horizontal, 8).padding(.vertical, 3)
        .background(color.opacity(0.15), in: Capsule())
        .foregroundStyle(color)
    }
    private var color: Color {
        switch verdict {
        case .focus: return .green
        case .distracting: return .red
        default: return .secondary
        }
    }
}

/// Letter avatar with a stable colour per domain (no network fetch for favicons).
struct SiteBadge: View {
    let host: String
    var size: CGFloat = 28
    var body: some View {
        let letter = host.first.map { String($0).uppercased() } ?? "?"
        let hue = Double(host.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) % 360 }) / 360
        RoundedRectangle(cornerRadius: size * 0.28)
            .fill(Color(hue: hue, saturation: 0.45, brightness: 0.85))
            .frame(width: size, height: size)
            .overlay(Text(letter).font(.system(size: size * 0.5, weight: .bold)).foregroundStyle(.white))
    }
}

// MARK: - Feelings

/// Quick check-in plus the week's pattern. Block pages and the unlock window log feelings too.
private struct FeelingCard: View {
    @EnvironmentObject var state: AppState
    @ViewState private var picked: Emotion?
    @ViewState private var thought = ""
    @ViewState private var open = false

    var body: some View {
        let urges = state.urges.filter { $0.kind != "check-in" && $0.ts > Date().addingTimeInterval(-7 * 86_400) }
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                SectionLabel("Feelings · last 7 days")
                Spacer()
                Button(open ? "Cancel" : "Check in") { open.toggle(); picked = nil; thought = "" }
                    .buttonStyle(.borderless).font(.caption)
            }
            if open {
                FeelingChips(selected: $picked)
                TextField("What's in your head right now?", text: $thought, axis: .vertical)
                    .textFieldStyle(.roundedBorder).font(.caption).lineLimit(1...3)
                HStack {
                    Spacer()
                    Button("Save") {
                        if let e = picked { state.logFeeling(e, context: "check-in", outcome: "check-in") }
                        state.checkIn(picked, thought: thought.trimmingCharacters(in: .whitespacesAndNewlines))
                        open = false; picked = nil; thought = ""
                    }
                    .controlSize(.small).keyboardShortcut(.defaultAction)
                    .disabled(picked == nil && thought.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            if let s = FeelingLog.summary(state.recentFeelings) {
                Text(s).font(.caption).foregroundStyle(.primary).lineLimit(2)
            } else {
                Text("Pick a feeling when you hit a block page. Patterns show up here.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let top = Dictionary(grouping: urges, by: \.situation).max(by: { $0.value.count < $1.value.count }), top.key != .unknown {
                Text("\(urges.count) urge\(urges.count == 1 ? "" : "s") · most often: \(top.key.label.lowercased()) (\(top.value.count))")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack(spacing: 12) {
                Button("Weekly review…") { UrgeReview.show() }
                    .buttonStyle(.borderless).font(.caption)
                if !state.recentFeelings.isEmpty {
                    Button("Raw feelings log") { NSWorkspace.shared.activateFileViewerSelecting([FeelingLog.file]) }
                        .buttonStyle(.borderless).font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
    }
}

// MARK: - Personal model

private struct PersonalModelCard: View {
    @EnvironmentObject var state: AppState
    @ViewState private var confirmReset = false

    var body: some View {
        let s = state.personalStatus
        VStack(alignment: .leading, spacing: 4) {
            Toggle(isOn: $state.settings.personalModel) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Personal model").font(.callout.weight(.semibold))
                    Text("Retrained on every correction, with what you're working on as input. Decides on its own when it's ≥90% sure; otherwise Apple's model decides.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            .toggleStyle(.switch).controlSize(.small)
            .padding(.top, 6)

            Text(line(s)).font(.caption2).foregroundStyle(.secondary)
            if s.cvTotal > 0 {
                Text("Held-out check: predicts \(s.cvCorrect) of your \(s.cvTotal) corrections right when it hasn't seen them")
                    .font(.caption2).foregroundStyle(s.cvCorrect * 10 >= s.cvTotal * 8 ? .green : .orange)
            }
            if s.corrections + s.weak > 0 {
                Button(confirmReset ? "Really forget everything it learned?" : "Reset personal model") {
                    if confirmReset { state.personal.reset(); confirmReset = false } else { confirmReset = true }
                }
                .buttonStyle(.borderless).font(.caption2).foregroundStyle(confirmReset ? .red : .secondary)
            }
        }
    }

    private func line(_ s: PersonalModel.Status) -> String {
        var parts = ["\(s.corrections) correction\(s.corrections == 1 ? "" : "s")", "\(s.weak) other pages"]
        if !state.personal.isReady {
            parts.append("needs 3+ corrections and both kinds of page before it decides")
        } else if let t = s.lastTrained {
            parts.append("retrained \(t.formatted(.relative(presentation: .named)))")
        }
        return parts.joined(separator: " · ")
    }
}
