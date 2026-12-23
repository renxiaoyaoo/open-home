import Foundation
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
    enum Status: String, Codable, Sendable { case success, failure }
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
        // Favourites first; when none are selected fall back to every gate
        // so the widget still shows doors instead of a dead empty state
        // (task 431: Ren added the widget and saw no doors at all).
        let favourites = resources.filter(\.selected)
        let visible = (favourites.isEmpty ? resources : favourites)
            .sorted { $0.name < $1.name }
        let gates = visible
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
