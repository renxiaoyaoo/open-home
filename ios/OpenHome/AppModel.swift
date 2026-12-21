import Foundation
import Observation

@MainActor
@Observable
final class AppModel {
    enum CenterState: Equatable {
        case disconnected
        case validating
        case connected(CenterSession)
        case unavailable(String)
        case revoked
    }
    enum Module: String, CaseIterable, Identifiable {
        case gate = "OpenGate"
        case living = "OpenLiving"
        case lock = "OpenLock"
        case auto = "OpenAuto"

        var id: Self { self }
        var subtitle: String {
            switch self {
            case .gate: "门禁"
            case .living: "智能家电"
            case .lock: "智能门锁"
            case .auto: "车辆"
            }
        }
        var tabTitle: String {
            switch self {
            case .gate: "门禁"
            case .living: "家电"
            case .lock: "门锁"
            case .auto: "车辆"
            }
        }
        var symbol: String {
            switch self {
            case .gate: "door.left.hand.open"
            case .living: "washer"
            case .lock: "lock.shield"
            case .auto: "car.side"
            }
        }
        var providerID: ProviderID { switch self { case .gate: .gate; case .living: .living; case .lock: .lock; case .auto: .auto } }
    }

    var selectedModule: Module = .gate { didSet { UserDefaults.standard.set(selectedModule.rawValue, forKey: "openhome.selected-module") } }
    var connection: ConnectionConfiguration? {
        didSet {
            if oldValue?.enabledProviders.contains(.living) == true && connection?.enabledProviders.contains(.living) != true { stopDryerActivity() }
            if oldValue?.enabledProviders.contains(.auto) == true && connection?.enabledProviders.contains(.auto) != true { stopVehicleActivity() }
            if connection?.mode != oldValue?.mode || connection?.centerURL != oldValue?.centerURL || connection?.deviceCredentialID != oldValue?.deviceCredentialID {
                stopDryerActivity()
                stopVehicleActivity()
                liveStatusSession = nil
                ModuleSessionState.reset()
                sessionRevision += 1
            }
        }
    }
    var centerState: CenterState = .disconnected
    @ObservationIgnored private var dryerSession: (revision: Int, model: DryerViewModel)?
    @ObservationIgnored private var vehicleSession: (revision: Int, model: VehicleViewModel)?
    // One LiveStatusManager per session, shared by dryer+vehicle: it owns
    // the push-to-start token and activityUpdates observation, which must
    // not be duplicated per module.
    @ObservationIgnored private var liveStatusSession: (revision: Int, credentialID: String?, manager: LiveStatusManager)?
    var sessionRevision = 0
    let directProviders: DirectProviderRegistry

    var enabledModules: [Module] {
        guard let enabled = connection?.enabledProviders else { return [] }
        return Module.allCases.filter { enabled.contains($0.providerID) }
    }

    var availableModules: [Module] {
        guard let connection else { return [] }
        switch connection.mode {
        case .center: return Module.allCases
        case .direct: return Module.allCases.filter { directProviders.installed.contains($0.providerID) }
        }
    }

    init(connectionStore: ConnectionStore = ConnectionStore(), directProviders: DirectProviderRegistry = .unconfigured) {
        connection = connectionStore.load()
        self.directProviders = directProviders
        if connection?.mode == .center { centerState = .validating }
        let saved = UserDefaults.standard.string(forKey: "openhome.selected-module").flatMap(Module.init(rawValue:))
        if let preferred = saved, connection?.enabledProviders.contains(preferred.providerID) == true { selectedModule = preferred }
        else if let first = Module.allCases.first(where: { connection?.enabledProviders.contains($0.providerID) == true }) { selectedModule = first }
    }

    func setModule(_ module: Module, enabled: Bool, connectionStore: ConnectionStore = ConnectionStore()) throws {
        guard let current = connection, availableModules.contains(module) else { return }
        var providers = current.enabledProviders
        if enabled { providers.insert(module.providerID) } else { providers.remove(module.providerID) }
        let updated = ConnectionConfiguration(mode: current.mode, centerURL: current.centerURL, deviceCredentialID: current.deviceCredentialID, enabledProviders: providers)
        try connectionStore.save(updated)
        connection = updated
        if enabled { selectedModule = module }
        else if selectedModule == module, let first = enabledModules.first { selectedModule = first }
    }

    func disconnect(connectionStore: ConnectionStore = ConnectionStore()) {
        liveStatusSession = nil
        connectionStore.clear()
        connection = nil
        centerState = .disconnected
    }

    func disconnectCenter(connectionStore: ConnectionStore = ConnectionStore()) async {
        if let registrar = providerFactory(connectionStore: connectionStore)?.liveActivityRegistrar() {
            await registrar.removePushToStart()
        }
        if let connection, connection.mode == .center, let baseURL = connection.centerURL {
            try? await APIClient(baseURL: baseURL, credential: { try connectionStore.centerToken() }).revokeCenterSession()
        }
        disconnect(connectionStore: connectionStore)
    }

    func validateCenter(deviceName: String? = nil, connectionStore: ConnectionStore = ConnectionStore()) async {
        guard let connection, connection.mode == .center, let baseURL = connection.centerURL else {
            centerState = .disconnected
            return
        }
        centerState = .validating
        let client = APIClient(baseURL: baseURL, credential: { try connectionStore.centerToken() })
        do {
            let trimmed = deviceName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            // Backlog #7 (launch speed): the device name rarely changes, so
            // only PATCH it when it differs from the last value the center
            // accepted. This drops one serial request from every launch
            // after the first; a failed PATCH is retried next launch.
            let nameKey = "openhome.center-device-name.\(connection.deviceCredentialID ?? "")"
            if !trimmed.isEmpty, UserDefaults.standard.string(forKey: nameKey) != trimmed {
                do {
                    try await client.updateCenterDeviceName(trimmed)
                    UserDefaults.standard.set(trimmed, forKey: nameKey)
                } catch {}
            }
            centerState = .connected(try await client.centerSession())
        } catch APIError.unauthorized {
            centerState = .revoked
        } catch {
            centerState = .unavailable(error.localizedDescription)
        }
    }

    func discardModuleCache(_ provider: ProviderID, blockReload: Bool = true) {
        if provider == .living { stopDryerActivity() }
        if provider == .auto { stopVehicleActivity() }
        if blockReload { ModuleSessionState.block(provider) } else { ModuleSessionState.invalidate() }
        sessionRevision += 1
    }

    func restoreModule(_ provider: ProviderID) {
        ModuleSessionState.unblock(provider)
        sessionRevision += 1
    }

    func signOutSelectedDirectProvider(sessionStore: DirectSessionStore = DirectSessionStore()) throws {
        try sessionStore.remove(provider: selectedModule.providerID)
        discardModuleCache(selectedModule.providerID)
    }

    func dryerViewModel() -> DryerViewModel? {
        guard enabledModules.contains(.living), !ModuleSessionState.isBlocked(.living) else { return nil }
        if let dryerSession, dryerSession.revision == sessionRevision { return dryerSession.model }
        guard let factory = providerFactory(), let provider = try? factory.dryerProvider() else { return nil }
        let value = DryerViewModel(provider: provider, liveStatus: sharedLiveStatus())
        dryerSession = (sessionRevision, value)
        return value
    }

    private func stopDryerActivity() {
        let previous = dryerSession?.model
        dryerSession = nil
        Task { await previous?.endLiveActivity() }
    }

    // Shared like the dryer model so RootView can poll vehicle status from
    // any tab: Live Activity scope is dryer + vehicle only (Ren 2026-12-22),
    // and the vehicle island must start when the car starts, not only while
    // the vehicle tab happens to be in front.
    func vehicleViewModel() -> VehicleViewModel? {
        guard enabledModules.contains(.auto), !ModuleSessionState.isBlocked(.auto) else { return nil }
        if let vehicleSession, vehicleSession.revision == sessionRevision { return vehicleSession.model }
        guard let factory = providerFactory(), let provider = try? factory.vehicleProvider() else { return nil }
        let value = VehicleViewModel(provider: provider, liveStatus: sharedLiveStatus())
        vehicleSession = (sessionRevision, value)
        return value
    }

    private func stopVehicleActivity() {
        let previous = vehicleSession?.model
        vehicleSession = nil
        Task { await previous?.endLiveActivity() }
    }

    func sharedLiveStatus() -> LiveStatusManager {
        if let liveStatusSession, liveStatusSession.revision == sessionRevision, liveStatusSession.credentialID == connection?.deviceCredentialID {
            return liveStatusSession.manager
        }
        let manager = LiveStatusManager(registrar: providerFactory()?.liveActivityRegistrar())
        liveStatusSession = (sessionRevision, connection?.deviceCredentialID, manager)
        return manager
    }

    func providerFactory(connectionStore: ConnectionStore = ConnectionStore()) -> (any ProviderFactory)? {
        guard let connection else { return nil }
        switch connection.mode {
        case .center:
            guard let baseURL = connection.centerURL else { return nil }
            return RemoteProviderFactory(baseURL: baseURL, credential: { try connectionStore.centerToken() })
        case .direct:
            return DirectProviderFactory(registry: directProviders)
        }
    }
}

enum ModuleSessionState {
    private(set) static var revision = 0
    private static var blocked: Set<ProviderID> = []
    static func isBlocked(_ provider: ProviderID) -> Bool { blocked.contains(provider) }
    static func block(_ provider: ProviderID) { blocked.insert(provider); invalidate() }
    static func unblock(_ provider: ProviderID) { blocked.remove(provider) }
    static func invalidate() { revision += 1 }
    static func reset() { blocked.removeAll(); invalidate() }
}
