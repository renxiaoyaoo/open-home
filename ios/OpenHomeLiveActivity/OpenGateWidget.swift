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

// NOTE (task 538, Ren: 小组件改了之后门禁没了): WidgetKit interactive
// buttons only support the .plain button style. Build 21's custom
// GateCardPressStyle (and glassEffect card) made the gate buttons
// render nothing at all on device, so the widget showed no gates.
// Keep .plain + an explicit card background below; do not reintroduce
// a custom ButtonStyle or glassEffect in this widget.

private struct OpenGateWidgetView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.colorScheme) private var colorScheme
    let entry: OpenGateWidgetEntry

    // Accent/state colors come from the shared GateCardState tokens
    // (GateWidgetShared.swift) so widget and app cards match exactly.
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
            .foregroundStyle(Color.openHomeAccent)
            .frame(maxWidth: .infinity, minHeight: 26)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("进入 OpenHome 门禁页")
    }

    // One gate = one full card: big lock icon, gate name,
    // community name. The whole card is the press target/feedback
    // area; no action text (Ren design feedback, task 431 slice 6).
    private func gateCard(_ gate: GateWidgetGate, iconSize: CGFloat, nameFont: Font) -> some View {
        let state = state(for: gate)
        return VStack(spacing: 5) {
            Image(systemName: state.symbol)
                .font(.system(size: iconSize, weight: .semibold))
                .foregroundStyle(state.color)
            Text(gate.name)
                .font(nameFont)
                .foregroundStyle(.primary)
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .minimumScaleFactor(0.75)
            if let status = state.statusText {
                Text(status)
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(state.color)
                    .lineLimit(1)
            } else if let community = gate.communityName {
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
        .background {
            RoundedRectangle(cornerRadius: GateCardState.cornerRadius, style: .continuous)
                .fill(Color.openHomeSurface.opacity(0.92))
                .overlay {
                    RoundedRectangle(cornerRadius: GateCardState.cornerRadius, style: .continuous)
                        .fill(state.color.opacity(state.tintOpacity))
                }
                .overlay {
                    RoundedRectangle(cornerRadius: GateCardState.cornerRadius, style: .continuous)
                        .strokeBorder(state == .idle ? Color.white.opacity(0.45) : state.color.opacity(0.85), lineWidth: state == .idle ? 1 : 2)
                }
        }
        .contentShape(RoundedRectangle(cornerRadius: GateCardState.cornerRadius, style: .continuous))
    }

    @ViewBuilder private var small: some View {
        VStack(spacing: 6) {
            enterAppHeader
            if let gate = entry.gates.first {
                Button(intent: OpenGateIntent(gateID: gate.id)) {
                    gateCard(gate, iconSize: 32, nameFont: .title3.weight(.bold))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("打开\(gate.name)")
                .accessibilityValue(accessibilityStatus(for: gate))
            } else {
                emptyState
            }
        }
    }

    // Medium: header strip into the app, gates share the remaining
    // width equally as cards, side by side.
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
                        .buttonStyle(.plain)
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
                Image(systemName: state(for: gate).symbol)
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(state(for: gate).color)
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
                    Image(systemName: state(for: gate).symbol)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(state(for: gate).color)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(gate.name)
                            .font(.headline)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        if let status = state(for: gate).statusText {
                            Text(status)
                                .font(.caption.weight(.bold))
                                .foregroundStyle(state(for: gate).color)
                                .lineLimit(1)
                        } else if let community = gate.communityName {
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
                .foregroundStyle(Color.openHomeAccent)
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

    // Card state from the shared outcome (task 703 slice B): opening
    // is published the instant a tap is claimed, success/failure hold
    // for 30 seconds, then back to idle (timeline entry at +30s).
    private func state(for gate: GateWidgetGate) -> GateCardState {
        switch recentOutcome(for: gate)?.status {
        case .opening: .opening
        case .success: .success
        case .failure: .failure
        case nil: .idle
        }
    }

    private func accessibilityStatus(for gate: GateWidgetGate) -> String {
        switch state(for: gate) {
        case .opening: "开门中"
        case .success: "已打开"
        case .failure: "未成功，点按重试"
        case .idle: "已锁"
        }
    }
}
