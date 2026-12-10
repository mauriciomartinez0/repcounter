// Link to the XIAO nRF52840 Sense.
//
// The counting happens on the board, not here. The app selects the exercise,
// resets the count, and displays state. That split keeps counting working even
// if the phone screen locks or the connection drops for a moment.
//
// `SensorService` holds the state screens observe. A driver talks to the real
// board (`BleSensorDriver`) or fakes it (`SimulatedSensorDriver`, enabled with
// SensorSimulated in Info.plist) so every screen can be tried without hardware.
//
// Several sensors in one gym: the driver reports every sensor it sees and
// `SensorService` decides. It connects at once to the remembered one; with
// none remembered and a single sensor in range it connects to that one, as
// before; otherwise it offers the list (`choosing`) for the user to pick.

import CoreBluetooth
import Foundation
import Observation

// Must match the firmware.
let kServiceUuid = CBUUID(string: "a1b20001-7f3c-4e8d-9a6b-2c5d8e0f1a3b")
let kStateUuid = CBUUID(string: "a1b20002-7f3c-4e8d-9a6b-2c5d8e0f1a3b")
let kControlUuid = CBUUID(string: "a1b20003-7f3c-4e8d-9a6b-2c5d8e0f1a3b")
/// End-of-set analysis (weight-stack profile). Optional: older firmware
/// does not have it.
let kAnalysisUuid = CBUUID(string: "a1b20004-7f3c-4e8d-9a6b-2c5d8e0f1a3b")
/// Developer mode: the raw accelerometer, 3 readings per packet. Optional.
let kRawUuid = CBUUID(string: "a1b20005-7f3c-4e8d-9a6b-2c5d8e0f1a3b")

// Standard Battery Service. Optional: firmware without it just shows no level.
let kBatteryServiceUuid = CBUUID(string: "180F")
let kBatteryLevelUuid = CBUUID(string: "2A19")

// Standard Device Information Service. Optional: firmware before 1.1.0 has
// none.
let kDeviceInfoServiceUuid = CBUUID(string: "180A")
let kModelNumberUuid = CBUUID(string: "2A24")
let kSerialNumberUuid = CBUUID(string: "2A25")
let kFirmwareRevisionUuid = CBUUID(string: "2A26")

let kCmdSetExercise: UInt8 = 0x01
let kCmdResetCount: UInt8 = 0x02
let kCmdRezero: UInt8 = 0x03
let kCmdAnalyze: UInt8 = 0x04
// 0x05 (how far the stack rises when the handle is taken) is retired: the
// board counts by the period of the movement and ignores it.
let kCmdSetSensitivity: UInt8 = 0x06
let kCmdSetRawStream: UInt8 = 0x07

/// One raw packet: sequence number, then x y z of each reading in counts.
func parseRawPacket(_ data: Data) -> (UInt16, [Int16])? {
    let b = [UInt8](data)
    guard b.count >= 8, (b.count - 2) % 6 == 0 else { return nil }
    let sequence = UInt16(b[0]) | UInt16(b[1]) << 8
    var samples: [Int16] = []
    var i = 2
    while i + 1 < b.count {
        samples.append(Int16(bitPattern: UInt16(b[i]) | UInt16(b[i + 1]) << 8))
        i += 2
    }
    return (sequence, samples)
}

/// Everything the board publishes in one notification.
///
/// Bytes 0–5 are what the current firmware sends. Bytes 6–7 are optional:
/// the mean velocity of the last rep in mm/s, which the rest screen and the
/// history show. Firmware that does not send them still works; the velocity
/// just shows as "—".
struct DeviceState: Equatable {
    var repCount: Int
    var angleDegrees: Double
    var exerciseId: Int
    var inUpPhase: Bool

    /// False while the board is still waiting for a second of stillness to
    /// learn the resting pose. Until then it cannot count anything.
    var referenceCaptured: Bool

    /// m/s, nil when the firmware does not report it.
    var lastRepVelocity: Double?

    static let empty = DeviceState(
        repCount: 0, angleDegrees: 0, exerciseId: 0, inUpPhase: false, referenceCaptured: false)

    static func parse(_ data: Data) -> DeviceState? {
        // A sliced Data is not 0-indexed; an array is.
        let b = [UInt8](data)
        guard b.count >= 6 else { return nil }
        var velocity: Double?
        if b.count >= 8 {
            let mmPerSecond = UInt16(b[6]) | UInt16(b[7]) << 8
            if mmPerSecond > 0 { velocity = Double(mmPerSecond) / 1000 }
        }
        return DeviceState(
            repCount: Int(UInt16(b[0]) | UInt16(b[1]) << 8),
            angleDegrees: Double(Int16(bitPattern: UInt16(b[2]) | UInt16(b[3]) << 8)) / 10,
            exerciseId: Int(b[4]),
            inUpPhase: b[5] & 0x01 != 0,
            referenceCaptured: b[5] & 0x02 != 0,
            lastRepVelocity: velocity
        )
    }
}

/// What the board found when it analysed the set that just closed.
struct SetAnalysis: Equatable {
    enum Status: UInt8 {
        case ok = 0
        /// The set ran past the board's buffer; only its start was analysed.
        case truncated = 1
        /// Not the weight-stack profile, or nothing was recorded.
        case unavailable = 2
    }

    let status: Status
    /// Reps the analysis found.
    let found: Int
    /// The live count when the set closed.
    let live: Int

    /// Version 1 packet: version, token, status, found (u16), live (u16).
    static func parse(_ data: Data) -> (token: UInt8, analysis: SetAnalysis)? {
        let b = [UInt8](data)
        guard b.count >= 7, b[0] == 1, let status = Status(rawValue: b[2]) else { return nil }
        return (b[1], SetAnalysis(status: status, found: Int(UInt16(b[3]) | UInt16(b[4]) << 8),
                                  live: Int(UInt16(b[5]) | UInt16(b[6]) << 8)))
    }
}

enum SensorStatus { case idle, scanning, connecting, ready, failed }

enum SensorFailure { case notFound, lost, unsupported, error }

@MainActor
protocol SensorDriver: AnyObject {
    /// Looks for sensors and reports each through `SensorService.discovered`.
    func scan()
    /// Stops scanning and connects to a sensor `scan` reported.
    func connect(to peripheral: UUID)
    /// Stops scanning, or drops the link, and goes back to idle.
    func cancel()
    func send(_ bytes: [UInt8])
    func setExercise(_ profile: Int)
    func resetCount()
    func rezero()
    func setSensitivity(_ value: Int)
    func setRawStream(_ on: Bool)
    /// Whether the board can analyse a set when it closes.
    var supportsSetAnalysis: Bool { get }
    func analyzeSet(token: UInt8)
}

@MainActor
@Observable
final class SensorService {
    private(set) var status: SensorStatus = .idle
    private(set) var failure: SensorFailure?
    /// Technical detail of the last failure, for the error screen.
    private(set) var detail = ""
    private(set) var state = DeviceState.empty
    /// Charge of the board's battery, 0–100. Nil while disconnected or when
    /// the firmware does not publish it.
    private(set) var batteryLevel: Int?
    /// True only once a PACKET received after beginCalibration showed no
    /// reference and a later packet showed one, while connected.
    private(set) var freshReference = false

    /// How far the calibration in progress got.
    private enum Calibration {
        /// None asked for.
        case none
        /// Asked for; no packet has shown the board without a reference yet.
        case waiting
        /// A packet showed no reference: the board is capturing a new one.
        case capturing
    }

    @ObservationIgnored private var calibration = Calibration.none
    /// Packets that arrive before this may be older than the rezero.
    @ObservationIgnored private var ignoreUntil = ContinuousClock.now
    @ObservationIgnored private var rezeroRetry: Task<Void, Never>?
    @ObservationIgnored private var listeners: [UUID: () -> Void] = [:]
    /// Developer mode: every state packet and every raw packet, as they arrive.
    @ObservationIgnored var onStatePacket: ((DeviceState) -> Void)?
    @ObservationIgnored var onRawPacket: ((UInt16, [Int16]) -> Void)?
    @ObservationIgnored private var driver: SensorDriver!
    @ObservationIgnored private var analysisToken: UInt8 = 0
    @ObservationIgnored private var analysisWaiter: (token: UInt8, resume: (SetAnalysis?) -> Void)?

    // MARK: Which sensor

    /// Sensors seen in this search. Best signal first until the list is
    /// offered; from then on the order stays put (newcomers go last), so a row
    /// never moves under the user's finger. Empty outside a search.
    private(set) var discovered: [DiscoveredSensor] = []
    /// True once the search offers the list instead of connecting on its own.
    private(set) var choosing = false
    /// The sensor being connected to, or connected.
    private(set) var currentSensor: DiscoveredSensor?
    /// Model, serial and firmware of the connected sensor, when it says.
    private(set) var deviceInfo = SensorDeviceInfo.empty
    /// The last sensor connected, for the "Último usado" badge.
    private(set) var lastUsed = RememberedSensor.load(SensorService.lastUsedKey)
    /// Connected to on sight. Replaced only by the next successful
    /// connection, so cancelling "Cambiar de sensor" keeps it.
    @ObservationIgnored private var preferred = RememberedSensor.load(SensorService.preferredKey)
    /// The user asked to switch: show the list even with one sensor around,
    /// and do not jump back to the remembered one. Only for this search.
    @ObservationIgnored private var forcePicker = false
    /// When the radio actually started scanning: nil while Bluetooth is still
    /// powering on or waiting for permission.
    @ObservationIgnored private var scanStartedAt: Date?
    /// Since when the list has been empty, while scanning.
    @ObservationIgnored private var emptySince: Date?
    @ObservationIgnored private var firstSeenAt: Date?
    @ObservationIgnored private var scanTicker: Task<Void, Never>?

    private static let preferredKey = "sensor.preferred"
    private static let lastUsedKey = "sensor.lastUsed"
    /// How long a search listens after the first sensor before deciding, so a
    /// second one has time to show up.
    private static let decideAfter: TimeInterval = 2
    /// With a remembered sensor, how long to wait for it before offering the
    /// others: after a dropped link the board takes a moment to advertise
    /// again, and the one in range is likely someone else's.
    private static let waitForPreferred: TimeInterval = 12
    /// Nothing in range for this long: "Sensor no encontrado".
    private static let notFoundAfter: TimeInterval = 16
    /// A sensor not heard from for this long left (or was switched off).
    private static let staleAfter: TimeInterval = 8
    /// A list nobody picks from stops searching after this long.
    private static let giveUpAfter: TimeInterval = 120

    var connectedSensor: DiscoveredSensor? { connected ? currentSensor : nil }
    var hasPreferredSensor: Bool { preferred != nil }

    /// The list is offered because the remembered sensor did not show up:
    /// its name ("RepCounter-3FA2"), for "No encontramos tu sensor".
    var missingSensorName: String? {
        guard choosing, !forcePicker, let preferred else { return nil }
        return preferred.displayName
    }

    func isLastUsed(_ sensor: DiscoveredSensor) -> Bool { lastUsed?.matches(sensor) ?? false }

    var connected: Bool { status == .ready }
    var busy: Bool { status == .scanning || status == .connecting }

    init(simulated: Bool) {
        if simulated {
            driver = SimulatedSensorDriver(service: self)
        } else {
            driver = BleSensorDriver(service: self)
        }
    }

    /// Called after every change, like a ChangeNotifier listener. The
    /// workout reacts to the board through this.
    func addListener(_ listener: @escaping () -> Void) -> UUID {
        let id = UUID()
        listeners[id] = listener
        return id
    }

    func removeListener(_ id: UUID?) {
        if let id { listeners.removeValue(forKey: id) }
    }

    private func notify() {
        for listener in Array(listeners.values) { listener() }
    }

    /// Searches for sensors. Connects on its own to the remembered one, or
    /// to the only one in range when none is remembered; otherwise sets
    /// `choosing` and waits for `choose`.
    func connect() {
        guard !busy, !connected else { return }
        discovered = []
        choosing = false
        currentSensor = nil
        firstSeenAt = nil
        scanStartedAt = nil
        emptySince = nil
        driver.scan()
        guard status == .scanning else { return }
        scanTicker?.cancel()
        scanTicker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled, self.status == .scanning else { return }
                self.scanTick()
            }
        }
    }

    func cancel() { driver.cancel() }

    /// Connects to a sensor from the list.
    func choose(_ sensor: DiscoveredSensor) {
        guard status == .scanning else { return }
        choosing = false
        currentSensor = withRememberedIdentity(sensor)
        driver.connect(to: sensor.peripheral)
    }

    /// "Cambiar de sensor": drops the link and searches again, always
    /// offering the list. The new sensor becomes the preferred one once it
    /// connects; cancelling keeps the old one.
    func switchSensor() {
        driver.cancel()
        // After cancel: going idle clears it.
        forcePicker = true
        connect()
    }

    /// The radio is scanning now: the search's clocks start here, not while
    /// Bluetooth powers on or the permission prompt is up.
    fileprivate func scanStarted() {
        guard status == .scanning, scanStartedAt == nil else { return }
        let now = Date()
        scanStartedAt = now
        if discovered.isEmpty { emptySince = now }
    }

    private func scanTick() {
        guard let started = scanStartedAt else { return }
        let now = Date()
        let fresh = discovered.filter { now.timeIntervalSince($0.lastSeen) < Self.staleAfter }
        if fresh.count != discovered.count {
            discovered = fresh
            if fresh.isEmpty { emptySince = now }
        }
        if discovered.isEmpty {
            // Nothing in range (any more): give up as before, list or not.
            if now.timeIntervalSince(emptySince ?? started) >= Self.notFoundAfter {
                driver.cancel()
                set(.failed, .notFound)
            }
            return
        }
        if now.timeIntervalSince(started) > Self.giveUpAfter {
            driver.cancel()
            return
        }
        guard !choosing, let first = firstSeenAt else { return }
        let waiting = preferred != nil && !forcePicker
        guard now.timeIntervalSince(first) >= (waiting ? Self.waitForPreferred : Self.decideAfter) else { return }
        // Remembered but not around: the one in range may be someone else's,
        // so ask rather than guess.
        if preferred == nil && !forcePicker && discovered.count == 1 {
            choose(discovered[0])
        } else {
            // Ordered once, then frozen while the user reads it.
            sortDiscovered()
            choosing = true
        }
    }

    /// One advertisement. `rssi` 127 means the phone could not measure it.
    fileprivate func discovered(_ peripheral: UUID, name: String?, manufacturerData: Data?, rssi: Int) {
        guard status == .scanning else { return }
        let now = Date()
        let fullId = SensorIdentity.fullId(manufacturerData: manufacturerData)
        let shortId = fullId.map { SensorIdentity.shortId(fullId: $0) } ?? SensorIdentity.shortId(name: name)
        let sensor: DiscoveredSensor
        if let i = discovered.firstIndex(where: { $0.peripheral == peripheral }) {
            let old = discovered[i]
            var updated = old
            // The advertisement and the scan response (name, id) may arrive
            // apart; keep what each brought.
            updated.fullId = fullId ?? old.fullId
            updated.shortId = shortId ?? old.shortId
            if rssi != 127 { updated.rssi = Int((0.7 * Double(old.rssi) + 0.3 * Double(rssi)).rounded()) }
            // Several a second per sensor: only redraw for what shows.
            if updated.fullId != old.fullId || updated.shortId != old.shortId || abs(updated.rssi - old.rssi) >= 2
                || now.timeIntervalSince(old.lastSeen) >= 1 {
                updated.lastSeen = now
                discovered[i] = updated
                if !choosing { sortDiscovered() }
            }
            sensor = updated
        } else {
            sensor = DiscoveredSensor(peripheral: peripheral, fullId: fullId, shortId: shortId,
                                      rssi: rssi == 127 ? -100 : rssi, lastSeen: now)
            // While the list is offered, newcomers go last.
            discovered.append(sensor)
            if !choosing { sortDiscovered() }
            if firstSeenAt == nil { firstSeenAt = now }
            emptySince = nil
        }
        if !forcePicker, let preferred, preferred.matches(sensor) { choose(sensor) }
    }

    private func sortDiscovered() {
        discovered.sort { ($0.rssi, $0.peripheral.uuidString) > ($1.rssi, $1.peripheral.uuidString) }
    }

    /// Fills in the id an advertisement without its scan response left out,
    /// from what is remembered about the same peripheral.
    private func withRememberedIdentity(_ sensor: DiscoveredSensor) -> DiscoveredSensor {
        guard sensor.fullId == nil else { return sensor }
        var sensor = sensor
        for remembered in [preferred, lastUsed].compactMap({ $0 })
        where remembered.peripheral == sensor.peripheral {
            if let full = remembered.fullId {
                sensor.fullId = full
                sensor.shortId = SensorIdentity.shortId(fullId: full)
                break
            }
            if sensor.shortId == nil, let short = remembered.shortId { sensor.shortId = short }
        }
        return sensor
    }

    /// Connected: this is the sensor to look for next time. Never trades a
    /// known identity for a weaker one of the same peripheral.
    private func remember(_ sensor: DiscoveredSensor) {
        var remembered = RememberedSensor(sensor)
        for old in [preferred, lastUsed].compactMap({ $0 })
        where old.peripheral == remembered.peripheral && old.strength > remembered.strength {
            remembered.identity = old.identity
        }
        preferred = remembered
        lastUsed = remembered
        RememberedSensor.save(remembered, Self.preferredKey)
        RememberedSensor.save(remembered, Self.lastUsedKey)
    }

    fileprivate func setDeviceInfo(_ update: (inout SensorDeviceInfo) -> Void) {
        var info = deviceInfo
        update(&info)
        guard info != deviceInfo else { return }
        deviceInfo = info
        // An advertisement cut short (or firmware that only fills DIS) may
        // have left the id out; the serial number is the full id.
        if var sensor = currentSensor, sensor.fullId == nil,
           let fullId = SensorIdentity.fullId(serial: info.serial) {
            sensor.fullId = fullId
            sensor.shortId = SensorIdentity.shortId(fullId: fullId)
            currentSensor = sensor
            if connected { remember(sensor) }
        }
    }
    func setExercise(_ firmwareProfile: Int) { driver.setExercise(firmwareProfile) }
    func resetCount() { driver.resetCount() }

    /// Forget the resting pose and learn it again. The board clears
    /// `referenceCaptured` until the user holds still.
    func rezero() { driver.rezero() }

    /// Sends profile, sensitivity and rezero, and forgets any earlier
    /// reference. Without a link it is remembered and sent on connecting.
    ///
    /// Every firmware so far reports the lost reference for over a second; one
    /// that never did would stay here for good, with a rezero every 3 s.
    func beginCalibration(profile: Int, sensitivity: Int) {
        let wasFresh = freshReference
        freshReference = false
        calibration = .waiting
        // Both are kept by the driver and sent again on every connection.
        setExercise(profile)
        setSensitivity(sensitivity)
        sendRezero()
        // Last, so a listener never sees the new state half set up.
        if wasFresh { notify() }
    }

    /// Stops waiting for a reference: no more rezeros are sent. For when the
    /// workout is left or goes on without the sensor.
    func cancelCalibration() {
        let wasFresh = freshReference
        stopRezero()
        calibration = .none
        freshReference = false
        if wasFresh { notify() }
    }

    private func stopRezero() {
        rezeroRetry?.cancel()
        rezeroRetry = nil
    }

    private func sendRezero() {
        stopRezero()
        calibration = .waiting
        guard connected else { return }  // driverReady() sends it.
        driver.rezero()
        // The board spends over a second without a reference (20 packets), so
        // skipping the first half still leaves plenty to see it.
        ignoreUntil = .now + .milliseconds(500)
        rezeroRetry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            // Once capturing, another rezero would throw the capture away.
            guard let self, !Task.isCancelled, self.calibration == .waiting else { return }
            self.sendRezero()
        }
    }

    /// The link is up and the driver has sent the exercise again.
    fileprivate func driverReady() {
        if calibration != .none { sendRezero() }
    }

    /// Only for state packets: status changes are no evidence of anything.
    private func trackReference(_ captured: Bool) {
        guard connected else { return }
        switch calibration {
        case .none:
            break
        case .waiting:
            guard ContinuousClock.now >= ignoreUntil, !captured else { break }
            calibration = .capturing
            stopRezero()
        case .capturing:
            // Back to false if the board drops it (its button).
            if freshReference != captured { freshReference = captured }
        }
    }

    /// How strict counting is: 0 counts only full reps, 100 also short or
    /// incomplete ones. Applies live, mid-set too. Firmware without the
    /// command ignores it.
    func setSensitivity(_ value: Int) { driver.setSensitivity(min(100, max(0, value))) }

    /// Developer mode: the board also streams its raw accelerometer. Firmware
    /// without it ignores the command and nothing arrives.
    func setRawStream(_ on: Bool) { driver.setRawStream(on) }

    var supportsSetAnalysis: Bool { connected && driver.supportsSetAnalysis }

    /// Closes the set on the board and waits for its analysis. Nil when the
    /// board cannot do it, the answer does not come in time, or the link drops.
    func analyzeSet(timeout: Duration = .seconds(4)) async -> SetAnalysis? {
        guard supportsSetAnalysis else { return nil }
        analysisWaiter?.resume(nil)
        analysisToken &+= 1
        let token = analysisToken
        return await withCheckedContinuation { continuation in
            var done = false
            let finish: (SetAnalysis?) -> Void = { result in
                guard !done else { return }
                done = true
                continuation.resume(returning: result)
            }
            analysisWaiter = (token, finish)
            driver.analyzeSet(token: token)
            Task { [weak self] in
                try? await Task.sleep(for: timeout)
                guard let self, self.analysisWaiter?.token == token else { return }
                self.analysisWaiter = nil
                finish(nil)
            }
        }
    }

    fileprivate func deliverAnalysis(token: UInt8, _ analysis: SetAnalysis) {
        guard let waiter = analysisWaiter, waiter.token == token else { return }
        analysisWaiter = nil
        waiter.resume(analysis)
    }

    fileprivate func set(_ status: SensorStatus, _ failure: SensorFailure? = nil, _ detail: String = "") {
        self.status = status
        self.failure = failure
        self.detail = detail
        switch status {
        case .ready:
            if let currentSensor { remember(currentSensor) }
            forcePicker = false
            discovered = []
            choosing = false
        case .connecting:
            choosing = false
        case .scanning:
            currentSensor = nil
            deviceInfo = .empty
        case .idle, .failed:
            currentSensor = nil
            deviceInfo = .empty
            discovered = []
            choosing = false
            forcePicker = false
            scanStartedAt = nil
            scanTicker?.cancel()
            scanTicker = nil
        }
        if status != .ready {
            batteryLevel = nil
            // Finished: nothing to repeat. Pending: driverReady() starts over.
            if freshReference { calibration = .none }
            if calibration != .none { calibration = .waiting }
            freshReference = false
            stopRezero()
            if let waiter = analysisWaiter {
                analysisWaiter = nil
                waiter.resume(nil)
            }
        }
        notify()
    }

    fileprivate func setBattery(_ level: Int?) {
        batteryLevel = level.map { min(100, max(0, $0)) }
    }

    fileprivate func publish(_ state: DeviceState) {
        self.state = state
        trackReference(state.referenceCaptured)
        onStatePacket?(state)
        notify()
    }

    fileprivate func deliverRaw(_ sequence: UInt16, _ samples: [Int16]) {
        onRawPacket?(sequence, samples)
    }
}

// MARK: - Bluetooth

@MainActor
final class BleSensorDriver: NSObject, SensorDriver {
    private weak var service: SensorService?
    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var stateCharacteristic: CBCharacteristic?
    private var controlCharacteristic: CBCharacteristic?
    private var analysisCharacteristic: CBCharacteristic?
    private var rawCharacteristic: CBCharacteristic?
    private var wantsRaw = false
    private var exerciseId = 0
    private var sensitivity = 50
    private var wantsScan = false
    /// Every sensor the scan reported, to connect to the one picked.
    private var seen: [UUID: CBPeripheral] = [:]
    private var connectTimeout: Task<Void, Never>?

    init(service: SensorService) {
        self.service = service
    }

    private var status: SensorStatus { service?.status ?? .idle }

    private func set(_ status: SensorStatus, _ failure: SensorFailure? = nil, _ detail: String = "") {
        service?.set(status, failure, detail)
    }

    func scan() {
        guard let service, !service.busy, !service.connected else { return }
        seen = [:]
        set(.scanning)
        wantsScan = true
        if let central {
            startScanIfReady(central)
        } else {
            // Created on first use, so the Bluetooth permission prompt appears
            // when the user taps "Conectar".
            central = CBCentralManager(delegate: self, queue: nil)
        }
    }

    private func startScanIfReady(_ central: CBCentralManager) {
        guard wantsScan, status == .scanning else { return }
        switch central.state {
        case .unknown, .resetting:
            return // didUpdateState calls back.
        case .unsupported:
            wantsScan = false
            set(.failed, .unsupported, "Este teléfono no soporta Bluetooth LE.")
        case .unauthorized:
            wantsScan = false
            set(.failed, .error, "Rep Counter no tiene permiso para usar Bluetooth. Actívalo en Ajustes.")
        case .poweredOff:
            wantsScan = false
            set(.failed, .error, "El Bluetooth del teléfono está apagado.")
        case .poweredOn:
            wantsScan = false
            // Duplicates: each sensor keeps reporting, so the list can follow
            // its signal and drop the ones that leave. Foreground only, and
            // only while searching.
            central.scanForPeripherals(withServices: [kServiceUuid],
                                       options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
            // The service times the search from here ("Sensor no encontrado").
            service?.scanStarted()
        @unknown default:
            return
        }
    }

    func connect(to id: UUID) {
        guard status == .scanning, let peripheral = seen[id] else { return }
        central?.stopScan()
        connectTo(peripheral)
    }

    private func connectTo(_ peripheral: CBPeripheral) {
        set(.connecting)
        self.peripheral = peripheral
        peripheral.delegate = self
        central?.connect(peripheral, options: nil)
        connectTimeout?.cancel()
        connectTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(15))
            guard let self, !Task.isCancelled, self.status == .connecting else { return }
            self.central?.cancelPeripheralConnection(peripheral)
            self.set(.failed, .error, "El sensor no respondió a tiempo.")
        }
    }

    private func fail(_ message: String) {
        connectTimeout?.cancel()
        if let peripheral { central?.cancelPeripheralConnection(peripheral) }
        set(.failed, .error, message)
    }

    func cancel() {
        wantsScan = false
        connectTimeout?.cancel()
        central?.stopScan()
        if let peripheral { central?.cancelPeripheralConnection(peripheral) }
        set(.idle)
    }

    func send(_ bytes: [UInt8]) {
        guard let peripheral, let control = controlCharacteristic, status == .ready else { return }
        // A dropped command is not worth interrupting a set for; the next
        // notification will show whether it landed.
        peripheral.writeValue(Data(bytes), for: control, type: .withResponse)
    }

    func setExercise(_ profile: Int) {
        exerciseId = profile
        send([kCmdSetExercise, UInt8(clamping: profile)])
    }

    func resetCount() { send([kCmdResetCount]) }
    func rezero() { send([kCmdRezero]) }

    func setSensitivity(_ value: Int) {
        sensitivity = value
        send([kCmdSetSensitivity, UInt8(clamping: value)])
    }

    func setRawStream(_ on: Bool) {
        wantsRaw = on
        guard let peripheral, status == .ready else { return }
        if let raw = rawCharacteristic { peripheral.setNotifyValue(on, for: raw) }
        send([kCmdSetRawStream, on ? 1 : 0])
    }

    var supportsSetAnalysis: Bool { analysisCharacteristic != nil }

    func analyzeSet(token: UInt8) { send([kCmdAnalyze, token]) }
}

extension BleSensorDriver: CBCentralManagerDelegate, CBPeripheralDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        MainActor.assumeIsolated {
            startScanIfReady(central)
            if central.state != .poweredOn && status == .ready {
                set(.failed, .lost)
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                                    advertisementData: [String: Any], rssi RSSI: NSNumber) {
        MainActor.assumeIsolated {
            guard status == .scanning else { return }
            seen[peripheral.identifier] = peripheral
            // The name as advertised: peripheral.name may be the one iOS
            // cached before the board was reflashed.
            let name = advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? peripheral.name
            service?.discovered(peripheral.identifier, name: name,
                                manufacturerData: advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data,
                                rssi: RSSI.intValue)
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        MainActor.assumeIsolated {
            peripheral.discoverServices([kServiceUuid, kBatteryServiceUuid, kDeviceInfoServiceUuid])
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral,
                                    error: Error?) {
        MainActor.assumeIsolated {
            // A sensor left behind by "Cambiar de sensor" says nothing here.
            guard status == .connecting, peripheral.identifier == self.peripheral?.identifier else { return }
            fail(error?.localizedDescription ?? "No se pudo conectar con el sensor.")
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral,
                                    error: Error?) {
        MainActor.assumeIsolated {
            // The old sensor's late goodbye must not drop the new link.
            guard peripheral.identifier == self.peripheral?.identifier else { return }
            stateCharacteristic = nil
            controlCharacteristic = nil
            analysisCharacteristic = nil
            rawCharacteristic = nil
            if status == .ready {
                set(.failed, .lost)
            } else if status == .connecting {
                fail(error?.localizedDescription ?? "Se cortó la conexión con el sensor.")
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        MainActor.assumeIsolated {
            guard status == .connecting else { return }
            if let battery = peripheral.services?.first(where: { $0.uuid == kBatteryServiceUuid }) {
                peripheral.discoverCharacteristics([kBatteryLevelUuid], for: battery)
            }
            if let info = peripheral.services?.first(where: { $0.uuid == kDeviceInfoServiceUuid }) {
                peripheral.discoverCharacteristics([kModelNumberUuid, kSerialNumberUuid, kFirmwareRevisionUuid],
                                                   for: info)
            }
            guard let service = peripheral.services?.first(where: { $0.uuid == kServiceUuid }) else {
                fail("El servicio no está en este dispositivo")
                return
            }
            peripheral.discoverCharacteristics([kStateUuid, kControlUuid, kAnalysisUuid, kRawUuid],
                                               for: service)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService,
                                error: Error?) {
        MainActor.assumeIsolated {
            if service.uuid == kBatteryServiceUuid {
                // Read once now, then follow the board's notifications.
                if let level = service.characteristics?.first(where: { $0.uuid == kBatteryLevelUuid }) {
                    peripheral.readValue(for: level)
                    if level.properties.contains(.notify) { peripheral.setNotifyValue(true, for: level) }
                }
                return
            }
            if service.uuid == kDeviceInfoServiceUuid {
                // Read once; none of them change while connected.
                for characteristic in service.characteristics ?? [] { peripheral.readValue(for: characteristic) }
                return
            }
            guard status == .connecting else { return }
            for characteristic in service.characteristics ?? [] {
                if characteristic.uuid == kStateUuid {
                    stateCharacteristic = characteristic
                } else if characteristic.uuid == kControlUuid {
                    controlCharacteristic = characteristic
                } else if characteristic.uuid == kAnalysisUuid {
                    analysisCharacteristic = characteristic
                    peripheral.setNotifyValue(true, for: characteristic)
                } else if characteristic.uuid == kRawUuid {
                    rawCharacteristic = characteristic
                }
            }
            guard let state = stateCharacteristic, controlCharacteristic != nil else {
                fail("Faltan características en el servicio")
                return
            }
            peripheral.setNotifyValue(true, for: state)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic,
                                error: Error?) {
        MainActor.assumeIsolated {
            guard status == .connecting, characteristic.uuid == kStateUuid else { return }
            if let error {
                fail(error.localizedDescription)
                return
            }
            connectTimeout?.cancel()
            set(.ready)
            // After a reconnect the board may have restarted; tell it again what
            // we are counting.
            setExercise(exerciseId)
            setSensitivity(sensitivity)
            if wantsRaw { setRawStream(true) }
            // After the exercise: a pending calibration rezeroes last.
            service?.driverReady()
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic,
                                error: Error?) {
        MainActor.assumeIsolated {
            if characteristic.uuid == kBatteryLevelUuid {
                if let byte = characteristic.value?.first { service?.setBattery(Int(byte)) }
                return
            }
            if [kModelNumberUuid, kSerialNumberUuid, kFirmwareRevisionUuid].contains(characteristic.uuid) {
                guard let value = characteristic.value,
                      let text = String(data: value, encoding: .utf8)?
                          .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{0}"))),
                      !text.isEmpty
                else { return }
                switch characteristic.uuid {
                case kModelNumberUuid: service?.setDeviceInfo { $0.model = text }
                case kSerialNumberUuid: service?.setDeviceInfo { $0.serial = text }
                default: service?.setDeviceInfo { $0.firmware = text }
                }
                return
            }
            if characteristic.uuid == kAnalysisUuid {
                if let value = characteristic.value, let packet = SetAnalysis.parse(value) {
                    service?.deliverAnalysis(token: packet.token, packet.analysis)
                }
                return
            }
            if characteristic.uuid == kRawUuid {
                if let value = characteristic.value, let (sequence, samples) = parseRawPacket(value) {
                    service?.deliverRaw(sequence, samples)
                }
                return
            }
            guard characteristic.uuid == kStateUuid, let value = characteristic.value,
                  let parsed = DeviceState.parse(value)
            else { return }
            service?.publish(parsed)
        }
    }
}

// MARK: - Simulator

/// Fake board: three of them in range, so the list can be tried; the one
/// connected calibrates after a second of "stillness", then does a set of
/// 8–12 reps and waits for the next reset.
@MainActor
final class SimulatedSensorDriver: SensorDriver {
    private weak var service: SensorService?
    private var pending: Task<Void, Never>?
    private var scanning: Task<Void, Never>?
    private var ticker: Timer?

    /// Fixed UUIDs, so the remembered one is found again on the next launch.
    /// The third runs firmware without an id.
    private static let sensors: [(peripheral: UUID, fullId: UInt64?, rssi: Int)] = [
        (UUID(uuidString: "5E450001-0000-4000-8000-000000000001")!, 0xB7D2_5A1C_9E03_D2A3, -54),
        (UUID(uuidString: "5E450001-0000-4000-8000-000000000002")!, 0x4C19_F0E2_7A55_36B8, -68),
        (UUID(uuidString: "5E450001-0000-4000-8000-000000000003")!, nil, -81),
    ]

    private var exerciseId = 0
    private var calibrated = false
    private var reps = 0
    private var repsThisSet = 10
    private var phase = 0.0
    private var up = false
    private var velocity: Double?
    private var battery = 87
    private var ticks = 0
    private var streamingRaw = false
    private var rawSequence: UInt16 = 0
    private var rawProduced = 0.0
    /// Reps the fake board "missed" live; the analysis finds them.
    private var missed = 0

    private static let tick = 0.05
    private static let repSeconds = 2.4
    private static let threshold = 70.0

    init(service: SensorService) {
        self.service = service
    }

    func scan() {
        guard let service, !service.busy, !service.connected else { return }
        service.set(.scanning)
        service.scanStarted()
        scanning?.cancel()
        scanning = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            // Each one advertises a few times a second, signal wobbling.
            while !Task.isCancelled {
                guard let self, self.service?.status == .scanning else { return }
                for sensor in Self.sensors {
                    let rssi = sensor.rssi + Int.random(in: -4...4)
                    guard let fullId = sensor.fullId else {
                        // Firmware before 1.1.0: the plain name, no id.
                        self.service?.discovered(sensor.peripheral, name: "RepCounter", manufacturerData: nil,
                                                 rssi: rssi)
                        continue
                    }
                    var data = Data([0xFF, 0xFF, SensorIdentity.manufacturerDataVersion])
                    for k in 0..<8 { data.append(UInt8(truncatingIfNeeded: fullId >> (56 - 8 * k))) }
                    self.service?.discovered(sensor.peripheral,
                                             name: "RepCounter-" + SensorIdentity.shortId(fullId: fullId),
                                             manufacturerData: data, rssi: rssi)
                }
                try? await Task.sleep(for: .milliseconds(400))
            }
        }
    }

    func connect(to peripheral: UUID) {
        guard let service, service.status == .scanning,
              let sensor = Self.sensors.first(where: { $0.peripheral == peripheral })
        else { return }
        scanning?.cancel()
        service.set(.connecting)
        pending?.cancel()
        pending = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(900))
            guard let self, !Task.isCancelled, self.service?.status == .connecting else { return }
            self.service?.set(.ready)
            self.service?.setBattery(self.battery)
            if let fullId = sensor.fullId {
                self.service?.setDeviceInfo {
                    $0.model = "RepCounter"
                    $0.serial = SensorIdentity.hex(fullId)
                    $0.firmware = "1.1.0"
                }
            }
            if self.ticker == nil {
                let timer = Timer(timeInterval: Self.tick, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated { self?.step() }
                }
                RunLoop.main.add(timer, forMode: .common)
                self.ticker = timer
            }
            self.startCalibration()
            self.service?.driverReady()
        }
    }

    func cancel() {
        pending?.cancel()
        scanning?.cancel()
        ticker?.invalidate()
        ticker = nil
        service?.set(.idle)
    }

    private func startCalibration() {
        calibrated = false
        phase = 0
        publish(0)
        pending?.cancel()
        pending = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1600))
            guard let self, !Task.isCancelled else { return }
            self.calibrated = true
            self.publish(0)
        }
    }

    private func step() {
        // One percent every two minutes, so the badge visibly changes.
        ticks += 1
        if ticks % 2400 == 0 && battery > 0 {
            battery -= 1
            service?.setBattery(battery)
        }
        let finished = reps + missed >= repsThisSet
        if !calibrated {
            // Like the board: it keeps reporting while it has no reference.
            publish(0)
            return
        }
        if finished && phase == 0 { return }
        phase += Self.tick / Self.repSeconds
        // After the last rep, finish lowering and then stay at rest.
        if finished && phase - phase.rounded(.down) < 0.03 {
            phase = 0
            publish(0)
            return
        }
        let angle = 43 - 43 * cos(2 * .pi * phase)
        if !up && angle >= Self.threshold {
            up = true
            // On the weight stack, now and then a rep slips past the live
            // count, so the end-of-set review can be tried without the board.
            if profileFollowsHeight(exerciseId) && reps > 0 && Double.random(in: 0..<1) < 0.2 {
                missed += 1
            } else {
                reps += 1
            }
            velocity = 0.40 + Double.random(in: 0..<0.12)
        } else if up && angle < Self.threshold - 10 {
            up = false
        }
        if profileFollowsHeight(exerciseId) {
            // Like the board: the stack's vertical speed in cm/s, for a plate
            // that rises 30 cm per rep.
            publish(15 * 2 * .pi / Self.repSeconds * sin(2 * .pi * phase))
        } else {
            publish(angle)
        }
        streamRaw(angle: angle)
    }

    /// Developer mode: readings like the board's (104 Hz, counts of 0.122 mg),
    /// three to a packet, from the same fake movement.
    private func streamRaw(angle: Double) {
        guard streamingRaw else { return }
        rawProduced += 104 * Self.tick
        let w = 2 * Double.pi / Self.repSeconds
        var samples: [Int16] = []
        while rawProduced >= 1 {
            rawProduced -= 1
            var x = 0.0, z = 1.0
            if profileFollowsHeight(exerciseId) {
                z += 0.15 * w * w * cos(2 * .pi * phase) / 9.80665
            } else {
                x = sin(angle * .pi / 180)
                z = cos(angle * .pi / 180)
            }
            for g in [x, 0.0, z] {
                samples.append(Int16(clamping: Int(((g + Double.random(in: -0.002...0.002)) / 0.000122).rounded())))
            }
            if samples.count == 9 {
                service?.deliverRaw(rawSequence, samples)
                rawSequence &+= 1
                samples = []
            }
        }
    }

    var supportsSetAnalysis: Bool { true }

    func analyzeSet(token: UInt8) {
        let analysis = profileFollowsHeight(exerciseId)
            ? SetAnalysis(status: .ok, found: reps + missed, live: reps)
            : SetAnalysis(status: .unavailable, found: 0, live: reps)
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            self?.service?.deliverAnalysis(token: token, analysis)
        }
    }

    private func publish(_ angle: Double) {
        service?.publish(DeviceState(
            repCount: reps, angleDegrees: angle, exerciseId: exerciseId,
            inUpPhase: up, referenceCaptured: calibrated, lastRepVelocity: velocity))
    }

    func send(_ bytes: [UInt8]) {}

    func setExercise(_ profile: Int) { exerciseId = profile }

    func setSensitivity(_ value: Int) {}

    func setRawStream(_ on: Bool) { streamingRaw = on }

    func resetCount() {
        reps = 0
        missed = 0
        phase = 0
        up = false
        velocity = nil
        repsThisSet = 8 + Int.random(in: 0..<5)
        publish(0)
    }

    func rezero() {
        resetCount()
        startCalibration()
    }
}
