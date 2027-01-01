import AVFoundation
import Foundation
import SwiftUI
import UIKit
import WidgetKit

/// Data shared between the app and the widget extension through the App
/// Group container (Full builds). Only resource identifiers and display
/// names live here; the center token stays in the shared Keychain and
/// passwords are never written to UserDefaults.
struct GateWidgetGate: Codable, Identifiable, Equatable, Sendable {
    let id: String
    let handle: String
    let name: String
    let communityName: String?
}

struct GateWidgetOutcome: Codable, Equatable, Sendable {
    enum Status: String, Codable, Sendable { case opening, success, failure }
    let gateID: String
    let status: Status
    let date: Date
}

enum GateWidgetStore {
    static let widgetKind = "OpenGateWidget"
    private static let gatesKey = "gateWidget.gates.v1"
    private static let outcomeKey = "gateWidget.outcome.v1"
    private static let attemptPrefix = "gateWidget.attempt.v1."
    private static let intentLogKey = "gateWidget.intentLog.v1"

    // Full: App Group suite. Free: .standard only (an unentitled suite
    // would be a per-process container the widget cannot see); the
    // shared Keychain access group below is the Free sharing channel
    // for gates/outcome/attempts (task 431: Free+App Group signed
    // build failed provisioning via the fixed entry, rc=65).
    private static var defaults: UserDefaults {
#if OPENHOME_FULL_CAPABILITIES
        UserDefaults(suiteName: "group.org.openhome.app") ?? .standard
#else
        .standard
#endif
    }

    private static let keychain = KeychainStore()

    private static func store(_ data: Data, forKey key: String) {
        try? keychain.save(data, account: key)
        defaults.set(data, forKey: key)
    }

    private static func storedData(forKey key: String) -> Data? {
        if let data = try? keychain.read(account: key) { return data }
        return defaults.data(forKey: key)
    }

    static func saveGates(_ resources: [GateResource], reloadTimeline: Bool = true) {
        // Favourites only, in the app's own order (703 slice D, Ren
        // 2026-12-26 v3 final): the widget shows the 1st favourite
        // (small) / first 3 (medium, large) exactly as ordered in
        // the app, and with no favourites it shows the empty state
        // guiding to favourite — never a fallback to unfavourited
        // gates (supersedes the task 431 fallback).
        let gates = resources.filter(\.selected)
            .map { GateWidgetGate(id: $0.id, handle: $0.handle, name: $0.name, communityName: $0.communityName) }
        // Always store, even when unchanged (task 538): in Free
        // builds loadGates() here can hit the app-only defaults
        // fallback while the shared-keychain copy the widget reads
        // is missing, and skipping the write left the widget empty.
        if let data = try? JSONEncoder().encode(gates) {
            store(data, forKey: gatesKey)
        }
        // Always reload, even when the cached value is unchanged: the
        // widget timeline may have been generated while the cache was
        // still empty, and skipping the reload left it stuck on the
        // empty state until manually removed and re-added (task 431).
        // The widget's own timeline fetch passes reloadTimeline: false
        // because it is already producing the fresh entry.
        if reloadTimeline {
            WidgetCenter.shared.reloadTimelines(ofKind: widgetKind)
        }
    }

    /// Wake every widget timeline so a widget added (or left showing a
    /// stale empty state) re-reads the shared cache. Called when the app
    /// comes to the foreground, before the self-heal fetch below.
    static func reloadAllTimelines() {
        WidgetCenter.shared.reloadAllTimelines()
    }

    static func loadGates() -> [GateWidgetGate] {
        guard let data = storedData(forKey: gatesKey),
              let gates = try? JSONDecoder().decode([GateWidgetGate].self, from: data) else { return [] }
        return gates
    }

    static func gate(id: String) -> GateWidgetGate? {
        loadGates().first { $0.id == id }
    }

    static func saveOutcome(gateID: String, status: GateWidgetOutcome.Status) {
        let outcome = GateWidgetOutcome(gateID: gateID, status: status, date: Date())
        if let data = try? JSONEncoder().encode(outcome) {
            store(data, forKey: outcomeKey)
        }
        WidgetCenter.shared.reloadTimelines(ofKind: widgetKind)
    }

    static func loadOutcome() -> GateWidgetOutcome? {
        guard let data = storedData(forKey: outcomeKey) else { return nil }
        return try? JSONDecoder().decode(GateWidgetOutcome.self, from: data)
    }

    private struct Attempt: Codable { let key: String; let date: Date }

    private static func loadAttempt(for gateID: String) -> Attempt? {
        guard let data = storedData(forKey: attemptPrefix + gateID) else { return nil }
        return try? JSONDecoder().decode(Attempt.self, from: data)
    }

    /// Duplicate-tap guard (task 482, Ren: 好像没有防止多次点击).
    /// Claims the open slot for a gate: returns false when the same
    /// gate was already claimed within the cooldown and that attempt
    /// has not since failed, so repeat taps never reach the provider
    /// at all (the idempotency key below only deduped server-side).
    /// A failed outcome releases the slot immediately for a retry; a
    /// successful one keeps it for the cooldown. Shared through the
    /// keychain, so widget taps and app taps guard each other too.
    static let openCooldown: TimeInterval = 6
    static func beginOpen(gateID: String) -> Bool {
        if let attempt = loadAttempt(for: gateID),
           Date().timeIntervalSince(attempt.date) < openCooldown {
            if let outcome = loadOutcome(), outcome.gateID == gateID,
               outcome.status == .failure, outcome.date >= attempt.date {
                // Previous attempt already failed: allow the retry.
            } else {
                return false
            }
        }
        let attempt = Attempt(key: UUID().uuidString, date: Date())
        if let data = try? JSONEncoder().encode(attempt) {
            store(data, forKey: attemptPrefix + gateID)
        }
        // Strong tap feedback (task 703 slice B): publish the opening
        // state immediately so the widget card recolors with 开门中…
        // while the request is in flight, instead of only changing
        // after success/failure. App taps publish it too, so both
        // surfaces always show the same state.
        saveOutcome(gateID: gateID, status: .opening)
        return true
    }

    /// Reuse the claimed attempt's idempotency key (10 second window)
    /// so the server also deduplicates accidental doubles.
    static func idempotencyKey(for gateID: String) -> String {
        if let attempt = loadAttempt(for: gateID),
           Date().timeIntervalSince(attempt.date) < 10 {
            return attempt.key
        }
        let attempt = Attempt(key: UUID().uuidString, date: Date())
        if let data = try? JSONEncoder().encode(attempt) {
            store(data, forKey: attemptPrefix + gateID)
        }
        return attempt.key
    }

    /// Task 752 diagnostic: last widget-intent events (perform entry,
    /// flip-off handling, cooldown rejection, open result), newest
    /// last, capped at 8 lines. Shared through the keychain so the
    /// app self-test report (diagnostic() below) shows what the
    /// widget intent actually did on the last tap — build 27's
    /// "pressed yellow, then silently restored, door did not open"
    /// left no evidence of whether perform ran at all.
    static func saveIntentLog(_ message: String) {
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(message)"
        var lines = loadIntentLog()?.split(separator: "\n").map(String.init) ?? []
        lines.append(line)
        let text = lines.suffix(8).joined(separator: "\n")
        store(Data(text.utf8), forKey: intentLogKey)
    }

    static func loadIntentLog() -> String? {
        guard let data = storedData(forKey: intentLogKey) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Task 431 diagnostic: build flavour, is the App Group container
    /// reachable (Free now carries the entitlement too), and how many
    /// gates are in the shared cache right now?
    static func diagnostic() -> String {
#if OPENHOME_FULL_CAPABILITIES
        let flavour = "Full"
#else
        let flavour = "Free"
#endif
        let container = FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: "group.org.openhome.app")
        let keychainGates = (try? keychain.read(account: gatesKey)) != nil
        return "build=\(flavour) appGroupContainer=\(container != nil ? "ok" : "nil") keychainGates=\(keychainGates ? "ok" : "nil") cachedGates=\(loadGates().count) lastIntent=[\(loadIntentLog() ?? "none")]"
    }

    static func clear() {
        try? keychain.delete(account: gatesKey)
        try? keychain.delete(account: outcomeKey)
        defaults.removeObject(forKey: gatesKey)
        defaults.removeObject(forKey: outcomeKey)
        WidgetCenter.shared.reloadTimelines(ofKind: widgetKind)
    }
}

// MARK: - Shared gate tokens, card state and unlock feedback (task 703 slice B)
//
// One definition compiled into both the app and the widget extension,
// so the app gate card and the widget gate card cannot drift apart in
// accent/state colors, corner radius, haptics or sound (Ren
// 2026-12-26: 门禁的反馈在小组件和app里应该尽量保持一致).

extension Color {
    // Task 710 slice A (Ren 2026-12-27: 主题色应该是图标的黄色,
    // 现在灰不拉几, app 和小组件都要): sampled from the app icon
    // asset (Assets.xcassets/AppIcon.appiconset/OpenHome.png,
    // 1024x1024): dominant fill #F6D064, glyph ink #242324.
    // Brand yellow is the fill colour (buttons, medallions, widget
    // base) always paired with ink text like the icon itself; the
    // foreground accent is the same hue deepened to #8F6600 in
    // light mode so small text/icons stay readable on the warm
    // background (contrast 5.1:1 on #FFFDF6; pure #F6D064 is
    // 1.4:1), and the pure brand yellow in dark mode (12.4:1 on
    // #171410). Ink on brand yellow is 10.5:1.
    static let openHomeBrandYellow = Color(red: 0.965, green: 0.816, blue: 0.392) // #F6D064
    static let openHomeInk = Color(red: 0.141, green: 0.137, blue: 0.141) // #242324
    static let openHomeBackground = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.090, green: 0.078, blue: 0.063, alpha: 1) // #171410
            : UIColor(red: 1.000, green: 0.992, blue: 0.965, alpha: 1) // #FFFDF6 (739 A淡奶油, Ren 2026-12-28选定; build24 #FFF6DE太黄)
    })
    static let openHomeSurface = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.149, green: 0.129, blue: 0.102, alpha: 1) // #26211A
            : UIColor(red: 1.000, green: 1.000, blue: 1.000, alpha: 1) // #FFFFFF (739: 背景改#FFFDF6后surface升纯白保卡片层级)
    })
    static let openHomeAccent = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.965, green: 0.816, blue: 0.392, alpha: 1) // #F6D064
            : UIColor(red: 0.561, green: 0.400, blue: 0.000, alpha: 1) // #8F6600
    })
    /// Brand glyph colour (task 710 slice B): the icon's ink on the
    /// light warm background, pure icon yellow on the dark one, so
    /// the bare logo (no background shape) stays visible in both.
    static let openHomeBrandGlyph = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.965, green: 0.816, blue: 0.392, alpha: 1) // #F6D064
            : UIColor(red: 0.141, green: 0.137, blue: 0.141, alpha: 1) // #242324
    })
    /// Success/failure gate-card colours (build24 feedback, Ren
    /// 2026-12-27: 门禁的绿色太深了，开门成功的锁图标根本看不清).
    /// Root cause: the medallion was system green at 0.90 opacity
    /// with the lock glyph in the same green (1.0:1). Now the fill
    /// is a light green and the glyph/status/ring a deep green:
    /// #0F6B34 on #C9F2D4 is 5.4:1 in light mode, #5BD97E on
    /// #1E4630 is 5.9:1 in dark mode. Failure had the same
    /// red-on-red defect and gets the analogous pair (5.0:1 /
    /// 5.9:1).
    static let openHomeSuccessFill = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.118, green: 0.275, blue: 0.188, alpha: 1) // #1E4630
            : UIColor(red: 0.788, green: 0.949, blue: 0.831, alpha: 1) // #C9F2D4
    })
    static let openHomeSuccessForeground = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.357, green: 0.851, blue: 0.494, alpha: 1) // #5BD97E
            : UIColor(red: 0.059, green: 0.420, blue: 0.204, alpha: 1) // #0F6B34
    })
    static let openHomeFailureFill = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.290, green: 0.137, blue: 0.125, alpha: 1) // #4A2320
            : UIColor(red: 0.984, green: 0.851, blue: 0.827, alpha: 1) // #FBD9D3
    })
    static let openHomeFailureForeground = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 1.000, green: 0.541, blue: 0.478, alpha: 1) // #FF8A7A
            : UIColor(red: 0.706, green: 0.137, blue: 0.094, alpha: 1) // #B42318
    })
    /// Filled-control colour: pure icon yellow in both modes.
    static let openHomeAccentFill = openHomeBrandYellow
    /// Text/icon colour on top of openHomeAccentFill (icon ink).
    static let openHomeOnAccent = openHomeInk
}

extension View {
    /// Task 710 slice A: every page (incl. login, loading and
    /// empty states) sits on the same warm background instead of
    /// the system grey / no background some pages had.
    func openHomePageBackground() -> some View {
        frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.openHomeBackground)
    }
    /// Form/List pages: hide the system grouped grey and use the
    /// same page background as the ScrollView pages.
    func openHomeFormBackground() -> some View {
        scrollContentBackground(.hidden)
            .background(Color.openHomeBackground)
    }
    /// Prominent buttons: icon-yellow fill with ink label, like
    /// the app icon, instead of a grey-brown fill with white text.
    func openHomeProminent() -> some View {
        tint(Color.openHomeAccentFill)
            .foregroundStyle(Color.openHomeOnAccent)
    }
}

/// Unified app style tokens (task 703 slice C): every non-gate-card
/// surface (panels, notices, sheets, login, empty/loading states)
/// takes background, corner radius, padding, spacing, title fonts
/// and button shape from here, so pages cannot drift apart again.
/// The gate card itself keeps GateCardState.cornerRadius.
enum OpenHomeStyle {
    static let pagePadding: CGFloat = 16
    static let sectionSpacing: CGFloat = 20
    static let panelSpacing: CGFloat = 12
    static let panelPadding: CGFloat = 16
    static let panelCornerRadius: CGFloat = 16
    static let buttonCornerRadius: CGFloat = 12
    static let thumbnailCornerRadius: CGFloat = 12
    static let pageTitleFont = Font.title2.weight(.bold)
    static let resourceTitleFont = Font.title3.weight(.semibold)
    static let sectionTitleFont = Font.headline
    static let brandTitleFont = Font.headline.weight(.semibold)
}

/// Brand logo (task 710 slice B, Ren 2026-12-27: 左上角应该是
/// logo 和 OpenHome，不要背景圆圈；小组件 logo 是图标上的图案，
/// 而不是只有个 OH): the app icon's own glyph — roof chevron over
/// OH — redrawn as vector paths from the icon asset's measured
/// geometry (glyph bbox 676x610 in the 1024 icon; O ring and H
/// stems 80 units, roof stroke 64), with no background square or
/// circle behind it. `size` is the glyph width; height follows the
/// icon's 610/676 aspect. Shared with the widget (703 D), so both
/// surfaces show the same logo.
struct OpenHomeBrandMark: View {
    var size: CGFloat = 32
    var body: some View {
        let u = size / 676
        ZStack {
            // Roof chevron.
            Path { path in
                path.move(to: CGPoint(x: 40 * u, y: 280 * u))
                path.addLine(to: CGPoint(x: 338 * u, y: 42 * u))
                path.addLine(to: CGPoint(x: 636 * u, y: 280 * u))
            }
            .stroke(Color.openHomeBrandGlyph,
                    style: StrokeStyle(lineWidth: 64 * u, lineCap: .round, lineJoin: .round))
            // O: ring centred (206, 450), outer diameter 320.
            Circle()
                .stroke(Color.openHomeBrandGlyph, lineWidth: 80 * u)
                .frame(width: 240 * u, height: 240 * u)
                .position(x: 206 * u, y: 450 * u)
            // H: two 80-wide stems and the crossbar.
            Path { path in
                path.addRect(CGRect(x: 374 * u, y: 286 * u, width: 80 * u, height: 324 * u))
                path.addRect(CGRect(x: 550 * u, y: 286 * u, width: 80 * u, height: 324 * u))
                path.addRect(CGRect(x: 374 * u, y: 414 * u, width: 256 * u, height: 80 * u))
            }
            .fill(Color.openHomeBrandGlyph)
        }
        .frame(width: size, height: size * 610 / 676)
        .accessibilityHidden(true)
    }
}

/// Brand header for the top-leading toolbar slot (703 slice C/D).
struct OpenHomeBrandHeader: View {
    var markSize: CGFloat = 32
    var body: some View {
        HStack(spacing: 8) {
            OpenHomeBrandMark(size: markSize)
            // Build24 feedback (Ren 2026-12-27: app左上角logo后的
            // openhome只剩一点点): the toolbar leading slot was
            // compressing the brand text. Never truncate it: one
            // line, fixed intrinsic width, layout priority over the
            // (empty) principal title.
            Text("OpenHome")
                .font(OpenHomeStyle.brandTitleFont)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
        .fixedSize(horizontal: true, vertical: false)
        .layoutPriority(1)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("OpenHome")
    }
}

/// Visual state of one gate card, identical in app and widget:
/// idle -> opening （开门中…) -> success （已开门） / failure （未成功）.
enum GateCardState: Equatable {
    case idle, opening, success, failure

    static let cornerRadius: CGFloat = 20

    /// Foreground colour for status text, ring and check/x icon:
    /// deep green/red in the terminal states so they read on the
    /// light fills below (build24 feedback).
    var color: Color {
        switch self {
        case .idle, .opening: .openHomeAccent
        case .success: .openHomeSuccessForeground
        case .failure: .openHomeFailureForeground
        }
    }

    /// Whole-card / medallion fill colour: pure icon yellow for
    /// idle/opening (the foreground `color` is deepened for text
    /// contrast), light green/red for success/failure (was system
    /// green/red, too deep — Ren build24 feedback).
    var tintColor: Color {
        switch self {
        case .idle, .opening: .openHomeBrandYellow
        case .success: .openHomeSuccessFill
        case .failure: .openHomeFailureFill
        }
    }

    /// Lock medallion fill, opacity applied: brand yellow at
    /// medallionOpacity for idle/opening, the full light
    /// success/failure fill in terminal states.
    var medallionColor: Color {
        switch self {
        case .idle, .opening: Color.openHomeBrandYellow.opacity(medallionOpacity)
        case .success, .failure: tintColor
        }
    }

    /// Lock glyph colour: always contrasts with medallionColor
    /// (deep accent on yellow, deep green/red on the light fills).
    var iconColor: Color { color }

    /// Whole-card tint strength; opening is the strongest so a tap is
    /// unmistakable even before the request returns. Raised in task
    /// 710 slice D (Ren: feedback 有的没生效、还是太弱): the widget
    /// has no press style (.plain only), so this state flood plus
    /// the 3pt ring is its instant tap feedback.
    var tintOpacity: Double {
        switch self {
        case .idle: 0
        case .opening: 0.45
        // Light fills need more strength than the old deep
        // green/red to read as a state flood (build24 feedback).
        case .success, .failure: 0.65
        }
    }

    /// Lock medallion fill: light base at idle, one shade deeper in
    /// every active state — opening stays light, never dark
    /// (Ren 2026-12-26: 开门中保持浅底，medallion 深一档).
    var medallionOpacity: Double {
        self == .idle ? 0.45 : 0.90
    }

    var symbol: String {
        self == .success ? "lock.open.fill" : "lock.fill"
    }

    var statusText: String? {
        switch self {
        case .idle: nil
        case .opening: "开门中…"
        case .success: "已开门"
        case .failure: "未成功，点按重试"
        }
    }
}

/// Haptic + sound feedback for opening a gate, shared by the app and
/// the widget intent (strengthened task 710 slice D, Ren: 按压反馈、
/// 音效、震动有的并没有生效，并且还是太弱). Audit findings fixed
/// here: began() was a bare .light impact from a fresh generator
/// (weak, unprepared); the latch player was only created after the
/// confirmed open, so decode/session setup ate its attack; repeat
/// taps inside the cooldown got no haptic at all. Now: generators
/// are retained and prepared, began is a full-intensity medium
/// impact, the player is preloaded at began/prepare and played at
/// volume 1.0 on the .playback session (ignores the silent switch,
/// mixes with other audio), failure adds a heavy impact under the
/// error notification, and a rejected repeat tap warns. The wav
/// itself is already ~0.95 peak / 0.5s and ships in BOTH the app
/// and extension Resources (pbxproj A80000000000000000000001 /
/// A00200000000000000000013), so Bundle.main resolves it in either
/// process. In the widget extension the system may still suppress
/// haptics/audio; the strengthened card state above is the visual
/// fallback and Ren verifies sound/vibration on device.
@MainActor
enum OpenHomeUnlockFeedback {
    private static let impact = UIImpactFeedbackGenerator(style: .medium)
    private static let heavy = UIImpactFeedbackGenerator(style: .heavy)
    private static let notification = UINotificationFeedbackGenerator()
    private static var player: AVAudioPlayer?
    private static var completion: Task<Void, Never>?

    /// Prime generators and preload the latch so success feedback is
    /// instant. The app calls this on tap (its press-down haptic
    /// comes from GateCardPressStyle); the widget intent, which has
    /// no press style, calls began() instead.
    static func prepare() {
        impact.prepare()
        heavy.prepare()
        notification.prepare()
        loadPlayer()
    }

    static func began() {
        prepare()
        impact.impactOccurred(intensity: 1)
    }

    /// Repeat tap inside the cooldown: warn instead of silence.
    static func rejected() {
        notification.prepare()
        notification.notificationOccurred(.warning)
    }

    static func succeeded() {
        notification.notificationOccurred(.success)
        completion?.cancel()
        loadPlayer()
        guard let sound = player else { return }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: .mixWithOthers)
            try session.setActive(true)
            sound.volume = 1
            sound.currentTime = 0
            guard sound.play() else { releaseAudio(); return }
            completion = Task {
                do { try await Task.sleep(for: .seconds(sound.duration + 0.1)) } catch { return }
                releaseAudio()
            }
        } catch {
            releaseAudio()
            print("OpenHome: unlock audio unavailable")
        }
    }

    private static func loadPlayer() {
        guard player == nil,
              let url = Bundle.main.url(forResource: "unlock-click", withExtension: "wav"),
              let sound = try? AVAudioPlayer(contentsOf: url) else { return }
        sound.volume = 1
        sound.prepareToPlay()
        player = sound
    }

    private static func releaseAudio() {
        player?.stop()
        player = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    static func failed() {
        notification.notificationOccurred(.error)
        heavy.impactOccurred(intensity: 1)
    }
}
