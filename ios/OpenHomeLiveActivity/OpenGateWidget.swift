import UIKit
import AppIntents
import SwiftUI
import WidgetKit

/// Module a widget instance shows (task 703 slice D, Ren 2026-12-26
/// v3 final): long-press edit selects the module only — gates are
/// never picked per-door, they follow the app favourites order.
/// One instance shows one module; the large family shows two groups,
/// each with its own module selection.
enum OpenHomeWidgetModule: String, AppEnum {
    case gate, auto, living, lock

    static var typeDisplayRepresentation: TypeDisplayRepresentation = "模块"
    static var caseDisplayRepresentations: [OpenHomeWidgetModule: DisplayRepresentation] = [
        .gate: "门禁",
        .auto: "车辆",
        .living: "家电",
        .lock: "门锁",
    ]

    var title: String {
        switch self {
        case .gate: "门禁"
        case .auto: "车辆"
        case .living: "家电"
        case .lock: "门锁"
        }
    }

    /// Same symbols as the app tabs (AppModel.Module.symbol).
    var symbol: String {
        switch self {
        case .gate: "door.left.hand.open"
        case .auto: "car.side"
        case .living: "washer"
        case .lock: "lock.shield"
        }
    }

    /// Deep link into the matching app tab (RootView open(url:)
    /// handles gate/living/auto/lock).
    var deepLink: URL {
        URL(string: "openhome://module/\(rawValue)")!
    }
}

struct OpenHomeWidgetConfigurationIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "OpenHome 模块"
    static var description = IntentDescription("选择小组件显示的模块；大号小组件上下两组各选一个。门禁按 App 收藏顺序显示，不单独选门。")

    @Parameter(title: "模块", default: .gate)
    var module: OpenHomeWidgetModule

    @Parameter(title: "大号下半组模块", default: .auto)
    var secondModule: OpenHomeWidgetModule

    init() {}
}

struct OpenGateWidgetEntry: TimelineEntry {
    let date: Date
    let gates: [GateWidgetGate]
    let outcome: GateWidgetOutcome?
    let module: OpenHomeWidgetModule
    let secondModule: OpenHomeWidgetModule
}

struct OpenGateWidgetProvider: AppIntentTimelineProvider {
    typealias Entry = OpenGateWidgetEntry
    typealias Intent = OpenHomeWidgetConfigurationIntent

    func placeholder(in context: Context) -> OpenGateWidgetEntry {
        OpenGateWidgetEntry(
            date: Date(),
            gates: [GateWidgetGate(id: "placeholder", handle: "", name: "小区大门", communityName: nil)],
            outcome: nil,
            module: .gate,
            secondModule: .auto
        )
    }

    func snapshot(for configuration: OpenHomeWidgetConfigurationIntent, in context: Context) async -> OpenGateWidgetEntry {
        entry(for: configuration)
    }

    func timeline(for configuration: OpenHomeWidgetConfigurationIntent, in context: Context) async -> Timeline<OpenGateWidgetEntry> {
        // Task 431 Free path: if the shared cache is empty (widget added
        // before the app ever wrote it), fetch gates directly with the
        // shared connection + keychain token instead of showing the
        // empty state until the app is opened. An empty result can also
        // legitimately mean "no favourites yet" (703 slice D: no
        // fallback to unfavourited gates), so the empty state below is
        // a real state, not an error.
        if GateWidgetStore.loadGates().isEmpty,
           let provider = try? OpenHomeIntentEnvironment.gateProvider(),
           let resources = try? await provider.resources() {
            GateWidgetStore.saveGates(resources, reloadTimeline: false)
        }
        let current = entry(for: configuration)
        // Self-heal (task 431): ask again in ~15 minutes instead of
        // .never, so a timeline generated while the shared cache was
        // still empty recovers on its own even if an app-side reload is
        // missed. A success/failure outcome still returns to idle via
        // one future entry at its expiry.
        let refresh = current.date.addingTimeInterval(15 * 60)
        if let outcome = current.outcome {
            let expiry = outcome.date.addingTimeInterval(30)
            if expiry > current.date {
                let idle = OpenGateWidgetEntry(
                    date: expiry, gates: current.gates, outcome: nil,
                    module: current.module, secondModule: current.secondModule
                )
                return Timeline(entries: [current, idle], policy: .after(max(refresh, expiry)))
            }
        }
        return Timeline(entries: [current], policy: .after(refresh))
    }

    private func entry(for configuration: OpenHomeWidgetConfigurationIntent) -> OpenGateWidgetEntry {
        OpenGateWidgetEntry(
            date: Date(),
            gates: GateWidgetStore.loadGates(),
            outcome: GateWidgetStore.loadOutcome(),
            module: configuration.module,
            secondModule: configuration.secondModule
        )
    }
}

struct OpenGateWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: GateWidgetStore.widgetKind,
            intent: OpenHomeWidgetConfigurationIntent.self,
            provider: OpenGateWidgetProvider()
        ) { entry in
            OpenGateWidgetView(entry: entry)
        }
        .configurationDisplayName("OpenHome")
        .description("长按编辑选择模块：门禁按收藏顺序点按直接打开，车辆/家电/门锁点按进入对应页。")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryCircular, .accessoryRectangular])
    }
}

// NOTE (task 538, Ren: 小组件改了之后门禁没了): WidgetKit interactive
// buttons only support the .plain button style. Build 21's custom
// GateCardPressStyle (and glassEffect card) made the gate buttons
// render nothing at all on device, so the widget showed no gates.
// Do not reintroduce a custom ButtonStyle or glassEffect here.
// Task 752 (Ren: 小组件门禁按压反馈基本没有，要跟 App 对齐；
// 2027-01-01 看设计图批准：按下立即要有反馈并禁止再按): the gate
// card is a Toggle instead of a Button. The system flips a widget
// Toggle the instant it is tapped, before the intent runs, and
// GateToggleStyle renders that flipped position with the app's
// press-down look (GateCardPressStyle: brand-yellow flood 0.55,
// 4pt accent ring, scale 0.94, lock glyph unchanged) until the
// published opening state arrives and the existing opening card
// takes over. Opening/success/failure looks, colours and durations
// are unchanged; repeat taps while opening/success never flip the
// card back or re-run the open (flip-off is ignored by the intent,
// success repeats hit the beginOpen cooldown). No new colour or
// state; the style only picks which existing look to draw.

private struct OpenGateWidgetView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.colorScheme) private var colorScheme
    let entry: OpenGateWidgetEntry

    // Accent/state colors come from the shared GateCardState tokens
    // (GateWidgetShared.swift) so widget and app cards match exactly.
    var body: some View {
        Group {
            switch family {
            case .systemLarge:
                large
            case .systemMedium:
                section(module: entry.module, gateLimit: 3, compactHeader: false)
            case .accessoryCircular:
                accessoryCircular
            case .accessoryRectangular:
                accessoryRectangular
            default:
                section(module: entry.module, gateLimit: 1, compactHeader: true)
            }
        }
        .containerBackground(for: .widget) {
            if family == .accessoryCircular || family == .accessoryRectangular {
                Color.clear
            } else {
                // Icon-yellow base (710 slice A); dark mode keeps
                // the warm dark with an amber cast.
                LinearGradient(
                    colors: colorScheme == .dark
                        ? [Color(red: 0.165, green: 0.129, blue: 0.075), Color(red: 0.090, green: 0.078, blue: 0.063)] // #2A2113 -> #171410
                        : [Color(red: 1.000, green: 0.992, blue: 0.965), Color(red: 1.000, green: 0.945, blue: 0.808)], // #FFFDF6 -> #FFF1CE (739 A淡奶油)
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            }
        }
        .widgetURL(entry.module.deepLink)
    }

    // Large: two groups stacked, each group its own module + header,
    // so e.g. gates on top and the vehicle below (703 slice D).
    private var large: some View {
        VStack(spacing: 8) {
            section(module: entry.module, gateLimit: 3, compactHeader: false)
            Divider()
            section(module: entry.secondModule, gateLimit: 3, compactHeader: false)
        }
    }

    /// One module group: brand header strip + module body.
    private func section(module: OpenHomeWidgetModule, gateLimit: Int, compactHeader: Bool) -> some View {
        VStack(spacing: 6) {
            header(module: module, compact: compactHeader)
            moduleBody(module: module, gateLimit: gateLimit)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Top strip: no background, whole strip tappable into the module
    /// tab; left is the icon-pattern logo + OpenHome at every size
    /// (710 slice C, Ren item 8: 不是只有个 OH, small included),
    /// right just the module name + chevron with no button
    /// background. Both texts are single-line with truncation and
    /// shrink-to-fit so selecting a module can never stretch the
    /// strip (Ren item 4).
    private func header(module: OpenHomeWidgetModule, compact: Bool) -> some View {
        Link(destination: module.deepLink) {
            HStack(spacing: 5) {
                OpenHomeBrandMark(size: compact ? 17 : 20)
                Text("OpenHome")
                    .font((compact ? Font.footnote : Font.subheadline).weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Spacer(minLength: 4)
                Text("\(module.title) ›")
                    .font((compact ? Font.footnote : Font.subheadline).weight(.semibold))
                    .foregroundStyle(Color.openHomeAccent)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .frame(maxWidth: .infinity, minHeight: 22)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("进入 OpenHome \(module.title)页")
    }

    @ViewBuilder
    private func moduleBody(module: OpenHomeWidgetModule, gateLimit: Int) -> some View {
        if module == .gate {
            if entry.gates.isEmpty {
                emptyGateState
            } else {
                // Favourites order as saved by the app: small shows the
                // 1st favourite, medium/large the first 3; fewer
                // favourites simply show fewer cards (703 slice D).
                HStack(spacing: 8) {
                    ForEach(entry.gates.prefix(gateLimit)) { gate in
                        Toggle(isOn: state(for: gate) == .opening,
                               intent: OpenGateToggleIntent(gateID: gate.id)) {
                            Text(gate.name)
                        }
                        .toggleStyle(GateToggleStyle { isOn in
                            gateCard(gate, state: state(for: gate),
                                     pressed: isPressed(isOn: isOn, entryState: state(for: gate)),
                                     iconSize: gateLimit == 1 ? 28 : 22,
                                     nameFont: gateLimit == 1 ? .title3.weight(.heavy) : .subheadline.weight(.heavy))
                        })
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .accessibilityLabel("打开\(gate.name)")
                        .accessibilityValue(accessibilityStatus(for: gate))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else {
            moduleTile(module: module)
        }
    }

    /// Non-gate module body: one big tile into that module's page.
    /// The vehicle tile reserves the lower area for future controls —
    /// layout only, no fake buttons and no control commands (vehicle
    /// control writes need Ren's separate approval, task 310/703).
    private func moduleTile(module: OpenHomeWidgetModule) -> some View {
        Link(destination: module.deepLink) {
            // Compact fixed budget (710 slice C, Ren item 4: 选车辆时
            // 文字把界面撑开了): small/medium bodies and each half of
            // large are only ~125pt tall after the header, so the
            // tile content must fit that — 40pt medallion, tight
            // spacing, and every text single-line + shrink-to-fit
            // instead of wrapping wider/taller than the widget.
            VStack(spacing: 4) {
                ZStack {
                    Circle()
                        .fill(Color.openHomeBrandYellow.opacity(0.45))
                        .frame(width: 40, height: 40)
                    Image(systemName: module.symbol)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(Color.openHomeAccent)
                }
                Text(module.title)
                    .font(.headline.weight(.bold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Text("点按进入\(module.title)页")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                if module == .auto {
                    // Reserved control row: intentionally empty of any
                    // button until vehicle controls are approved.
                    Text("车辆控制即将推出")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(minHeight: 16)
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                RoundedRectangle(cornerRadius: GateCardState.cornerRadius, style: .continuous)
                    .fill(Color.openHomeSurface.opacity(0.92))
                    .overlay {
                        RoundedRectangle(cornerRadius: GateCardState.cornerRadius, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.45), lineWidth: 1)
                    }
            }
            .contentShape(RoundedRectangle(cornerRadius: GateCardState.cornerRadius, style: .continuous))
        }
        .accessibilityLabel("进入 OpenHome \(module.title)页")
    }

    // One gate = one full card: light medallion with the lock icon
    // (same token as the app gate card), gate name, community name.
    // The whole card is the press target/feedback area; no action
    // text (Ren design feedback, task 431 slice 6). Opening keeps the
    // light base with the medallion one shade deeper and a spinner
    // (Ren 2026-12-26: 开门中保持浅底）; success light green with
    // lock.open.fill, failure red (703 slice D v3 final).
    private func gateCard(_ gate: GateWidgetGate, state: GateCardState, pressed: Bool, iconSize: CGFloat, nameFont: Font) -> some View {
        VStack(spacing: 4) {
            ZStack {
                Circle()
                    .fill(state.medallionColor)
                    .frame(width: iconSize + 22, height: iconSize + 22)
                if state == .opening {
                    ProgressView()
                        .tint(Color.openHomeAccent)
                } else {
                    Image(systemName: state.symbol)
                        .font(.system(size: iconSize * 0.72, weight: .semibold))
                        .foregroundStyle(state.iconColor)
                }
            }
            // Hierarchy (710 slice C, Ren item 6): gate name is the
            // primary line (heavy, primary colour); community name
            // is clearly subordinate — caption2 regular at reduced
            // opacity, one truncated line, never competing with or
            // stretching past the gate name.
            Text(gate.name)
                .font(nameFont)
                .foregroundStyle(.primary)
                // One line while a status shows, so the status row
                // below can never be squeezed/clipped out of the
                // card (build31, Ren: 没有开门中的字).
                .lineLimit(pressed || state.statusText != nil ? 1 : 2)
                .multilineTextAlignment(.center)
                .minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity)
            // Pressed = Toggle flipped, open in flight: show 开门中…
            // already in this pre-rendered snapshot. The opening
            // timeline entry published during perform may never
            // render before success supersedes it (build30 Ren
            // retest: 按下/变绿都对，唯缺开门中字）, so the flipped
            // snapshot must carry the text for the whole opening.
            // Same text/icon/colour as the App gateButton opening
            // status row (GateCardState.opening.statusText).
            if pressed || state.statusText != nil {
                HStack(spacing: 3) {
                    Image(systemName: !pressed && state == .success ? "checkmark.circle.fill" : !pressed && state == .failure ? "xmark.circle.fill" : "ellipsis.circle.fill")
                        .font(.footnote.weight(.bold))
                    Text(pressed ? (GateCardState.opening.statusText ?? "开门中…") : (state.statusText ?? ""))
                        .font(.footnote.weight(.bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .foregroundStyle(pressed ? GateCardState.opening.color : state.color)
                .layoutPriority(1)
            } else if let community = gate.communityName {
                Text(community)
                    .font(.caption2)
                    .foregroundStyle(.secondary.opacity(0.8))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .minimumScaleFactor(0.8)
                    .frame(maxWidth: .infinity)
            }
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            RoundedRectangle(cornerRadius: GateCardState.cornerRadius, style: .continuous)
                .fill(Color.openHomeSurface.opacity(0.92))
                .overlay {
                    RoundedRectangle(cornerRadius: GateCardState.cornerRadius, style: .continuous)
                        .fill(state.tintColor.opacity(state.tintOpacity))
                }
                .overlay {
                    RoundedRectangle(cornerRadius: GateCardState.cornerRadius, style: .continuous)
                        .strokeBorder(state == .idle ? Color.white.opacity(0.45) : state.color.opacity(0.95), lineWidth: state == .idle ? 1 : 3)
                }
        }
        .contentShape(RoundedRectangle(cornerRadius: GateCardState.cornerRadius, style: .continuous))
        // App press-down look (GateCardPressStyle tokens, task 752
        // design approved 2027-01-01): whole-card brand-yellow flood
        // 0.55 + 4pt accent ring + shrink to 0.94, drawn over the
        // unchanged idle/failure card the instant the Toggle flips,
        // before the opening state is published.
        .overlay {
            if pressed {
                RoundedRectangle(cornerRadius: GateCardState.cornerRadius, style: .continuous)
                    .fill(Color.openHomeBrandYellow.opacity(0.55))
                    .overlay {
                        RoundedRectangle(cornerRadius: GateCardState.cornerRadius, style: .continuous)
                            .strokeBorder(Color.openHomeAccent, lineWidth: 4)
                    }
            }
        }
        .scaleEffect(pressed ? 0.94 : 1)
        .animation(.easeOut(duration: 0.08), value: pressed)
    }

    // Lock-screen accessory stays a single-door direct open (the
    // first favourite), whatever module the home-screen widget shows.
    @ViewBuilder private var accessoryCircular: some View {
        if let gate = entry.gates.first {
            Toggle(isOn: state(for: gate) == .opening,
                   intent: OpenGateToggleIntent(gateID: gate.id)) {
                Text(gate.name)
            }
            .toggleStyle(GateToggleStyle { isOn in
                let state = state(for: gate)
                let pressed = isPressed(isOn: isOn, entryState: state)
                return Group {
                    if state == .opening {
                        ProgressView()
                            .tint(Color.openHomeAccent)
                    } else {
                        Image(systemName: state.symbol)
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(state.color)
                    }
                }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background {
                        if pressed {
                            Circle().fill(Color.openHomeBrandYellow.opacity(0.55))
                        }
                    }
                    .scaleEffect(pressed ? 0.94 : 1)
        .animation(.easeOut(duration: 0.08), value: pressed)
                    .contentShape(Rectangle())
            })
            .accessibilityLabel("打开\(gate.name)")
            .accessibilityValue(accessibilityStatus(for: gate))
        } else {
            Image(systemName: "lock.fill")
                .font(.title2.weight(.semibold))
                .accessibilityLabel("打开 OpenHome 门禁页，收藏门禁后会自动显示")
        }
    }

    @ViewBuilder private var accessoryRectangular: some View {
        if let gate = entry.gates.first {
            Toggle(isOn: state(for: gate) == .opening,
                   intent: OpenGateToggleIntent(gateID: gate.id)) {
                Text(gate.name)
            }
            .toggleStyle(GateToggleStyle { isOn in
                let state = state(for: gate)
                let pressed = isPressed(isOn: isOn, entryState: state)
                return HStack(spacing: 8) {
                    Image(systemName: state.symbol)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(state.color)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(gate.name)
                            .font(.headline.weight(.heavy))
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .minimumScaleFactor(0.8)
                        if pressed || state.statusText != nil {
                            Text(pressed ? (GateCardState.opening.statusText ?? "开门中…") : (state.statusText ?? ""))
                                .font(.footnote.weight(.bold))
                                .foregroundStyle(pressed ? GateCardState.opening.color : state.color)
                                .lineLimit(1)
                                .layoutPriority(1)
                        } else if let community = gate.communityName {
                            Text(community)
                                .font(.caption2)
                                .foregroundStyle(.secondary.opacity(0.8))
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .minimumScaleFactor(0.8)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .background {
                    if pressed {
                        RoundedRectangle(cornerRadius: GateCardState.cornerRadius, style: .continuous)
                            .fill(Color.openHomeBrandYellow.opacity(0.55))
                            .overlay {
                                RoundedRectangle(cornerRadius: GateCardState.cornerRadius, style: .continuous)
                                    .strokeBorder(Color.openHomeAccent, lineWidth: 4)
                            }
                    }
                }
                .scaleEffect(pressed ? 0.94 : 1)
        .animation(.easeOut(duration: 0.08), value: pressed)
                .contentShape(Rectangle())
            })
            .accessibilityLabel("打开\(gate.name)")
            .accessibilityValue(accessibilityStatus(for: gate))
        } else {
            HStack(spacing: 8) {
                Image(systemName: "lock.fill")
                Text("打开 OpenHome 门禁页，收藏门禁后会自动显示")
                    .font(.caption.weight(.semibold))
                    .lineLimit(2)
            }
            .accessibilityLabel("打开 OpenHome 门禁页，收藏门禁后会自动显示")
        }
    }

    /// No favourites: guide to favourite in the app, never fall back
    /// to unfavourited gates (Ren 2026-12-26 v3 final).
    private var emptyGateState: some View {
        Link(destination: OpenHomeWidgetModule.gate.deepLink) {
            VStack(spacing: 4) {
                Image(systemName: "star")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(Color.openHomeAccent)
                Text("暂无收藏门禁")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Text("在 App 门禁页点星标收藏，收藏的门会按顺序显示在这里")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.85)
            }
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("暂无收藏门禁，点按打开 OpenHome 门禁页收藏")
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

    /// Press-down look is showing (task 752, design approved
    /// 2027-01-01; sequence aligned to the app after Ren's build29
    /// retest 19:13 CST: 动效没对齐、开门中状态呢): tapping flips
    /// the Toggle on before the intent runs, so on + entry still
    /// idle/failure draws the app's press-down look (flood 0.55,
    /// 4pt ring, scale 0.94) over the unchanged card — the app's
    /// finger-down moment. The instant the intent publishes
    /// opening, the press look comes off exactly like the app
    /// releasing the press style, and the sustained opening card
    /// (tint 0.45, 3pt ring, scale 1, spinner, 开门中…) shows
    /// uncovered until success/failure replaces it. Build29 held
    /// the press look over the whole opening, burying the spinner
    /// and status under the flood. The entry state always wins
    /// for the card state itself: success is never overwritten by
    /// a repeat tap (the beginOpen cooldown rejects the
    /// duplicate) and a repeat tap while opening flips off but
    /// the entry still says opening, so the card stays opening.
    /// Opening and success never show the press look, so a repeat
    /// tap in those states changes nothing on screen (禁止再按).
    private func isPressed(isOn: Bool, entryState: GateCardState) -> Bool {
        isOn && (entryState == .idle || entryState == .failure)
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

/// Toggle style that draws the gate card for the Toggle's flipped
/// position (task 752). The system pre-renders both positions and
/// swaps instantly on tap, before OpenGateToggleIntent runs, so the
/// on position showing the app's press-down look is the immediate
/// press feedback. The Toggle's own label is not drawn, the card
/// is the label, same layout and tokens as before; accessibility
/// is set on the Toggle.
private struct GateToggleStyle<Content: View>: ToggleStyle {
    let content: (Bool) -> Content

    func makeBody(configuration: Configuration) -> some View {
        content(configuration.isOn)
    }
}
