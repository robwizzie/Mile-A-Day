import CoreBluetooth
import Foundation
import Observation

/// A heart-rate sensor the runner chose to remember (`HeartRateSensorLink`).
struct SavedHeartRateSensor: Codable, Equatable {
    /// The `CBPeripheral.identifier` this phone sees for the sensor.
    let id: UUID
    var name: String
}

/// Live heart rate from a Bluetooth sensor, for a run without an Apple Watch.
///
/// Anything that speaks the standard Bluetooth Heart Rate Profile works: a
/// chest strap, an arm band, or a tracker in its "share heart rate" mode
/// (Google Fitbit Air / Charge 6, Pixel Watch, Garmin's broadcast, …). It
/// reads the Heart Rate Measurement characteristic and nothing else, and
/// never writes to the sensor.
///
/// One sensor is remembered (opt-in, from the connect sheet). A run that
/// starts with one saved reconnects to it by itself and keeps trying for the
/// whole run, so a band that only starts sharing a minute in is picked up.
/// Nothing here is required: no sensor, the run goes on with pace and feel.
///
/// The Watch wins when both are live (`LiveHeartRate`): it's the source the
/// rest of the run (energy, the Watch's own page) already follows.
///
/// The manager is created on first use, never at launch: creating it is what
/// shows the Bluetooth permission prompt. Its delegate runs on the main queue.
@Observable
final class HeartRateSensorLink: NSObject {
    static let shared = HeartRateSensorLink()

    static let heartRateService = CBUUID(string: "180D")
    static let measurementCharacteristic = CBUUID(string: "2A37")

    enum Phase: Equatable {
        case idle
        /// Bluetooth permission refused (or restricted): Settings only.
        case unauthorized
        /// Radio off or unsupported.
        case bluetoothOff
        case scanning
        case connecting(name: String)
        /// Subscribed; `bpm` follows once the sensor has a reading.
        case connected(name: String)
        case failed(String)
    }

    struct Nearby: Identifiable, Equatable {
        let id: UUID
        var name: String
        var rssi: Int
    }

    private(set) var phase: Phase = .idle
    /// Sensors in range (or already connected to this phone), nearest first.
    private(set) var nearby: [Nearby] = []
    /// The latest reading, for the connect sheet. nil until one arrives.
    private(set) var bpm: Int?
    private(set) var saved: SavedHeartRateSensor? = HeartRateSensorLink.loadSaved()

    var isConnected: Bool {
        if case .connected = phase { return true }
        return false
    }

    /// Latest bpm, nil once it's 20 s old (same rule as `WatchWorkoutLink`:
    /// the coach's 15 s window then empties and HR cues stop).
    var heartRate: Double? {
        guard let at = lastHeartRateAt, Date().timeIntervalSince(at) < 20 else { return nil }
        return lastHeartRate
    }

    /// Seconds since the latest reading, nil without one.
    var heartRateAge: Double? {
        guard let at = lastHeartRateAt else { return nil }
        return max(0, Date().timeIntervalSince(at))
    }

    /// The run's time-weighted average, once there's a minute of it.
    var averageHeartRate: Double? {
        runActive && hrWeightedSeconds >= 60 ? hrWeightedSum / hrWeightedSeconds : nil
    }

    private static let savedKey = "MAD_SavedHeartRateSensorV1"

    @ObservationIgnored private var central: CBCentralManager?
    @ObservationIgnored private var peripherals: [UUID: CBPeripheral] = [:]
    @ObservationIgnored private var active: CBPeripheral?
    /// The connect sheet is open and listing sensors.
    @ObservationIgnored private var wantsScan = false
    /// A run is live: hold the saved sensor, reconnect when it drops.
    @ObservationIgnored private var runActive = false
    @ObservationIgnored private var lastHeartRate: Double?
    @ObservationIgnored private var lastHeartRateAt: Date?
    @ObservationIgnored private var hrWeightedSum = 0.0
    @ObservationIgnored private var hrWeightedSeconds = 0.0

    private override init() { super.init() }

    // MARK: Saved sensor

    private static func loadSaved() -> SavedHeartRateSensor? {
        UserDefaults.standard.data(forKey: savedKey)
            .flatMap { try? JSONDecoder().decode(SavedHeartRateSensor.self, from: $0) }
    }

    private func store(_ sensor: SavedHeartRateSensor?) {
        saved = sensor
        if let sensor, let data = try? JSONEncoder().encode(sensor) {
            UserDefaults.standard.set(data, forKey: Self.savedKey)
        } else {
            UserDefaults.standard.removeObject(forKey: Self.savedKey)
        }
    }

    /// Forget the saved sensor and drop its connection.
    func forget() {
        store(nil)
        disconnect()
    }

    // MARK: Connect sheet

    /// The connect sheet opened: list sensors, and reconnect to the saved one.
    func startScan() {
        wantsScan = true
        ensureCentral()
        refresh()
    }

    /// The connect sheet closed. A live run keeps its sensor; otherwise the
    /// connection ends, so a band isn't left sharing for nothing.
    func stopScan() {
        wantsScan = false
        central?.stopScan()
        if runActive {
            if !isConnected { refresh() }
        } else {
            disconnect()
        }
    }

    /// The runner picked a sensor from the list. Saved once it answers.
    func connect(_ id: UUID) {
        guard let central, central.state == .poweredOn, let peripheral = peripherals[id] else { return }
        if let active, active.identifier != id { central.cancelPeripheralConnection(active) }
        begin(peripheral, in: central)
    }

    // MARK: Run lifetime

    /// A workout started (or a relaunched tracker restored one). Does
    /// nothing, and asks for nothing, unless a sensor was saved.
    func runStarted() {
        runActive = true
        lastHeartRate = nil
        lastHeartRateAt = nil
        hrWeightedSum = 0
        hrWeightedSeconds = 0
        guard saved != nil else { return }
        ensureCentral()
        refresh()
    }

    /// Every tracker teardown. Safe to call twice.
    func runEnded() {
        guard runActive else { return }
        runActive = false
        if !wantsScan { disconnect() }
    }

    // MARK: Bluetooth

    private func ensureCentral() {
        guard central == nil else { return }
        central = CBCentralManager(delegate: self, queue: .main)
    }

    private func disconnect() {
        central?.stopScan()
        if let active { central?.cancelPeripheralConnection(active) }
        active = nil
        bpm = nil
        lastHeartRate = nil
        lastHeartRateAt = nil
        if case .unauthorized = phase { return }
        if case .bluetoothOff = phase { return }
        phase = .idle
    }

    /// Bring the radio's state and what's wanted (sheet list, run sensor)
    /// back in line. Called on every state change and every drop.
    private func refresh() {
        guard let central else { return }
        switch central.state {
        case .poweredOn:
            break
        case .unauthorized:
            phase = .unauthorized
            return
        case .poweredOff, .unsupported:
            phase = .bluetoothOff
            return
        default:
            return
        }
        // The saved sensor first. A connect to a known peripheral has no
        // timeout: it completes whenever the sensor next shows up.
        if active == nil, let saved, runActive || wantsScan {
            let known = central.retrievePeripherals(withIdentifiers: [saved.id]).first
                ?? central.retrieveConnectedPeripherals(withServices: [Self.heartRateService])
                    .first { $0.identifier == saved.id }
            if let known { begin(known, in: central) }
        }
        if wantsScan {
            // A tracker bonded to its own app (a Fitbit) may already be
            // connected to the phone and not advertising the service.
            for peripheral in central.retrieveConnectedPeripherals(withServices: [Self.heartRateService]) {
                note(peripheral, name: peripheral.name, rssi: -40)
            }
        }
        if wantsScan || (runActive && saved != nil && active == nil) {
            central.scanForPeripherals(withServices: [Self.heartRateService], options: nil)
            if active == nil { phase = .scanning }
        }
    }

    private func begin(_ peripheral: CBPeripheral, in central: CBCentralManager) {
        peripherals[peripheral.identifier] = peripheral
        active = peripheral
        peripheral.delegate = self
        phase = .connecting(name: label(for: peripheral))
        central.connect(peripheral, options: nil)
    }

    private func label(for peripheral: CBPeripheral) -> String {
        if let saved, saved.id == peripheral.identifier { return saved.name }
        return nearby.first { $0.id == peripheral.identifier }?.name
            ?? peripheral.name ?? String(localized: "Heart rate sensor")
    }

    private func note(_ peripheral: CBPeripheral, name: String?, rssi: Int) {
        peripherals[peripheral.identifier] = peripheral
        let shown = (name?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? String(localized: "Heart rate sensor")
        if let index = nearby.firstIndex(where: { $0.id == peripheral.identifier }) {
            // The list is on screen: only move a row for a real change.
            if nearby[index].name != shown { nearby[index].name = shown }
            if abs(nearby[index].rssi - rssi) >= 8 { nearby[index].rssi = rssi }
        } else {
            nearby.append(Nearby(id: peripheral.identifier, name: shown, rssi: rssi))
        }
        nearby.sort { $0.rssi > $1.rssi }
    }

    /// Heart Rate Measurement (0x2A37): flags, then the bpm as one byte, or
    /// two little-endian bytes when flag bit 0 is set.
    static func parseMeasurement(_ data: Data) -> Double? {
        let bytes = [UInt8](data)
        guard bytes.count >= 2 else { return nil }
        let value: Int
        if bytes[0] & 0x01 == 0 {
            value = Int(bytes[1])
        } else {
            guard bytes.count >= 3 else { return nil }
            value = Int(bytes[1]) | (Int(bytes[2]) << 8)
        }
        // 0 is what a band sends before it has a reading (or off the wrist).
        return value > 30 && value < 240 ? Double(value) : nil
    }

    private func record(_ value: Double) {
        let now = Date()
        if runActive, let last = lastHeartRate, let at = lastHeartRateAt {
            // Weighted by how long each reading stood, capped so a gap in
            // the link doesn't count as minutes at one number.
            let span = min(now.timeIntervalSince(at), 5)
            if span > 0 {
                hrWeightedSum += last * span
                hrWeightedSeconds += span
            }
        }
        lastHeartRate = value
        lastHeartRateAt = now
        let rounded = Int(value.rounded())
        if bpm != rounded { bpm = rounded }
    }
}

// MARK: - CoreBluetooth delegates (main queue)

extension HeartRateSensorLink: CBCentralManagerDelegate, CBPeripheralDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if central.state != .poweredOn {
            active = nil
            bpm = nil
            nearby = []
            if central.state == .poweredOff || central.state == .resetting { phase = .bluetoothOff }
        }
        refresh()
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let advertised = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        if wantsScan { note(peripheral, name: advertised ?? peripheral.name, rssi: RSSI.intValue) }
        // A run looking for its saved sensor: take it as soon as it's seen.
        if active == nil, runActive, let saved, saved.id == peripheral.identifier {
            if !wantsScan { central.stopScan() }
            begin(peripheral, in: central)
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard peripheral.identifier == active?.identifier else { return }
        peripheral.discoverServices([Self.heartRateService])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard peripheral.identifier == active?.identifier else { return }
        active = nil
        phase = .failed(String(localized: "Couldn't connect. Make sure the sensor is on and sharing heart rate."))
        refresh()
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        guard peripheral.identifier == active?.identifier else { return }
        active = nil
        bpm = nil
        phase = .idle
        // Mid-run or with the sheet open: straight back to looking for it.
        if runActive || wantsScan { refresh() }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let service = peripheral.services?.first(where: { $0.uuid == Self.heartRateService }) else {
            notASensor(peripheral)
            return
        }
        peripheral.discoverCharacteristics([Self.measurementCharacteristic], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard let measurement = service.characteristics?.first(where: { $0.uuid == Self.measurementCharacteristic }) else {
            notASensor(peripheral)
            return
        }
        // If the sensor wants an encrypted link, this is where iOS shows its
        // own pairing prompt.
        peripheral.setNotifyValue(true, for: measurement)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral.identifier == active?.identifier else { return }
        if error != nil {
            phase = .failed(String(localized: "The sensor refused the connection. Turn heart rate sharing on and try again."))
            central?.cancelPeripheralConnection(peripheral)
            return
        }
        let name = label(for: peripheral)
        phase = .connected(name: name)
        // Picking it in the sheet and having it answer is the opt-in.
        if saved?.id != peripheral.identifier {
            store(SavedHeartRateSensor(id: peripheral.identifier, name: String(name.prefix(40))))
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral.identifier == active?.identifier,
              characteristic.uuid == Self.measurementCharacteristic,
              let data = characteristic.value, let value = Self.parseMeasurement(data) else { return }
        record(value)
    }

    private func notASensor(_ peripheral: CBPeripheral) {
        guard peripheral.identifier == active?.identifier else { return }
        phase = .failed(String(localized: "That device isn't sharing heart rate."))
        central?.cancelPeripheralConnection(peripheral)
    }
}

// MARK: - The run's one heart rate

/// The heart rate a live run uses: the Watch's when it has a fresh one, else
/// the Bluetooth sensor's. Every reader goes through here so the coach, the
/// series upload and the energy estimate can't disagree about the source.
enum LiveHeartRate {
    static var bpm: Double? {
        WatchWorkoutLink.shared.heartRate ?? HeartRateSensorLink.shared.heartRate
    }

    /// Age of the reading `bpm` returns (or of the last one either source had).
    static var ageSeconds: Double? {
        if WatchWorkoutLink.shared.heartRate != nil { return WatchWorkoutLink.shared.heartRateAge }
        return HeartRateSensorLink.shared.heartRateAge ?? WatchWorkoutLink.shared.heartRateAge
    }
}
