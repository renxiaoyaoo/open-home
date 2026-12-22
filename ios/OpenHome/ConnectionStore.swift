import Foundation

struct ConnectionStore {
    private let keychain = KeychainStore()
    private let defaults: UserDefaults
    private let configurationKey = "openhome.connection"
    private let tokenAccount = "center.device-token"

    init() {
        // Full: App Group suite. Free: .standard + shared-Keychain
        // mirror of the config (task 431). Legacy .standard config
        // migrates to the suite below; load() backfills the keychain.
#if OPENHOME_FULL_CAPABILITIES
        let shared = UserDefaults(suiteName: "group.org.openhome.app") ?? .standard
#else
        let shared = UserDefaults.standard
#endif
        if shared.data(forKey: configurationKey) == nil,
           let legacy = UserDefaults.standard.data(forKey: configurationKey) {
            shared.set(legacy, forKey: configurationKey)
            UserDefaults.standard.removeObject(forKey: configurationKey)
        }
        defaults = shared
    }

    func saveCenter(_ result: ActivationClient.Result) throws -> ConnectionConfiguration {
        try keychain.save(Data(result.deviceToken.utf8), account: tokenAccount)
        let configuration = ConnectionConfiguration(mode: .center, centerURL: result.baseURL, deviceCredentialID: result.deviceID, enabledProviders: Set(ProviderID.allCases))
        try save(configuration)
        return configuration
    }

    func load() -> ConnectionConfiguration? {
        if let data = defaults.data(forKey: configurationKey),
           let configuration = try? JSONDecoder().decode(ConnectionConfiguration.self, from: data) {
            // Backfill the shared-keychain mirror for the widget (Free
            // has no App Group to read this defaults value through).
            if (try? keychain.read(account: configurationKey)) == nil {
                try? keychain.save(data, account: configurationKey)
            }
            return configuration
        }
        guard let data = try? keychain.read(account: configurationKey) else { return nil }
        return try? JSONDecoder().decode(ConnectionConfiguration.self, from: data)
    }

    func saveDirect(providers: Set<ProviderID>) throws -> ConnectionConfiguration {
        let configuration = ConnectionConfiguration(mode: .direct, centerURL: nil, deviceCredentialID: nil, enabledProviders: providers)
        try save(configuration)
        return configuration
    }

    func save(_ configuration: ConnectionConfiguration) throws {
        let data = try JSONEncoder().encode(configuration)
        defaults.set(data, forKey: configurationKey)
        try? keychain.save(data, account: configurationKey)
    }

    func clear() {
        defaults.removeObject(forKey: configurationKey)
        try? keychain.delete(account: configurationKey)
        try? keychain.delete(account: tokenAccount)
    }

    func centerToken() throws -> String {
        guard let data = try keychain.read(account: tokenAccount), let value = String(data: data, encoding: .utf8) else { throw URLError(.userAuthenticationRequired) }
        return value
    }
}
