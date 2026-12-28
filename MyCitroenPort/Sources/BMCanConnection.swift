import CoreBluetooth
import Foundation

enum BMReceiveMode {
    case all
    case speedAndPower

    var filterCommands: [String] {
        // Mask the lowest ID bit so the adapter accepts only 0x580 and 0x581.
        self == .speedAndPower ? ["ATCM7FE", "ATCF580"] : []
    }

    func accepts(_ id: UInt32) -> Bool {
        self == .all || id == 0x580 || id == 0x581
    }
}

struct BMNearbyAdapter: Identifiable, Equatable {
    let id: UUID
    let name: String
}

final class BMCanConnection: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    private static let adapterNames: Set<String> = [
        "vlinker bm-ios", "vlinker bm+", "vlinker bm", "vlinker bm+-ios"
    ]
    private let selectedID: UUID?
    private var discovered: [UUID: CBPeripheral] = [:]
    private var adapters: [BMNearbyAdapter] = []
    private static let service = CBUUID(string: "18F0")
    private static let notify = CBUUID(string: "2AF0")
    private static let write = CBUUID(string: "2AF1")
    private static let commonSetup = ["AT", "ATI", "ATE0", "ATL0", "ATM0", "ATS0", "ATH1", "ATD0",
                                "ATCAF0", "ATCFC0", "ATCSM1", "ATCRA", "ATTP6", "ATDPN"]
    private let mode: BMReceiveMode
    private let setup: [String]
    private var unexpectedFrames = 0
    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var receive: CBCharacteristic?
    private var transmit: CBCharacteristic?
    private var line = [UInt8]()
    private var response = [String]()
    private var setupIndex = 0
    private var pending: String?
    private var timeout: DispatchWorkItem?
    private var silenceTimer: DispatchWorkItem?
    private var isActive = false
    private var monitoring = false
    private var busRetry: DispatchWorkItem?
    private var stopping = false
    private var monitorStatus: String?
    private var restarts = 0
    private var lastFrameAt = DispatchTime.now().uptimeNanoseconds

    var onAdapters: ([BMNearbyAdapter]) -> Void = { _ in }
    var onStatus: (String) -> Void = { _ in }
    var onPause: () -> Void = {}
    var onStart: () -> Void = {}
    var onFrame: (UInt32, [UInt8], Date) -> Void = { _, _, _ in }
    var onEnd: (String, Bool) -> Void = { _, _ in }

    init(mode: BMReceiveMode, selectedID: UUID?) {
        self.selectedID = selectedID
        self.mode = mode
        self.setup = Self.commonSetup + mode.filterCommands
        super.init()
    }

    func start() {
        guard !isActive else { return }
        isActive = true
        onStatus("BM+ · Bluetooth taraması başlatılıyor")
        armTimeout(35, "BM+ Bluetooth menzilinde görünmüyor", retry: selectedID != nil)
        central = CBCentralManager(delegate: self, queue: .main,
                                   options: [CBCentralManagerOptionShowPowerAlertKey: false])
    }

    func stop() {
        guard isActive, !stopping else { return }
        guard monitoring, busRetry == nil else { finish("BM bağlantısı kapatıldı"); return }
        stopping = true
        onStatus("BM dinlemesi durduruluyor")
        armTimeout(2, "BM durdurma yanıtı vermedi · Bluetooth bağlantısı kapatıldı")
        send("AT")
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard isActive else { return }
        switch central.state {
        case .poweredOn:
            if let selectedID, let known = central.retrievePeripherals(withIdentifiers: [selectedID]).first {
                connect(known)
            } else {
                central.scanForPeripherals(withServices: nil)
            }
        case .unauthorized: finish("iPhone’da Bluetooth izni gerekli · Ayarlar → Gizlilik ve Güvenlik → Bluetooth")
        case .poweredOff: finish("iPhone Bluetooth’u kapalı", retry: selectedID != nil)
        case .unsupported: finish("Bu cihazda Bluetooth LE kullanılamıyor")
        default: break
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard isActive, self.peripheral == nil else { return }
        if let selectedID {
            if peripheral.identifier == selectedID { connect(peripheral) }
            return
        }
        let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name ?? ""
        guard Self.adapterNames.contains(name.lowercased()), discovered[peripheral.identifier] == nil else { return }
        discovered[peripheral.identifier] = peripheral
        adapters.append(BMNearbyAdapter(id: peripheral.identifier, name: name))
        onAdapters(adapters)
        onStatus("Bağlanmak istediğin BM+ adaptörünü seç")
        armTimeout(60, "BM+ seçimi zaman aşımına uğradı")
    }

    func selectAdapter(_ id: UUID) {
        guard isActive, let device = discovered[id] else { return }
        connect(device)
    }

    private func connect(_ device: CBPeripheral) {
        guard peripheral == nil, let central else { return }
        central.stopScan()
        discovered.removeAll()
        adapters = []
        onAdapters([])
        onStatus("BM+ bağlantısı kuruluyor")
        armTimeout(25, "BM+ bağlantısı zaman aşımına uğradı", retry: true)
        peripheral = device
        device.delegate = self
        central.connect(device)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard isActive else { return }
        onStatus("BM bağlı · ELM327 kanalı doğrulanıyor")
        armTimeout(10, "BM servis keşfi zaman aşımına uğradı", retry: true)
        peripheral.discoverServices([Self.service])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        finish("BM’ye bağlanılamadı" + (error.map { " · " + $0.localizedDescription } ?? ""), retry: true)
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        finish("BM Bluetooth bağlantısı kesildi", retry: true)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard isActive, error == nil, let service = peripheral.services?.first(where: { $0.uuid == Self.service }) else {
            finish("BM’nin 18F0 BLE servisi bulunamadı"); return
        }
        peripheral.discoverCharacteristics([Self.notify, Self.write], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        let characteristics = service.characteristics ?? []
        guard isActive, error == nil,
              let rx = characteristics.first(where: { $0.uuid == Self.notify && ($0.properties.contains(.notify) || $0.properties.contains(.indicate)) }),
              let tx = characteristics.first(where: { $0.uuid == Self.write && ($0.properties.contains(.write) || $0.properties.contains(.writeWithoutResponse)) }) else {
            finish("BM ELM komut kanalı bulunamadı"); return
        }
        receive = rx
        transmit = tx
        peripheral.setNotifyValue(true, for: rx)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard isActive, characteristic == receive, error == nil, characteristic.isNotifying else {
            finish("BM veri bildirimleri açılamadı"); return
        }
        nextCommand()
    }

    private func nextCommand() {
        guard setupIndex < setup.count else {
            monitoring = true
            onStart()
            startMonitoring()
            return
        }
        let command = setup[setupIndex]
        pending = command
        response.removeAll(keepingCapacity: true)
        armTimeout(5, "BM · \(command) yanıtı zaman aşımına uğradı", retry: true)
        send(command)
    }

    private func startMonitoring() {
        let resumed = busRetry != nil
        busRetry = nil
        monitorStatus = nil
        unexpectedFrames = 0
        if !resumed {
            onStatus(mode == .speedAndPower ? "BM · Sessiz izleme · Hız + güç (580/581)"
                                           : "BM · Sessiz CAN dinleme · 11 bit, 500 kbit/s")
        }
        lastFrameAt = DispatchTime.now().uptimeNanoseconds
        watchForSilence()
        send("ATMA")
    }

    private func watchForSilence() {
        silenceTimer?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isActive, self.monitoring, !self.stopping else { return }
            let silence = DispatchTime.now().uptimeNanoseconds - self.lastFrameAt
            if silence >= 30_000_000_000 {
                self.finish("BM+ CAN akışı zaman aşımına uğradı", retry: true)
                return
            }
            if silence >= 4_000_000_000 {
                self.onStatus("BM bağlı · son 4 saniyede CAN çerçevesi gelmedi")
            }
            self.watchForSilence()
        }
        silenceTimer = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: work)
    }

    private func send(_ command: String) {
        guard isActive, let peripheral, let transmit else { return }
        let type: CBCharacteristicWriteType = transmit.properties.contains(.write) ? .withResponse : .withoutResponse
        guard type == .withResponse || peripheral.canSendWriteWithoutResponse else {
            finish("BM komut kuyruğu dolu"); return
        }
        peripheral.writeValue(Data((command + "\r").utf8), for: transmit, type: type)
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        if error != nil { finish("BM Bluetooth komutu iletilemedi", retry: true) }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard isActive, characteristic == receive else { return }
        guard error == nil, let data = characteristic.value else { finish("BM BLE veri akışı kesildi", retry: true); return }
        let now = Date()
        var gotFrame = false
        for byte in data {
            guard isActive else { return }
            if byte == 13 || byte == 10 || byte == 62 {
                let value = String(decoding: line, as: UTF8.self).trimmingCharacters(in: .whitespaces).uppercased()
                line.removeAll(keepingCapacity: true)
                if !value.isEmpty {
                    if monitoring, busRetry == nil, let (id, bytes) = Self.parseFrame(value) {
                        if mode.accepts(id) {
                            gotFrame = true
                            onFrame(id, bytes, now)
                        } else if !stopping {
                            unexpectedFrames += 1
                            if unexpectedFrames >= 3 {
                                finish("BM, hız ve güç filtresini uygulamadı · Tüm CAN modunu seç")
                            }
                        }
                    } else if monitoring {
                        if ["BUFFER FULL", "NO DATA", "CAN ERROR", "BUS ERROR", "UNABLE TO CONNECT", "?"].contains(value) { monitorStatus = value }
                    } else if pending != nil {
                        response.append(value)
                    }
                }
                if byte == 62 { handlePrompt() }
            } else if line.count < 200 {
                line.append(byte)
            }
        }
        if gotFrame { lastFrameAt = DispatchTime.now().uptimeNanoseconds }
    }

    private func handlePrompt() {
        if stopping { finish("BM dinlemesi durduruldu"); return }
        if monitoring {
            guard busRetry == nil else { return }
            if monitorStatus == nil || monitorStatus == "NO DATA" {
                silenceTimer?.cancel()
                onPause()
                onStatus("BM bağlı · kontak kapalı veya CAN sessiz · bekleniyor")
                let work = DispatchWorkItem { [weak self] in
                    guard let self, self.isActive, !self.stopping else { return }
                    self.startMonitoring()
                }
                busRetry = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
            } else if monitorStatus == "BUFFER FULL", restarts < 3 {
                restarts += 1
                startMonitoring()
            } else {
                finish("BM dinlemesi sona erdi" + (monitorStatus.map { " · " + $0 } ?? ""), retry: monitorStatus != "?")
            }
            return
        }
        guard let command = pending else { return }
        pending = nil
        let reply = response.filter { $0.replacingOccurrences(of: " ", with: "") != command }
        let accepted: Bool
        switch command {
        case "AT": accepted = true
        case "ATI": accepted = reply.contains { $0.contains("ELM327") || $0.contains("ELM329") || $0.contains("VLINKER") }
        case "ATDPN": accepted = reply == ["6"]
        default: accepted = reply == ["OK"]
        }
        guard accepted else { finish("BM · \(command) doğrulanmadı, sessiz kayıt başlatılmadı"); return }
        timeout?.cancel()
        setupIndex += 1
        nextCommand()
    }

    static func parseFrame(_ value: String) -> (UInt32, [UInt8])? {
        let parts = value.split(whereSeparator: { $0 == " " || $0 == "\t" })
        if parts.count > 1 {
            guard parts[0].utf8.count == 3, parts.dropFirst().allSatisfy({ $0.utf8.count == 2 }) else { return nil }
        }
        let hex = Array(parts.joined().utf8)
        guard hex.count >= 3, hex.count <= 19, (hex.count - 3).isMultiple(of: 2),
              hex.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }),
              let id = UInt32(String(decoding: hex.prefix(3), as: UTF8.self), radix: 16), id <= 0x7FF else { return nil }
        var bytes: [UInt8] = []
        for index in stride(from: 3, to: hex.count, by: 2) {
            guard let byte = UInt8(String(decoding: hex[index...index + 1], as: UTF8.self), radix: 16) else { return nil }
            bytes.append(byte)
        }
        return (id, bytes)
    }

    private func armTimeout(_ seconds: Double, _ message: String, retry: Bool = false) {
        timeout?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.finish(message, retry: retry) }
        timeout = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func finish(_ message: String, retry: Bool = false) {
        guard isActive else { return }
        isActive = false
        timeout?.cancel()
        silenceTimer?.cancel()
        busRetry?.cancel()
        central?.stopScan()
        if let peripheral, peripheral.state == .connected || peripheral.state == .connecting {
            central?.cancelPeripheralConnection(peripheral)
        }
        onEnd(message, retry && !stopping)
    }
}
