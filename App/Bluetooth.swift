import CoreBluetooth

protocol GimbalLink: AnyObject {
    var connected: Bool { get }
    var onBytes: (([UInt8]) -> Void)? { get set }
    var onState: ((String?) -> Void)? { get set }           // a message for the screen, or nil if only the state changed
    func connect()
    func disconnect()
    @discardableResult func send(_ m: [UInt8]) -> Bool
}
/// Talks to the Osmo Mobile 2. Everything runs on the engine's queue.
final class BluetoothGimbal: NSObject, GimbalLink, CBCentralManagerDelegate, CBPeripheralDelegate {
    private let queue: DispatchQueue, service = CBUUID(string: "FFF0"), hears = CBUUID(string: "FFF4"), writes = CBUUID(string: "FFF5")
    private var central: CBCentralManager!, device: CBPeripheral?, writer: CBCharacteristic?, wanted = false, seen: [(CBPeripheral, Int)] = [], tries = 0
    private(set) var log: [String] = []
    var onBytes: (([UInt8]) -> Void)?, onState: ((String?) -> Void)?, onNote: ((String) -> Void)?, onNearby: (([(name: String, id: UUID)]) -> Void)?
    private var wrong: Set<UUID> = []
    var connected: Bool { writer != nil && device?.state == .connected }
    init(queue: DispatchQueue) { self.queue = queue; super.init() }
    private static let known = "gimbal-id"

    func connect() {
        wanted = true; tries = 0; if central == nil { central = CBCentralManager(delegate: self, queue: queue); return }   // the phone asks for permission now
        search()
    }
    func disconnect() { wanted = false; central?.stopScan(); if let device { central.cancelPeripheralConnection(device) }; writer = nil; onState?("Gimbal disconnected.") }
    func centralManagerDidUpdateState(_ c: CBCentralManager) {
        switch c.state {
        case .poweredOn: if wanted { search() }
        case .poweredOff: writer = nil; onState?("Bluetooth is off. Switch it on in Control Center.")
        case .unauthorized: onState?("Bluetooth isn't allowed. Open iPhone Settings, Apps, Rider Tracker and allow it.")
        default: break
        }
    }
    private func search() {
        guard central.state == .poweredOn, !connected else { return }; seen = []; onState?("Looking for the gimbal…")
        if let s = UserDefaults.standard.string(forKey: Self.known), let id = UUID(uuidString: s), let p = central.retrievePeripherals(withIdentifiers: [id]).first { note("known gimbal \(p.name ?? "?")"); open(p) }
        else if let p = central.retrieveConnectedPeripherals(withServices: [service]).first { open(p) }
        else { central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false]) }
        let mine = tries; tries += 1
        queue.asyncAfter(deadline: .now() + 6) { [weak self] in guard let self, self.wanted, !self.connected, self.tries == mine + 1 else { return }
            if self.central.isScanning { self.choose() } else { self.note("known gimbal didn't answer, searching"); UserDefaults.standard.removeObject(forKey: Self.known); if let d = self.device { self.central.cancelPeripheralConnection(d) }; self.device = nil; self.search() } }
    }
    private func looksRight(_ name: String) -> Bool { let n = name.lowercased(); return n.contains("osmo") || n.contains("dji") || n.range(of: "^om[^a-z]", options: .regularExpression) != nil }
    func centralManager(_ c: CBCentralManager, didDiscover p: CBPeripheral, advertisementData ad: [String: Any], rssi: NSNumber) {
        let name = p.name ?? ad[CBAdvertisementDataLocalNameKey] as? String ?? "", offers = (ad[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID])?.contains(service) == true
        if wrong.contains(p.identifier) { return }
        if looksRight(name) || offers { note("found \(name) \(rssi)"); open(p) } else if !name.isEmpty, !seen.contains(where: { $0.0 == p }) { seen.append((p, rssi.intValue)) }
    }
    private func choose() { central.stopScan(); note("nothing that looks like the gimbal. Nearby: " + seen.compactMap { $0.0.name }.joined(separator: ", ")); wanted = false; let l = seen.sorted { $0.1 > $1.1 }.prefix(8).compactMap { p, _ in p.name.map { (name: $0, id: p.identifier) } }; onState?("I can't find the gimbal. Switch it on, close the DJI app and the web page, and try again."); if !l.isEmpty { onNearby?(l) } }
    func open(id: UUID) { guard let p = central.retrievePeripherals(withIdentifiers: [id]).first else { return }; wanted = true; tries = 9; open(p) }
    private func open(_ p: CBPeripheral) { central.stopScan(); device = p; p.delegate = self; onState?("Connecting…"); central.connect(p) }
    func centralManager(_ c: CBCentralManager, didConnect p: CBPeripheral) { p.discoverServices([service]) }
    func centralManager(_ c: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) { note("connect: \(error?.localizedDescription ?? "?")"); if wanted, tries < 5 { search() } else { onState?("Couldn't connect. Switch the gimbal off and on, then try again.") } }
    func centralManager(_ c: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        writer = nil; guard wanted else { onState?(nil); return }; note("disconnected: \(error?.localizedDescription ?? "?")"); onState?("Gimbal connection lost. Reconnecting…"); tries = 0; central.connect(p)
    }
    func peripheral(_ p: CBPeripheral, didDiscoverServices e: Error?) { guard let s = p.services?.first(where: { $0.uuid == service }) else { note("no FFF0 service on \(p.name ?? "?")"); writer = nil; wrong.insert(p.identifier); UserDefaults.standard.removeObject(forKey: Self.known); wanted = false; central.cancelPeripheralConnection(p); onState?("That device doesn't answer like an Osmo Mobile. Tap Connect gimbal again."); return }; p.discoverCharacteristics([hears, writes], for: s) }
    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error: Error?) {
        for c in s.characteristics ?? [] { if c.uuid == hears { p.setNotifyValue(true, for: c) }; if c.uuid == writes { writer = c } }
        if writer != nil { UserDefaults.standard.set(p.identifier.uuidString, forKey: Self.known); note("connected to \(p.name ?? "?")"); onState?("Gimbal connected.") } else { onState?("The gimbal has no control channel.") }
    }
    func peripheral(_ p: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?) { if let v = c.value { onBytes?([UInt8](v)) } }
    private func note(_ s: String) { onNote?(s) }
    func send(_ m: [UInt8]) -> Bool {
        guard connected, let device, let writer, device.canSendWriteWithoutResponse else { return false }
        for i in stride(from: 0, to: m.count, by: 20) { device.writeValue(Data(m[i..<min(i + 20, m.count)]), for: writer, type: .withoutResponse) }
        return true
    }
}
