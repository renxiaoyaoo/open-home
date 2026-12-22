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

    // App Group suite in both flavours: Free carries the App Group +
    // Keychain Sharing entitlements (free provisioning allows both;
    // only aps-environment/push needs the paid program, task 431).
    // Falls back to .standard if the group container is unavailable.
    private static var defaults: UserDefaults {
        UserDefaults(suiteName: "group.org.openhome.app") ?? .standard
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
        if gates != loadGates(), let data = try? JSONEncoder().encode(gates) {
            defaults.set(data, forKey: gatesKey)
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
        guard let data = defaults.data(forKey: gatesKey),
              let gates = try? JSONDecoder().decode([GateWidgetGate].self, from: data) else { return [] }
        return gates
    }

    static func gate(id: String) -> GateWidgetGate? {
        loadGates().first { $0.id == id }
    }

    static func saveOutcome(gateID: String, status: GateWidgetOutcome.Status) {
        let outcome = GateWidgetOutcome(gateID: gateID, status: status, date: Date())
        if let data = try? JSONEncoder().encode(outcome) {
            defaults.set(data, forKey: outcomeKey)
        }
        WidgetCenter.shared.reloadTimelines(ofKind: widgetKind)
    }

    static func loadOutcome() -> GateWidgetOutcome? {
        guard let data = defaults.data(forKey: outcomeKey) else { return nil }
        return try? JSONDecoder().decode(GateWidgetOutcome.self, from: data)
    }

    /// Reuse the same idempotency key for repeat taps on the same gate
    /// within 10 seconds so the server deduplicates accidental doubles.
    static func idempotencyKey(for gateID: String) -> String {
        struct Attempt: Codable { let key: String; let date: Date }
        let storageKey = attemptPrefix + gateID
        if let data = defaults.data(forKey: storageKey),
           let attempt = try? JSONDecoder().decode(Attempt.self, from: data),
           Date().timeIntervalSince(attempt.date) < 10 {
            return attempt.key
        }
        let attempt = Attempt(key: UUID().uuidString, date: Date())
        if let data = try? JSONEncoder().encode(attempt) {
            defaults.set(data, forKey: storageKey)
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
        return "build=\(flavour) appGroupContainer=\(container != nil ? "ok" : "nil") cachedGates=\(loadGates().count)"
    }

    static func clear() {
        defaults.removeObject(forKey: gatesKey)
        defaults.removeObject(forKey: outcomeKey)
        WidgetCenter.shared.reloadTimelines(ofKind: widgetKind)
    }
}
