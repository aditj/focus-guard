import AppKit
import SwiftUI

/// The weekly review: every urge, what led to it, what was in your head, and your if-then plans.
@MainActor
enum UrgeReview {
    private static var window: NSWindow?

    static func show() {
        let w = window ?? NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 720),
                                   styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.title = "Weekly review · Focus Guard"
        w.minSize = NSSize(width: 620, height: 480)
        w.contentView = NSHostingView(rootView: UrgeReviewView().environmentObject(AppState.shared))
        if window == nil { w.center() }
        window = w
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }

    /// Joins consecutive minute-slices of the same window into one row.
    nonisolated static func merged(_ tl: [Segment]) -> [Segment] {
        var out: [Segment] = []
        for s in tl {
            if var last = out.last, last.app == s.app, last.title == s.title, last.host == s.host {
                last.end = s.end; last.typingSecs += s.typingSecs; last.activeSecs += s.activeSecs
                out[out.count - 1] = last
            } else { out.append(s) }
        }
        return out
    }
}

struct UrgeReviewView: View {
    @EnvironmentObject var state: AppState
    @ViewState private var days = 7
    @ViewState private var filter: Situation?
    @ViewState private var confirmDelete = false

    private var inRange: [Urge] {
        let cutoff = Date().addingTimeInterval(-Double(days) * 86_400)
        return state.urges.filter { $0.ts >= cutoff }
    }
    private var shown: [Urge] { inRange.filter { filter == nil || $0.situation == filter }.reversed() }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                header
                if inRange.isEmpty { empty } else {
                    patterns
                    Divider()
                    list
                }
                Divider()
                footer
            }
            .padding(24)
        }
        .frame(minWidth: 620, minHeight: 480)
    }

    // MARK: Header

    private var header: some View {
        let ridden = inRange.filter { ["rode", "kept", "gave up", "let it pass"].contains(where: $0.outcome.contains) }.count
        let unlocked = inRange.filter { $0.outcome.hasPrefix("unlocked") }.count
        let urges = inRange.filter { $0.kind != "check-in" }.count
        return HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Your urges, and what led to them").font(.title2.weight(.semibold))
                Text("\(urges) urge\(urges == 1 ? "" : "s") · \(ridden) ridden out · \(unlocked) unlocked · \(inRange.count - urges) check-in\(inRange.count - urges == 1 ? "" : "s")")
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Picker("", selection: $days) {
                Text("7 days").tag(7); Text("30 days").tag(30)
            }
            .pickerStyle(.segmented).labelsHidden().frame(width: 150)
        }
    }

    private var empty: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Nothing yet.").font(.headline)
            Text("Next time a block page appears, Focus Guard saves the 10 minutes before it — which apps and windows, whether you were typing — and guesses what set it off. Add a feeling and a line about what's in your head, and it shows up here.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Patterns + plans

    private var patterns: some View {
        let groups = Dictionary(grouping: inRange.filter { $0.kind != "check-in" }, by: \.situation)
            .sorted { $0.value.count > $1.value.count }
        let maxN = groups.first?.value.count ?? 1
        return VStack(alignment: .leading, spacing: 12) {
            Text("WHAT SETS YOU OFF").font(.caption.weight(.semibold)).foregroundStyle(.secondary).tracking(0.5)
            Text("For each situation, write one small thing you'll do instead. It shows on the block page the next time that situation comes up — deciding in advance works far better than willpower in the moment.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ForEach(groups, id: \.key) { sit, list in
                PlanRow(situation: sit, urges: list, maxN: maxN, selected: filter == sit) {
                    filter = filter == sit ? nil : sit
                }
            }
            if let hours = peakHours { Text(hours).font(.callout).foregroundStyle(.secondary) }
        }
    }

    private var peakHours: String? {
        let entries = inRange.filter { $0.kind != "check-in" }
        guard entries.count >= 3 else { return nil }
        let fe = entries.map { FeelingLog.makeEntry(.other, site: "", url: "", context: "", outcome: "", focusOn: true, at: $0.ts) }
        let felt = Dictionary(grouping: entries.compactMap(\.feeling), by: { $0 }).max { $0.value.count < $1.value.count }?.key
        return "Most urges happen around \(FeelingLog.peakWindow(fe) ?? "—")\(felt.map { "; the feeling you name most is \($0.emoji) \($0.label)" } ?? "")."
    }

    // MARK: Each urge

    private var list: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(filter.map { "URGES · \($0.label.uppercased())" } ?? "EVERY URGE").font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary).tracking(0.5)
                if filter != nil { Button("Show all") { filter = nil }.buttonStyle(.borderless).font(.caption) }
            }
            ForEach(shown) { u in UrgeCard(urge: u) }
        }
    }

    // MARK: Footer

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: $state.settings.urgeRecorder) {
                Text("Record what led to each urge").font(.callout.weight(.semibold))
            }
            .toggleStyle(.switch).controlSize(.small)
            Text("Keeps the last 15 minutes of app and window names, and whether you were typing (not what), in memory only. It's saved to disk only when a block page or unlock happens: \(UrgeLog.file.path), readable only by you, deleted after \(UrgeLog.retentionDays) days. Password managers' window titles are never recorded. No screenshots, nothing leaves this Mac.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 12) {
                if state.recorder.accessibilityGranted {
                    Label("Window titles on", systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(.green)
                } else {
                    Button("Record window titles too (needs Accessibility)…") { state.recorder.requestAccessibility() }
                        .font(.caption)
                }
                Spacer()
                Button(confirmDelete ? "Really delete every recorded urge?" : "Delete all") {
                    if confirmDelete { state.deleteAllUrges(); confirmDelete = false } else { confirmDelete = true }
                }
                .buttonStyle(.borderless).font(.caption).foregroundStyle(confirmDelete ? .red : .secondary)
            }
        }
    }
}

private struct PlanRow: View {
    @EnvironmentObject var state: AppState
    let situation: Situation
    let urges: [Urge]
    let maxN: Int
    let selected: Bool
    let tap: () -> Void

    var body: some View {
        let feelings = Dictionary(grouping: urges.compactMap(\.feeling), by: { $0 }).sorted { $0.value.count > $1.value.count }
            .prefix(3).map { "\($0.key.emoji) \($0.value.count)" }.joined(separator: "  ")
        VStack(alignment: .leading, spacing: 6) {
            Button(action: tap) {
                HStack(spacing: 10) {
                    Image(systemName: situation.icon).frame(width: 20).foregroundStyle(.indigo)
                    Text(situation.label).font(.callout.weight(.medium)).frame(width: 210, alignment: .leading)
                    GeometryReader { g in
                        Capsule().fill(Color.indigo.opacity(selected ? 0.7 : 0.35))
                            .frame(width: max(6, g.size.width * CGFloat(urges.count) / CGFloat(max(maxN, 1))), height: 8)
                            .frame(maxHeight: .infinity)
                    }
                    .frame(height: 16)
                    Text("\(urges.count)").monospacedDigit().frame(width: 28, alignment: .trailing)
                    Text(feelings).font(.caption).foregroundStyle(.secondary).frame(width: 110, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if situation != .unknown {
                HStack(spacing: 6) {
                    Text("When \(situation.label.lowercased()), I'll").font(.caption).foregroundStyle(.secondary)
                    TextField(situation.suggestion, text: Binding(
                        get: { state.settings.plans[situation.rawValue] ?? "" },
                        set: { state.settings.plans[situation.rawValue] = $0.isEmpty ? nil : $0 }))
                        .textFieldStyle(.roundedBorder).font(.caption)
                }
                .padding(.leading, 30)
            }
        }
    }
}

private struct UrgeCard: View {
    @EnvironmentObject var state: AppState
    let urge: Urge
    @ViewState private var expanded = false

    private static let time: DateFormatter = { let f = DateFormatter(); f.dateFormat = "EEE d MMM · h:mm a"; return f }()

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(Self.time.string(from: urge.ts)).font(.callout.weight(.semibold))
                Text(urge.site.isEmpty ? "check-in" : urge.site).font(.callout).foregroundStyle(.indigo)
                if urge.attempts > 1 { Text("×\(urge.attempts)").font(.caption).foregroundStyle(.secondary) }
                Spacer()
                if let f = urge.feeling { Text("\(f.emoji) \(f.label)").font(.caption) }
                Text(urge.outcome).font(.caption).padding(.horizontal, 7).padding(.vertical, 2)
                    .background(outcomeColor.opacity(0.15), in: Capsule()).foregroundStyle(outcomeColor)
            }
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: urge.situation.icon).foregroundStyle(.secondary).frame(width: 16)
                Text("**\(urge.situation.label).** \(urge.evidence)").font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            if !urge.thought.isEmpty {
                Text("“\(urge.thought)”").font(.callout.italic()).padding(.leading, 22).fixedSize(horizontal: false, vertical: true)
            }
            if !urge.insight.isEmpty {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "sparkles").foregroundStyle(.indigo).frame(width: 16)
                    Text(urge.insight).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            if !urge.timeline.isEmpty {
                DisclosureGroup(isExpanded: $expanded) {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(Array(UrgeReview.merged(urge.timeline).enumerated()), id: \.offset) { _, s in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(Self.clock(s.start)).font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 62, alignment: .leading)
                                Text(TriggerDetector.m(s.seconds)).font(.caption.monospacedDigit()).frame(width: 46, alignment: .trailing)
                                Image(systemName: s.isAway ? "moon.zzz" : s.typingSecs > 5 ? "keyboard" : "rectangle.on.rectangle")
                                    .font(.caption).foregroundStyle(.secondary).frame(width: 16)
                                Text(s.label).font(.caption).lineLimit(1).truncationMode(.middle)
                            }
                        }
                    }
                    .padding(.top, 4)
                } label: {
                    Text("The \(Int(((urge.timeline.last?.end ?? urge.ts).timeIntervalSince(urge.timeline.first?.start ?? urge.ts) / 60).rounded())) minutes before").font(.caption)
                }
                .padding(.leading, 22)
            }
            HStack {
                Spacer()
                Button("Delete") { state.deleteUrge(urge.id) }.buttonStyle(.borderless).font(.caption2).foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12))
    }

    private var outcomeColor: Color {
        urge.outcome.hasPrefix("unlocked") ? .orange : urge.outcome == "blocked" || urge.outcome == "check-in" ? .secondary : .green
    }

    private static func clock(_ d: Date) -> String {
        let f = DateFormatter(); f.dateFormat = "h:mm:ss"; return f.string(from: d)
    }
}
