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
            let expiry = outcome.date.addingTimeInterval(5 * 60)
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
        .configurationDisplayName("开门")
        .description("点按直接打开常用门禁，不打开 App。")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular])
    }
}

private struct OpenGateWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: OpenGateWidgetEntry

    private static let pine = Color(red: 0.09, green: 0.25, blue: 0.23)
    private static let pineLight = Color(red: 0.16, green: 0.42, blue: 0.38)
    private static let cream = Color(red: 0.96, green: 0.93, blue: 0.88)
    private static let amber = Color(red: 0.95, green: 0.66, blue: 0.23)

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
                LinearGradient(colors: [Self.pine, Self.pineLight], startPoint: .topLeading, endPoint: .bottomTrailing)
            }
        }
        .widgetURL(URL(string: "openhome://module/gate"))
    }

    @ViewBuilder private var small: some View {
        if let gate = entry.gates.first {
            Button(intent: OpenGateIntent(gateID: gate.id)) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(gate.communityName ?? gate.name)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 0)
                    Image(systemName: symbol(for: gate))
                        .font(.system(size: 34, weight: .semibold))
                        .foregroundStyle(Self.amber)
                    Text(statusText(for: gate))
                        .font(.title3.weight(.bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    if gate.communityName != nil {
                        Text(gate.name)
                            .font(.caption)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .opacity(0.85)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .foregroundStyle(Self.cream)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("打开\(gate.name)")
            .accessibilityValue(statusText(for: gate))
        } else {
            emptyState
        }
    }

    @ViewBuilder private var medium: some View {
        if entry.gates.isEmpty {
            emptyState
        } else {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(entry.gates.prefix(4)) { gate in
                    Button(intent: OpenGateIntent(gateID: gate.id)) {
                        HStack(spacing: 10) {
                            Image(systemName: symbol(for: gate))
                                .font(.body.weight(.semibold))
                                .foregroundStyle(Self.amber)
                                .frame(width: 24)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(gate.name)
                                    .font(.subheadline.weight(.semibold))
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                if let community = gate.communityName {
                                    Text(community)
                                        .font(.caption2)
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                        .opacity(0.8)
                                }
                            }
                            Spacer(minLength: 4)
                            Text(statusText(for: gate))
                                .font(.caption.weight(.semibold))
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
                        .foregroundStyle(Self.cream)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("打开\(gate.name)")
                    .accessibilityValue(statusText(for: gate))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    @ViewBuilder private var accessoryCircular: some View {
        if let gate = entry.gates.first {
            Button(intent: OpenGateIntent(gateID: gate.id)) {
                VStack(spacing: 1) {
                    Image(systemName: symbol(for: gate))
                        .font(.title3.weight(.semibold))
                    Text("开门")
                        .font(.caption2.weight(.semibold))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("打开\(gate.name)")
        } else {
            VStack(spacing: 1) {
                Image(systemName: "lock")
                Text("开门").font(.caption2.weight(.semibold))
            }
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
                        Text(statusText(for: gate))
                            .font(.caption)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("打开\(gate.name)")
            .accessibilityValue(statusText(for: gate))
        } else {
            HStack(spacing: 8) {
                Image(systemName: "lock")
                Text("打开 OpenHome 门禁页，门会自动显示")
                    .font(.caption.weight(.semibold))
                    .lineLimit(2)
            }
            .accessibilityLabel("打开 OpenHome 门禁页，连接后门会自动显示")
        }
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: "lock")
                .font(.title2.weight(.semibold))
                .foregroundStyle(Self.amber)
            Text("打开 OpenHome")
                .font(.headline.weight(.bold))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Text("点按打开门禁页，连接后门会自动显示在这里；点星标可设常用")
                .font(.caption)
                .opacity(0.85)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .foregroundStyle(Self.cream)
        .accessibilityLabel("打开 OpenHome 门禁页，连接后门会自动显示")
    }

    private func recentOutcome(for gate: GateWidgetGate) -> GateWidgetOutcome? {
        guard let outcome = entry.outcome, outcome.gateID == gate.id,
              entry.date.timeIntervalSince(outcome.date) < 5 * 60 else { return nil }
        return outcome
    }

    private func symbol(for gate: GateWidgetGate) -> String {
        switch recentOutcome(for: gate)?.status {
        case .success: "checkmark.circle.fill"
        case .failure: "exclamationmark.triangle.fill"
        case nil: "lock.open.fill"
        }
    }

    private func statusText(for gate: GateWidgetGate) -> String {
        guard let outcome = recentOutcome(for: gate) else { return "开门" }
        switch outcome.status {
        case .success:
            return "已开门 \(outcome.date.formatted(date: .omitted, time: .shortened))"
        case .failure:
            return "未成功，点按重试"
        }
    }
}
