// Which RepCounter is which, when several share a gym.
//
// The firmware (rep_counter_ble/sensor_id.h) advertises "RepCounter-XXXX" and,
// in its scan response, manufacturer data with the full 64-bit factory id:
//   0..1  company id 0xFFFF, little endian (test value)
//   2     layout version, 1
//   3..10 full id, most significant byte first
// The short id XXXX folds the full id: its four 16-bit words XORed. Older
// firmware advertises plain "RepCounter" with no id; CoreBluetooth then only
// gives this phone's own UUID for the peripheral.

import Foundation

enum SensorIdentity {
    static let namePrefix = "RepCounter"
    static let companyId: UInt16 = 0xFFFF
    static let manufacturerDataVersion: UInt8 = 1

    /// Same fold as sensorid::shortId in the firmware.
    static func shortId(fullId: UInt64) -> String {
        let folded = (fullId ^ fullId >> 16 ^ fullId >> 32 ^ fullId >> 48) & 0xFFFF
        return String(format: "%04X", UInt16(folded))
    }

    /// The full id from the manufacturer data, nil for anything else.
    static func fullId(manufacturerData data: Data?) -> UInt64? {
        guard let data else { return nil }
        let b = [UInt8](data)
        guard b.count >= 11, UInt16(b[0]) | UInt16(b[1]) << 8 == companyId,
              b[2] == manufacturerDataVersion
        else { return nil }
        return b[3..<11].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
    }

    /// "3FA2" from "RepCounter-3FA2"; nil for the plain old name.
    static func shortId(name: String?) -> String? {
        guard let name, name.hasPrefix(namePrefix + "-") else { return nil }
        let suffix = name.dropFirst(namePrefix.count + 1).uppercased()
        guard suffix.count == 4, suffix.allSatisfy(\.isHexDigit) else { return nil }
        return suffix
    }

    /// 16 hex digits, as the DIS serial number prints it.
    static func hex(_ fullId: UInt64) -> String { String(format: "%016llX", fullId) }

    /// The full id from the DIS serial number, nil if it is not one.
    static func fullId(serial: String?) -> UInt64? {
        guard let serial, serial.count == 16 else { return nil }
        return UInt64(serial, radix: 16)
    }
}

/// A sensor seen while scanning.
struct DiscoveredSensor: Identifiable, Equatable {
    /// This phone's handle for it (CoreBluetooth gives no MAC address).
    let peripheral: UUID
    var fullId: UInt64?
    var shortId: String?
    /// Smoothed, dBm.
    var rssi: Int
    var lastSeen: Date

    var id: UUID { peripheral }

    /// "RepCounter-3FA2", or "RepCounter (sin ID)" for older firmware.
    var displayName: String {
        shortId.map { "\(SensorIdentity.namePrefix)-\($0)" } ?? "\(SensorIdentity.namePrefix) (sin ID)"
    }

    /// What is remembered: the factory id when known, else the short id,
    /// else nothing (only the peripheral UUID identifies it).
    var identityKey: String? { fullId.map(SensorIdentity.hex) ?? shortId }

    /// Signal strength in 0–3 bars.
    var bars: Int {
        switch rssi {
        case (-60)...: 3
        case (-72)...: 2
        case (-85)...: 1
        default: 0
        }
    }
}

/// A sensor remembered between launches.
struct RememberedSensor: Codable, Equatable {
    /// `DiscoveredSensor.identityKey`; nil for firmware without an id.
    var identity: String?
    var peripheral: UUID

    init(_ sensor: DiscoveredSensor) {
        identity = sensor.identityKey
        peripheral = sensor.peripheral
    }

    var fullId: UInt64? { identity.flatMap { SensorIdentity.fullId(serial: $0) } }
    var shortId: String? {
        if let fullId { return SensorIdentity.shortId(fullId: fullId) }
        return identity?.count == 4 ? identity : nil
    }

    /// 2 for the full id, 1 for the short one, 0 for none.
    var strength: Int { fullId != nil ? 2 : (shortId != nil ? 1 : 0) }

    /// "RepCounter-3FA2", or "RepCounter (sin ID)".
    var displayName: String {
        shortId.map { "\(SensorIdentity.namePrefix)-\($0)" } ?? "\(SensorIdentity.namePrefix) (sin ID)"
    }

    /// Same peripheral on this phone, or the same board under a new UUID
    /// (CoreBluetooth assigns fresh ones after the phone forgets devices).
    func matches(_ sensor: DiscoveredSensor) -> Bool {
        if sensor.peripheral == peripheral { return true }
        guard let identity, let other = sensor.identityKey else { return false }
        // A remembered short id still matches a board now seen with its full id.
        return identity == other || (identity.count == 4 && identity == sensor.shortId)
    }

    static func load(_ key: String) -> RememberedSensor? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(RememberedSensor.self, from: data)
    }

    static func save(_ value: RememberedSensor?, _ key: String) {
        if let value, let data = try? JSONEncoder().encode(value) {
            UserDefaults.standard.set(data, forKey: key)
        } else {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }
}

/// What the Device Information Service (0x180A) reports. Older firmware has
/// none.
struct SensorDeviceInfo: Equatable {
    var model: String?
    var serial: String?
    var firmware: String?

    static let empty = SensorDeviceInfo()
}
