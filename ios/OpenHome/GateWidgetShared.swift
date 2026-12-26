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
        return "build=\(flavour) appGroupContainer=\(container != nil ? "ok" : "nil") keychainGates=\(keychainGates ? "ok" : "nil") cachedGates=\(loadGates().count)"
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
    // background (contrast 4.8:1 on #FFF6DE; pure #F6D064 is
    // 1.4:1), and the pure brand yellow in dark mode (12.4:1 on
    // #171410). Ink on brand yellow is 10.5:1.
    static let openHomeBrandYellow = Color(red: 0.965, green: 0.816, blue: 0.392) // #F6D064
    static let openHomeInk = Color(red: 0.141, green: 0.137, blue: 0.141) // #242324
    static let openHomeBackground = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.090, green: 0.078, blue: 0.063, alpha: 1) // #171410
            : UIColor(red: 1.000, green: 0.965, blue: 0.871, alpha: 1) // #FFF6DE
    })
    static let openHomeSurface = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.149, green: 0.129, blue: 0.102, alpha: 1) // #26211A
            : UIColor(red: 1.000, green: 0.992, blue: 0.965, alpha: 1) // #FFFDF6
    })
    static let openHomeAccent = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.965, green: 0.816, blue: 0.392, alpha: 1) // #F6D064
            : UIColor(red: 0.561, green: 0.400, blue: 0.000, alpha: 1) // #8F6600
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

/// 04 OH brand mark: icon-yellow rounded square with ink OH
/// monogram, matching the app icon. Shared with the widget (703 D).
struct OpenHomeBrandMark: View {
    var size: CGFloat = 28
    var body: some View {
        Text("OH")
            .font(.system(size: size * 0.42, weight: .bold, design: .rounded))
            .foregroundStyle(Color.openHomeInk)
            .frame(width: size, height: size)
            .background(Color.openHomeBrandYellow,
                        in: RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// Brand header for the top-leading toolbar slot (703 slice C/D).
struct OpenHomeBrandHeader: View {
    var markSize: CGFloat = 28
    var body: some View {
        HStack(spacing: 8) {
            OpenHomeBrandMark(size: markSize)
            Text("OpenHome").font(OpenHomeStyle.brandTitleFont)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("OpenHome")
    }
}

/// Visual state of one gate card, identical in app and widget:
/// idle -> opening （开门中…) -> success （已开门） / failure （未成功）.
enum GateCardState: Equatable {
    case idle, opening, success, failure

    static let cornerRadius: CGFloat = 20

    var color: Color {
        switch self {
        case .idle, .opening: .openHomeAccent
        case .success: .green
        case .failure: .red
        }
    }

    /// Whole-card / medallion fill colour: pure icon yellow for
    /// idle/opening (the foreground `color` is deepened for text
    /// contrast), semantic green/red for success/failure.
    var tintColor: Color {
        switch self {
        case .idle, .opening: .openHomeBrandYellow
        case .success: .green
        case .failure: .red
        }
    }

    /// Whole-card tint strength; opening is the strongest so a tap is
    /// unmistakable even before the request returns.
    var tintOpacity: Double {
        switch self {
        case .idle: 0
        case .opening: 0.28
        case .success, .failure: 0.20
        }
    }

    /// Lock medallion fill: light base at idle, one shade deeper in
    /// every active state — opening stays light, never dark
    /// (Ren 2026-12-26: 开门中保持浅底，medallion 深一档).
    var medallionOpacity: Double {
        self == .idle ? 0.45 : 0.65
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
/// the widget intent: light impact when the open starts, success
/// notification + unlock-click.wav only after a confirmed open,
/// error notification on failure. In the widget extension the system
/// may suppress haptics/audio; the card state above is the visual
/// fallback and Ren verifies sound/vibration on device (task 703).
@MainActor
enum OpenHomeUnlockFeedback {
    private static var player: AVAudioPlayer?
    private static var completion: Task<Void, Never>?
    static func began() { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
    static func succeeded() {
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        completion?.cancel()
        player?.stop()
        do {
            guard let url = Bundle.main.url(forResource: "unlock-click", withExtension: "wav") else { return }
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: .mixWithOthers)
            try session.setActive(true)
            let sound = try AVAudioPlayer(contentsOf: url)
            player = sound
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
    private static func releaseAudio() {
        player = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
    static func failed() { UINotificationFeedbackGenerator().notificationOccurred(.error) }
}
