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

    private static var defaults: UserDefaults {
#if OPENHOME_FULL_CAPABILITIES
        UserDefaults(suiteName: "group.org.openhome.app") ?? .standard
#else
        .standard
#endif
    }

    static func saveGates(_ resources: [GateResource]) {
        let gates = resources
            .filter(\.selected)
            .sorted { $0.name < $1.name }
            .map { GateWidgetGate(id: $0.id, handle: $0.handle, name: $0.name, communityName: $0.communityName) }
        guard gates != loadGates() else { return }
        if let data = try? JSONEncoder().encode(gates) {
            defaults.set(data, forKey: gatesKey)
        }
        WidgetCenter.shared.reloadTimelines(ofKind: widgetKind)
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

    static func clear() {
        defaults.removeObject(forKey: gatesKey)
        defaults.removeObject(forKey: outcomeKey)
        WidgetCenter.shared.reloadTimelines(ofKind: widgetKind)
    }
}
