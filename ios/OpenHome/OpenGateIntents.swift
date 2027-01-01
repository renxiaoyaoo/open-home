import AppIntents
import Foundation

struct OpenGateOptionsProvider: DynamicOptionsProvider {
    func results() async throws -> IntentItemCollection<String> {
        let resources = try await OpenHomeIntentEnvironment.gateProvider().resources()
        GateWidgetStore.saveGates(resources)
        // Favourites in app order, matching the widget (703 slice D).
        let items = resources
            .filter(\.selected)
            .map { gate in
                IntentItem(
                    gate.id,
                    title: LocalizedStringResource(stringLiteral: gate.name),
                    subtitle: gate.communityName.map(LocalizedStringResource.init(stringLiteral:))
                )
            }
        return IntentItemCollection(sections: [IntentItemSection(items: items)])
    }
}

struct OpenGateIntent: AppIntent {
    static let title: LocalizedStringResource = "打开门禁"
    static let description = IntentDescription("使用当前 OpenHome 中心连接打开指定门禁。")
#if DEBUG
    static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed
#else
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
#endif
    static let openAppWhenRun = false

    @Parameter(title: "门禁", optionsProvider: OpenGateOptionsProvider()) var gateID: String

    init() {}
    init(gateID: String) { self.gateID = gateID }

    func perform() async throws -> some IntentResult {
        .result(dialog: IntentDialog(stringLiteral: try await Self.open(gateID: gateID)))
    }

    /// Shared open flow for the shortcut intent above and the widget
    /// Toggle intent below (task 752): identical guard, feedback and
    /// outcome publishing, only the entry differs. Returns the dialog
    /// text to show.
    static func open(gateID: String) async throws -> String {
        // Duplicate-tap guard (task 482): a repeat tap inside the
        // cooldown returns without calling the provider again.
        guard GateWidgetStore.beginOpen(gateID: gateID) else {
            await OpenHomeUnlockFeedback.rejected()
            // Task 752: never reject silently. Re-publish the current
            // state so the card visibly stays opening/success instead
            // of flipping back to idle with no explanation (build 27
            // Ren: 点了变黄然后就恢复了，门也好像没开).
            if let outcome = GateWidgetStore.loadOutcome(), outcome.gateID == gateID {
                GateWidgetStore.saveOutcome(gateID: gateID, status: outcome.status)
            } else {
                GateWidgetStore.saveOutcome(gateID: gateID, status: .opening)
            }
            GateWidgetStore.saveIntentLog("open rejected by cooldown gate=\(gateID)")
            let name = GateWidgetStore.gate(id: gateID)?.name ?? "门禁"
            return "已在打开\(name)，请勿重复点按"
        }
        GateWidgetStore.saveIntentLog("open begin gate=\(gateID)")
        // Same feedback as the app (task 703 slice B): beginOpen has
        // already published the opening card state; haptics/sound go
        // through the shared implementation. The system may suppress
        // them in the extension — Ren verifies on device.
        await OpenHomeUnlockFeedback.began()
        let idempotencyKey = GateWidgetStore.idempotencyKey(for: gateID)
        do {
            let provider = try OpenHomeIntentEnvironment.gateProvider()
            // Fast path: one request using the handle cached in the App
            // Group by the app. Fall back to a fresh list only when the
            // cached handle is gone server-side (404).
            if let cached = GateWidgetStore.gate(id: gateID) {
                do {
                    let result = try await provider.open(resourceHandle: cached.handle, idempotencyKey: idempotencyKey)
                    guard result.ok else { throw OpenHomeIntentError.openFailed(result.message) }
                    await OpenHomeUnlockFeedback.succeeded()
                    GateWidgetStore.saveOutcome(gateID: gateID, status: .success)
                    return "已开门：\(cached.name)"
                } catch let error as APIError {
                    guard case .server(let status, _) = error, status == 404 else { throw error }
                }
            }
            let resources = try await provider.resources()
            GateWidgetStore.saveGates(resources)
            guard let gate = resources.first(where: { $0.id == gateID }) else { throw OpenHomeIntentError.gateUnavailable }
            let result = try await provider.open(resourceHandle: gate.handle, idempotencyKey: idempotencyKey)
            guard result.ok else { throw OpenHomeIntentError.openFailed(result.message) }
            await OpenHomeUnlockFeedback.succeeded()
            GateWidgetStore.saveOutcome(gateID: gateID, status: .success)
            return "已开门：\(gate.name)"
        } catch {
            await OpenHomeUnlockFeedback.failed()
            GateWidgetStore.saveOutcome(gateID: gateID, status: .failure)
            GateWidgetStore.saveIntentLog("open failed gate=\(gateID) error=\(error.localizedDescription)")
            throw error
        }
    }
}

/// Widget gate Toggle intent (task 752, Ren: 小组件门禁的按压反馈基本
/// 没有，效果要跟 App 对齐). Route 1 of the alignment design: the
/// widget gate card is a Toggle, so the system flips it the instant
/// it is tapped — before this intent runs — and the flipped state
/// renders the existing opening card (see GateToggleStyle in
/// OpenGateWidget.swift). That is the press feedback; opening /
/// success / failure looks, colours and durations are unchanged.
/// Flipping on runs the exact same open flow as OpenGateIntent.
/// Flipping off while an open is in flight (or just succeeded) is
/// ignored: that open and its duplicate-tap guard own the state,
/// nothing is cancelled. A flip-off with no in-flight outcome is
/// treated as an open tap (build 28, task 752): build 27 dropped
/// such a tap silently — card flashed the press look, restored,
/// door never opened.
struct OpenGateToggleIntent: SetValueIntent {
    static let title: LocalizedStringResource = "打开门禁"
    static let description = IntentDescription("点按小组件门禁卡片打开指定门禁，按下即显示开门中。")
#if DEBUG
    static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed
#else
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
#endif
    static let openAppWhenRun = false
    // Widget-only entry; the gate is fixed by the card tapped, so
    // there is nothing meaningful to pick in Shortcuts.
    static var isDiscoverable: Bool = false

    @Parameter(title: "开门中") var value: Bool
    @Parameter(title: "门禁") var gateID: String

    init() { value = false; gateID = "" }
    init(gateID: String) { value = false; self.gateID = gateID }

    func perform() async throws -> some IntentResult {
        GateWidgetStore.saveIntentLog("toggle perform value=\(value) gate=\(gateID)")
        if !value {
            // Flip-off is only a repeat tap while a previous open is
            // still in flight or has just succeeded: ignore it, the
            // in-flight open owns the state (禁止再按). With no such
            // outcome the tap came from idle and the system delivered
            // value=false anyway — build 27 silently restored the
            // card and never opened (Ren 2027-01-01). Treat that as
            // the open tap it was instead of dropping it.
            if let outcome = GateWidgetStore.loadOutcome(), outcome.gateID == gateID,
               outcome.status != .failure,
               Date().timeIntervalSince(outcome.date) < 30 {
                GateWidgetStore.saveIntentLog("toggle flip-off ignored status=\(outcome.status.rawValue)")
                let name = GateWidgetStore.gate(id: gateID)?.name ?? "门禁"
                return .result(dialog: IntentDialog(stringLiteral: "已在打开\(name)，请勿重复点按"))
            }
            GateWidgetStore.saveIntentLog("toggle flip-off with no in-flight open; treating as open tap")
        }
        do {
            let text = try await OpenGateIntent.open(gateID: gateID)
            GateWidgetStore.saveIntentLog("toggle open ok: \(text)")
            return .result(dialog: IntentDialog(stringLiteral: text))
        } catch {
            // open() has already published the failure card state;
            // return the failure as a dialog instead of throwing so
            // the tap never ends in a silent restore.
            GateWidgetStore.saveIntentLog("toggle open failed: \(error.localizedDescription)")
            return .result(dialog: IntentDialog(stringLiteral: "开门失败：\(error.localizedDescription)"))
        }
    }
}

#if !OPENHOME_WIDGET_EXTENSION
struct OpenHomeShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: OpenGateIntent(),
            phrases: ["使用 \(.applicationName) 开门"],
            shortTitle: "打开门禁",
            systemImageName: "lock.open"
        )
    }
}
#endif

enum OpenHomeIntentEnvironment {
    static func gateProvider() throws -> any GateProvider {
        let store = ConnectionStore()
        guard let connection = store.load() else { throw OpenHomeIntentError.missingConnection }
        guard connection.mode == .center else { throw OpenHomeIntentError.centerRequired }
        guard connection.enabledProviders.contains(.gate) else { throw OpenHomeIntentError.gateDisabled }
        guard let baseURL = connection.centerURL else { throw OpenHomeIntentError.centerRequired }
        return RemoteGateProvider(client: APIClient(baseURL: baseURL, credential: { try store.centerToken() }))
    }
}

private enum OpenHomeIntentError: LocalizedError {
    case missingConnection, centerRequired, gateDisabled, gateUnavailable, openFailed(String)

    var errorDescription: String? {
        switch self {
        case .missingConnection: "快捷指令无法读取 OpenHome 连接配置"
        case .centerRequired: "请先在 OpenHome 中连接中心"
        case .gateDisabled: "请先在 OpenHome 中启用门禁模块"
        case .gateUnavailable: "该门禁当前不可用，请重新选择"
        case .openFailed(let message): message
        }
    }
}
