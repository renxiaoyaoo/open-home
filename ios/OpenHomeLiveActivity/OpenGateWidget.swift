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
        .description("点按门禁图标直接打开，不打开 App。")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular])
    }
}

private struct OpenGateWidgetView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.colorScheme) private var colorScheme
    let entry: OpenGateWidgetEntry

    // Same visual language as the app (RootView tokens): grouped
    // background, secondary grouped surface, warm taupe accent.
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
                Color(uiColor: .systemGroupedBackground)
            }
        }
        .widgetURL(URL(string: "openhome://module/gate"))
    }

    // One gate column: lock icon, gate name, community name. No
    // action text (Ren design feedback, task 431 slice 6).
    private func gateColumn(_ gate: GateWidgetGate, iconSize: CGFloat) -> some View {
        VStack(spacing: 6) {
            Image(systemName: symbol(for: gate))
                .font(.system(size: iconSize, weight: .semibold))
                .foregroundStyle(iconColor(for: gate))
                .frame(width: iconSize * 2, height: iconSize * 2)
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: Circle())
            Text(gate.name)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .minimumScaleFactor(0.8)
            if let community = gate.communityName {
                Text(community)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
    }

    @ViewBuilder private var small: some View {
        if let gate = entry.gates.first {
            Button(intent: OpenGateIntent(gateID: gate.id)) {
                gateColumn(gate, iconSize: 26)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("打开\(gate.name)")
            .accessibilityValue(accessibilityStatus(for: gate))
        } else {
            emptyState
        }
    }

    // Medium: gates share the width equally, side by side.
    @ViewBuilder private var medium: some View {
        if entry.gates.isEmpty {
            emptyState
        } else {
            HStack(spacing: 8) {
                ForEach(entry.gates.prefix(4)) { gate in
                    Button(intent: OpenGateIntent(gateID: gate.id)) {
                        gateColumn(gate, iconSize: 20)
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

    private func accessibilityStatus(for gate: GateWidgetGate) -> String {
        switch recentOutcome(for: gate)?.status {
        case .success: "已打开"
        case .failure: "未成功，点按重试"
        case nil: "已锁"
        }
    }
}
