import UIKit
import AppIntents
import SwiftUI
import WidgetKit

struct OpenGateWidgetEntry: TimelineEntry {
    let date: Date
    let gates: [GateWidgetGate]
    let outcome: GateWidgetOutcome?
}

struct OpenGateWidgetProvider: TimelineProvider {
    func placeholder(in context: Context) -> OpenGateWidgetEntry {
        OpenGateWidgetEntry(
            date: Date(),
            gates: [GateWidgetGate(id: "placeholder", handle: "", name: "小区大门", communityName: nil)],
            outcome: nil
        )
    }

    func getSnapshot(in context: Context, completion: @escaping (OpenGateWidgetEntry) -> Void) {
        completion(entry())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<OpenGateWidgetEntry>) -> Void) {
        // Task 431 Free path: if the shared cache is empty (widget added
        // before the app ever wrote it), fetch gates directly with the
        // shared connection + keychain token instead of showing the
        // empty state until the app is opened.
        if GateWidgetStore.loadGates().isEmpty {
            Task {
                if let provider = try? OpenHomeIntentEnvironment.gateProvider(),
                   let resources = try? await provider.resources() {
                    GateWidgetStore.saveGates(resources, reloadTimeline: false)
                }
                completion(timeline())
            }
            return
        }
        completion(timeline())
    }

    private func timeline() -> Timeline<OpenGateWidgetEntry> {
        let current = entry()
        // Self-heal (task 431): ask again in ~15 minutes instead of
        // .never, so a timeline generated while the shared cache was
        // still empty recovers on its own even if an app-side reload is
        // missed. A success/failure outcome still returns to idle via
        // one future entry at its expiry.
        let refresh = current.date.addingTimeInterval(15 * 60)
        if let outcome = current.outcome {
            let expiry = outcome.date.addingTimeInterval(30)
            if expiry > current.date {
                let idle = OpenGateWidgetEntry(date: expiry, gates: current.gates, outcome: nil)
                return Timeline(entries: [current, idle], policy: .after(max(refresh, expiry)))
            }
        }
        return Timeline(entries: [current], policy: .after(refresh))
    }

    private func entry() -> OpenGateWidgetEntry {
        OpenGateWidgetEntry(date: Date(), gates: GateWidgetStore.loadGates(), outcome: GateWidgetStore.loadOutcome())
    }
}

struct OpenGateWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: GateWidgetStore.widgetKind, provider: OpenGateWidgetProvider()) { entry in
            OpenGateWidgetView(entry: entry)
        }
        .configurationDisplayName("门禁")
        .description("点按门禁卡片直接打开；点顶部标题进入 App。")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular])
    }
}

/// Whole-card press feedback (task 482, Ren: 按压反馈区域太小/不明显):
/// the entire glass card is the button, and pressing visibly shrinks
/// and brightens it instead of only the small lock circle reacting.
private struct GateCardPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .overlay {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(Color.white.opacity(configuration.isPressed ? 0.28 : 0))
            }
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

private extension View {
    /// Apple Liquid Glass card on iOS 26, frosted-material fallback
    /// below it (task 482, Ren: 按苹果玻璃风格做). The interactive
    /// glass variant also gives its own press response.
    @ViewBuilder func gateGlassCard(tint: Color?) -> some View {
        if #available(iOS 26.0, *) {
            if let tint {
                glassEffect(.regular.tint(tint.opacity(0.35)).interactive(), in: .rect(cornerRadius: 20))
            } else {
                glassEffect(.regular.interactive(), in: .rect(cornerRadius: 20))
            }
        } else {
            background {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(.ultraThinMaterial)
                    .overlay {
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .fill((tint ?? .white).opacity(tint == nil ? 0.18 : 0.30))
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.45), lineWidth: 1)
                    }
            }
        }
    }
}

private struct OpenGateWidgetView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.colorScheme) private var colorScheme
    let entry: OpenGateWidgetEntry

    // Same warm taupe accent as the app (RootView tokens), now over a
    // soft tinted backdrop so the glass cards have something to refract.
    private var accent: Color {
        colorScheme == .dark
            ? Color(red: 0.78, green: 0.74, blue: 0.68)
            : Color(red: 0.435, green: 0.396, blue: 0.349)
    }

    var body: some View {
        Group {
            switch family {
            case .systemMedium:
                medium
            case .accessoryCircular:
                accessoryCircular
            case .accessoryRectangular:
                accessoryRectangular
            default:
                small
            }
        }
        .containerBackground(for: .widget) {
            if family == .accessoryCircular || family == .accessoryRectangular {
                Color.clear
            } else {
                LinearGradient(
                    colors: colorScheme == .dark
                        ? [Color(red: 0.16, green: 0.15, blue: 0.13), Color(red: 0.10, green: 0.10, blue: 0.09)]
                        : [Color(red: 0.94, green: 0.92, blue: 0.89), Color(red: 0.86, green: 0.83, blue: 0.78)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            }
        }
        .widgetURL(URL(string: "openhome://module/gate"))
    }

    /// Reserved strip that opens the app instead of a gate (task 482,
    /// Ren: 应该留有区域可以点击进入app). It sits outside every
    /// OpenGateIntent button, so taps here never trigger a door.
    private var enterAppHeader: some View {
        Link(destination: URL(string: "openhome://module/gate")!) {
            HStack(spacing: 5) {
                Image(systemName: "house.fill")
                    .font(.footnote.weight(.semibold))
                Text("门禁")
                    .font(.subheadline.weight(.bold))
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.bold))
            }
            .foregroundStyle(accent)
            .frame(maxWidth: .infinity, minHeight: 26)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("进入 OpenHome 门禁页")
    }

    // One gate = one full glass card: big lock icon, gate name,
    // community name. The whole card is the press target/feedback
    // area; no action text (Ren design feedback, task 431 slice 6).
    private func gateCard(_ gate: GateWidgetGate, iconSize: CGFloat, nameFont: Font) -> some View {
        VStack(spacing: 5) {
            Image(systemName: symbol(for: gate))
                .font(.system(size: iconSize, weight: .semibold))
                .foregroundStyle(iconColor(for: gate))
            Text(gate.name)
                .font(nameFont)
                .foregroundStyle(.primary)
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .minimumScaleFactor(0.75)
            if let community = gate.communityName {
                Text(community)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .gateGlassCard(tint: cardTint(for: gate))
        .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    @ViewBuilder private var small: some View {
        VStack(spacing: 6) {
            enterAppHeader
            if let gate = entry.gates.first {
                Button(intent: OpenGateIntent(gateID: gate.id)) {
                    gateCard(gate, iconSize: 32, nameFont: .title3.weight(.bold))
                }
                .buttonStyle(GateCardPressStyle())
                .accessibilityLabel("打开\(gate.name)")
                .accessibilityValue(accessibilityStatus(for: gate))
            } else {
                emptyState
            }
        }
    }

    // Medium: header strip into the app, gates share the remaining
    // width equally as glass cards, side by side.
    @ViewBuilder private var medium: some View {
        VStack(spacing: 6) {
            enterAppHeader
            if entry.gates.isEmpty {
                emptyState
            } else {
                HStack(spacing: 8) {
                    ForEach(entry.gates.prefix(4)) { gate in
                        Button(intent: OpenGateIntent(gateID: gate.id)) {
                            gateCard(gate, iconSize: 26, nameFont: .headline.weight(.bold))
                        }
                        .buttonStyle(GateCardPressStyle())
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .accessibilityLabel("打开\(gate.name)")
                        .accessibilityValue(accessibilityStatus(for: gate))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    @ViewBuilder private var accessoryCircular: some View {
        if let gate = entry.gates.first {
            Button(intent: OpenGateIntent(gateID: gate.id)) {
                Image(systemName: symbol(for: gate))
                    .font(.title2.weight(.semibold))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("打开\(gate.name)")
            .accessibilityValue(accessibilityStatus(for: gate))
        } else {
            Image(systemName: "lock.fill")
                .font(.title2.weight(.semibold))
                .accessibilityLabel("打开 OpenHome 门禁页，连接后门会自动显示")
        }
    }

    @ViewBuilder private var accessoryRectangular: some View {
        if let gate = entry.gates.first {
            Button(intent: OpenGateIntent(gateID: gate.id)) {
                HStack(spacing: 8) {
                    Image(systemName: symbol(for: gate))
                        .font(.title3.weight(.semibold))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(gate.name)
                            .font(.headline)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        if let community = gate.communityName {
                            Text(community)
                                .font(.caption)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("打开\(gate.name)")
            .accessibilityValue(accessibilityStatus(for: gate))
        } else {
            HStack(spacing: 8) {
                Image(systemName: "lock.fill")
                Text("打开 OpenHome 门禁页，门会自动显示")
                    .font(.caption.weight(.semibold))
                    .lineLimit(2)
            }
            .accessibilityLabel("打开 OpenHome 门禁页，连接后门会自动显示")
        }
    }

    private var emptyState: some View {
        VStack(spacing: 6) {
            Image(systemName: "lock.fill")
                .font(.title2.weight(.semibold))
                .foregroundStyle(accent)
            Text("打开 OpenHome")
                .font(.headline.weight(.bold))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Text("点按打开门禁页，连接后门会自动显示在这里；点星标可设常用")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityLabel("打开 OpenHome 门禁页，连接后门会自动显示")
    }

    private func recentOutcome(for gate: GateWidgetGate) -> GateWidgetOutcome? {
        guard let outcome = entry.outcome, outcome.gateID == gate.id,
              entry.date.timeIntervalSince(outcome.date) < 30 else { return nil }
        return outcome
    }

    // Locked before opening, open lock for 30 seconds after a
    // successful open, then back to locked (timeline entry at +30s).
    private func symbol(for gate: GateWidgetGate) -> String {
        recentOutcome(for: gate)?.status == .success ? "lock.open.fill" : "lock.fill"
    }

    private func iconColor(for gate: GateWidgetGate) -> Color {
        switch recentOutcome(for: gate)?.status {
        case .success: .green
        case .failure: .red
        case nil: accent
        }
    }

    /// Outcome tints the whole glass card, so success/failure reads at
    /// a glance instead of only recoloring the small lock icon.
    private func cardTint(for gate: GateWidgetGate) -> Color? {
        switch recentOutcome(for: gate)?.status {
        case .success: .green
        case .failure: .red
        case nil: nil
        }
    }

    private func accessibilityStatus(for gate: GateWidgetGate) -> String {
        switch recentOutcome(for: gate)?.status {
        case .success: "已打开"
        case .failure: "未成功，点按重试"
        case nil: "已锁"
        }
    }
}
