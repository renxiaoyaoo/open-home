import Foundation

enum ConnectionMode: String, Codable, Sendable {
    case center
    case direct
}

struct ConnectionConfiguration: Codable, Sendable, Equatable {
    let mode: ConnectionMode
    let centerURL: URL?
    let deviceCredentialID: String?
    let enabledProviders: Set<ProviderID>
}

enum ProviderID: String, Codable, CaseIterable, Sendable {
    case gate
    case living
    case lock
    case auto
}

struct GateResource: Codable, Sendable, Identifiable, Equatable {
    let id: String
    let handle: String
    let name: String
    let communityName: String?
    let passwordSupported: Bool
    let selected: Bool
    let canAggregate: Bool
    let refreshedAt: Int64
}

struct GatePassword: Codable, Sendable, Equatable {
    let password: String
    let validUntil: Date
}

struct OperationResult: Codable, Sendable, Equatable {
    let ok: Bool
    let message: String
}

struct GuestGrantDoor: Decodable, Sendable, Identifiable {
    let id: String
    let name: String
    let communityName: String?
    let entrance: Bool
    let maxUses: Int
    let remaining: Int
    let pending: Bool
    let uncertain: Bool
}

struct GuestGrant: Decodable, Sendable, Identifiable {
    let id: String
    let createdAt: Double
    let expiresAt: Double
    let durationMinutes: Int
    let revokedAt: Double?
    let state: String
    let doors: [GuestGrantDoor]
    let shareURL: URL?
    let canCopy: Bool
    var expiry: Date { Date(timeIntervalSince1970: expiresAt / 1000) }
    var stateLabel: String {
        if state == "revoked" { return "已失效" }
        if expiry <= .now { return "已过期" }
        if state == "exhausted" { return "次数已用完" }
        return "有效"
    }
}

struct GuestAuditEvent: Decodable, Sendable {
    let at: Double
    let kind: String
    let doorName: String?
    let state: String?
    let completedAt: Double?
    let remainingBefore: Int?
    let remainingAfter: Int?
    var label: String {
        if kind == "created" { return "已创建" }
        if kind == "revoked" { return "已设为失效" }
        let result = ["pending": "正在确认", "success": "已开门", "failed": "未成功", "unknown": "结果待确认", "denied": "未执行"][state ?? ""] ?? "未知"
        let change = remainingBefore.flatMap { before in remainingAfter.map { " · 剩余次数 \(before) → \($0)" } } ?? ""
        return "\(doorName ?? "门禁") · \(result)\(change)"
    }
}

protocol GateProvider: Sendable {
    func resources() async throws -> [GateResource]
    func setSelected(resourceHandle: String, selected: Bool) async throws -> [GateResource]
    func open(resourceHandle: String, idempotencyKey: String) async throws -> OperationResult
    func password(resourceHandle: String) async throws -> GatePassword
}

protocol HomeProvider<Snapshot>: Sendable {
    associatedtype Snapshot: Sendable
    func snapshot() async throws -> Snapshot
}

struct DryerProgram: Codable, Sendable, Identifiable, Equatable {
    let value: Int
    let name: String
    let group: String
    let minutes: Int
    let description: String?
    let icon: String
    let parameters: [DryerProgramParameter]?
    var id: String { "\(group)|\(value)|\(name)" }
}

struct DryerProgramParameter: Codable, Sendable, Identifiable, Equatable {
    let property: String
    let name: String
    let values: [DryerProgramOption]
    let defaultIndex: Int
    let description: String?
    var id: String { property }
}

struct DryerProgramOption: Codable, Sendable, Identifiable, Equatable {
    let value: Int
    let label: String
    var id: Int { value }
}

enum DryerCommand: Sendable { case start, pause, cancelSchedule, schedule(delayMinutes: Int) }

protocol DryerProvider: HomeProvider where Snapshot == DryerSnapshot {
    func programs() async throws -> [DryerProgram]
    func selectProgram(_ program: DryerProgram) async throws
    func configureProgram(_ program: DryerProgram, parameters: [String: Int]) async throws
    func setPower(_ powered: Bool) async throws
    func command(_ command: DryerCommand) async throws
}

struct LockDevice: Codable, Sendable, Identifiable, Equatable { let id: String; let name: String }
struct LockDetail: Codable, Sendable, Equatable {
    let name: String?
    let wifiName: String?
    let wifiSignal: String?
    let battery: String?
    let cameraBattery: String?
    let batteryUpdatedAt: String?

    private enum CodingKeys: String, CodingKey { case name, wifiName, wifiSignal, battery, cameraBattery, batteryUpdatedAt }
    init(name: String?, wifiName: String?, wifiSignal: String?, battery: String?, cameraBattery: String?, batteryUpdatedAt: String?) {
        self.name = name; self.wifiName = wifiName; self.wifiSignal = wifiSignal; self.battery = battery; self.cameraBattery = cameraBattery; self.batteryUpdatedAt = batteryUpdatedAt
    }
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        name = try values.decodeIfPresent(String.self, forKey: .name)
        wifiName = try values.decodeIfPresent(String.self, forKey: .wifiName)
        wifiSignal = Self.text(values, .wifiSignal)
        battery = Self.text(values, .battery)
        cameraBattery = Self.text(values, .cameraBattery)
        batteryUpdatedAt = Self.text(values, .batteryUpdatedAt)
    }
    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encodeIfPresent(name, forKey: .name)
        try values.encodeIfPresent(wifiName, forKey: .wifiName)
        try values.encodeIfPresent(wifiSignal, forKey: .wifiSignal)
        try values.encodeIfPresent(battery, forKey: .battery)
        try values.encodeIfPresent(cameraBattery, forKey: .cameraBattery)
        try values.encodeIfPresent(batteryUpdatedAt, forKey: .batteryUpdatedAt)
    }
    private static func text(_ values: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> String? {
        if let text = try? values.decode(String.self, forKey: key) { return text }
        if let number = try? values.decode(Double.self, forKey: key) {
            return number.rounded() == number ? String(Int(number)) : String(number)
        }
        return nil
    }
}
struct LockEvent: Codable, Sendable, Equatable, Identifiable {
    let time: String
    let content: String
    let image: URL?
    var id: String { "\(time)|\(content)" }

    private enum CodingKeys: String, CodingKey { case time, content, image }
    init(time: String, content: String, image: URL?) { self.time = time; self.content = content; self.image = image }
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        content = try values.decodeIfPresent(String.self, forKey: .content) ?? ""
        image = try values.decodeIfPresent(URL.self, forKey: .image)
        if let text = try? values.decode(String.self, forKey: .time) { time = text }
        else if let number = try? values.decode(Double.self, forKey: .time) { time = number.rounded() == number ? String(Int(number)) : String(number) }
        else { time = "" }
    }
    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(time, forKey: .time)
        try values.encode(content, forKey: .content)
        try values.encodeIfPresent(image, forKey: .image)
    }
}
struct LockCapture: Codable, Sendable, Equatable, Identifiable {
    let id: String
    let time: String
    let type: String?
    let image: URL
    let video: URL?

    private enum CodingKeys: String, CodingKey { case id, time, type, image, video }
    init(id: String, time: String, type: String?, image: URL, video: URL?) {
        self.id = id; self.time = time; self.type = type; self.image = image; self.video = video
    }
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        type = try values.decodeIfPresent(String.self, forKey: .type)
        image = try values.decode(URL.self, forKey: .image)
        video = try values.decodeIfPresent(URL.self, forKey: .video)
        if let text = try? values.decode(String.self, forKey: .time) { time = text }
        else if let number = try? values.decode(Double.self, forKey: .time) { time = String(number) }
        else { time = "" }
    }
}
struct LockPage<Item: Codable & Sendable>: Codable, Sendable { let items: [Item]; let nextCursor: String? }
struct LockTemporaryPassword: Codable, Sendable, Equatable { let password: String; let expiresAt: Date }

protocol LockProvider: Sendable {
    func devices() async throws -> [LockDevice]
    func detail(deviceID: String) async throws -> LockDetail
    func dynamics(deviceID: String, cursor: String?) async throws -> LockPage<LockEvent>
    func securityLogs(deviceID: String, cursor: String?) async throws -> LockPage<LockEvent>
    func operationLogs(deviceID: String, cursor: String?) async throws -> LockPage<LockEvent>
    func captures(deviceID: String, cursor: String?) async throws -> LockPage<LockCapture>
    func createTemporaryPassword(deviceID: String) async throws -> LockTemporaryPassword
}

struct DryerSnapshot: Codable, Sendable, Equatable {
    let deviceID: String
    let name: String
    let state: State
    let programName: String?
    let programID: Int?
    let parameters: [String: Int]
    let remainingMinutes: Int?
    let expectedFinish: Date?

    enum State: String, Codable, Sendable { case off, idle, running, paused, scheduled, finished, fault }
}

struct VehicleSnapshot: Codable, Sendable, Equatable {
    let vehicleID: String
    let name: String
    let state: State
    let chargingState: String?
    let speedKPH: Double?
    let totalRangeKM: Double?
    let batteryPercent: Double?
    let fuelPercent: Double?
    let electricRangeKM: Double?
    let fuelRangeKM: Double?
    let odometerKM: Double?
    let evMileageKM: Double?
    let hevMileageKM: Double?
    let cabinTemperatureC: Double?
    let locationName: String?
    let signalStrength: Int?
    let online: Bool?
    let securityState: String?
    let driveMode: String?
    let okIndicator: Bool?
    let powerOutputKW: Double?
    let engineCoolantC: Double?
    let health: [String: String]?
    let doorsOpen: VehicleCornerState?
    let doorsUnlocked: VehicleCornerState?
    let windowsOpen: VehicleCornerState?
    let hoodOpen: Bool?
    let trunkOpen: Bool?
    let skylightOpen: Bool?
    let tirePressureKPA: VehicleTirePressure?
    let chargingPowerKW: Double?
    let remainingChargeMinutes: Int?
    let updatedAt: Date?

    enum State: String, Codable, Sendable { case parked, ready, driving, charging, fault }
}

struct VehicleCornerState: Codable, Sendable, Equatable { let frontLeft: Bool?; let frontRight: Bool?; let rearLeft: Bool?; let rearRight: Bool? }
struct VehicleTirePressure: Codable, Sendable, Equatable { let frontLeft: Double?; let frontRight: Double?; let rearLeft: Double?; let rearRight: Double? }
struct VehicleEnergyBreakdown: Codable, Sendable, Equatable { let propulsionPercent: Double?; let climatePercent: Double?; let electricalPercent: Double?; let otherPercent: Double? }
struct VehicleEnergyTrendPoint: Codable, Sendable, Equatable, Identifiable {
    let date: String
    let equivalentFuelLitresPer100Km: Double?
    let electricityKwhPer100Km: Double?
    let fuelLitresPer100Km: Double?
    let peerAverageLitresPer100Km: Double?
    var id: String { date }
}
struct VehicleEnergy: Codable, Sendable, Equatable {
    let rankPercent: Double?; let cumulativeRankPercent: Double?; let recentDistanceKm: Double?
    let equivalentFuelLitresPer100Km: Double?; let electricityKwhPer100Km: Double?; let fuelLitresPer100Km: Double?
    let electricityKwh: Double?; let fuelLitres: Double?; let costYuan: Double?; let breakdown: VehicleEnergyBreakdown?
    let recentTrend: [VehicleEnergyTrendPoint]
    let totalDistanceKm: Double?; let cumulativeEquivalentFuelLitresPer100Km: Double?
    let cumulativeElectricityKwhPer100Km: Double?; let cumulativeFuelLitresPer100Km: Double?; let costPerKmYuan: Double?
    let updatedAt: String?
}
struct VehicleDetailSnapshot: Sendable, Equatable { let summary: VehicleSnapshot; let energy: VehicleEnergy }
struct VehicleResource: Codable, Sendable, Identifiable, Equatable { let id: String; let name: String }
protocol VehicleProvider: HomeProvider where Snapshot == VehicleSnapshot {
    func vehicles() async throws -> [VehicleResource]
    func selectVehicle(id: String) async throws
    func detail() async throws -> VehicleDetailSnapshot
}

// MARK: - Display cache (12210141 scheme 4: stale-while-revalidate)
// Last successful first-screen data per module, shown instantly on cold
// start while the network refresh runs. The name-side "刷新于 HH:mm"
// label is our own server's refresh time (Ren 2026-12-22), distinct from
// the in-page 更新时间, which is when the vendor refreshed device info.
// 刷新于 stays hidden while data is fresh and shows in yellow once the
// data is over 5 minutes old.
// Never store passwords, temporary passwords, or capture/record media URLs
// here. discardDisplayedContent() in each view model clears its entry, so
// logout / blocked / auth-failure cannot resurrect a previous account.
enum DisplayCache {
    private struct Entry<T: Codable>: Codable { let savedAt: Date; let value: T }
    private static func defaultsKey(_ key: String) -> String { "displayCache.v1.\(key)" }
    static func load<T: Codable>(_ type: T.Type, key: String) -> (value: T, savedAt: Date)? {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey(key)),
              let entry = try? JSONDecoder().decode(Entry<T>.self, from: data) else { return nil }
        return (entry.value, entry.savedAt)
    }
    static func save<T: Codable>(_ value: T, key: String) {
        guard let data = try? JSONEncoder().encode(Entry(savedAt: Date(), value: value)) else { return }
        UserDefaults.standard.set(data, forKey: defaultsKey(key))
    }
    static func clear(_ key: String) { UserDefaults.standard.removeObject(forKey: defaultsKey(key)) }
    static func refreshLabel(_ refreshedAt: Date?, now: Date = .now) -> String? {
        guard let refreshedAt, now.timeIntervalSince(refreshedAt) > 5 * 60 else { return nil }
        let formatter = DateFormatter(); formatter.dateFormat = "HH:mm"
        return "刷新于 \(formatter.string(from: refreshedAt))"
    }
}
