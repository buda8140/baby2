import Foundation
import CoreBluetooth

struct DiscoveredDevice: Identifiable {
    let id: UUID
    let peripheral: CBPeripheral
    let rssi: Int
    let name: String
}

class BluetoothManager: NSObject, ObservableObject {
    private var centralManager: CBCentralManager!
    private var writeCharacteristic: CBCharacteristic?
    
    @Published var isConnected = false
    @Published var isPoweredOn = false
    @Published var connectionStatus = "Disconnected"
    @Published var discoveredDevices: [DiscoveredDevice] = []
    @Published var isScanning = false
    @Published var logs: [String] = []
    
    var connectedPeripheral: CBPeripheral?
    
    enum AppMode {
        case direct
        case dynamic
        case music
    }
    @Published var currentMode: AppMode = .direct
    
    // Fixed Variant .a (F0) by default as per production requirement
    // This removes the need for complex probing or auto-detection
    @Published var workingVariant: LEDProtocol.ProtocolVariant = .a
    
    @Published var isProbing = false
    
    private var lastCommandTime: Date = Date.distantPast
    private let minCommandInterval: TimeInterval = 0.2
    private var availableWriteChars: [CBCharacteristic] = []
    
    private let priorityWriteUUIDs = [CBUUID(string: "FFE9"), CBUUID(string: "FFE1"), CBUUID(string: "FFF3")]
    private let serviceUUIDs = [CBUUID(string: "FFF0"), CBUUID(string: "FFE0")]
    private let bleQueue = DispatchQueue(label: "com.ledglow.ble")
    
    override init() {
        super.init()
        centralManager = CBCentralManager(delegate: self, queue: nil)
        log("System initialized (Production Final)")
    }
    
    func log(_ message: String) {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        let timestamp = formatter.string(from: Date())
        let fullMessage = "[\(timestamp)] \(message)"
        DispatchQueue.main.async {
            self.logs.append(fullMessage)
            if self.logs.count > 100 { self.logs.removeFirst() }
        }
    }
    
    func startScanning() {
        guard centralManager.state == .poweredOn else { return }
        isScanning = true
        centralManager.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
        fetchConnectedDevices()
    }
    
    func fetchConnectedDevices() {
        let connected = centralManager.retrieveConnectedPeripherals(withServices: serviceUUIDs)
        for peripheral in connected {
            handleDiscoveredPeripheral(peripheral, rssi: -50)
        }
    }
    
    func stopScanning() {
        isScanning = false
        centralManager.stopScan()
    }
    
    func connect(to peripheral: CBPeripheral) {
        stopScanning()
        connectedPeripheral = peripheral
        connectedPeripheral?.delegate = self
        connectionStatus = "Connecting..."
        centralManager.connect(peripheral, options: [CBConnectPeripheralOptionNotifyOnDisconnectionKey: true])
    }
    
    func disconnect() {
        if let peripheral = connectedPeripheral {
            centralManager.cancelPeripheralConnection(peripheral)
        }
    }
    
    // MARK: - Control Interface

    func setPower(on: Bool) {
        currentMode = .direct // Force reset
        let packet = LEDProtocol.power(on: on, variant: workingVariant)
        sendDirect(packet, via: .long)
        isPoweredOn = on
        log("Power: \(on ? "ON" : "OFF") | Mode: DIRECT")
    }
    
    func setColor(r: Int, g: Int, b: Int) {
        currentMode = .direct // Force reset
        let packet = LEDProtocol.color(r: r, g: g, b: b, variant: workingVariant)
        sendDirect(packet, via: .long)
        log("Color: RGB(\(r),\(g),\(b)) | Mode: DIRECT")
    }
    
    func setBrightness(_ value: Int, isFinal: Bool = false) {
        guard currentMode == .direct else { return } // Block 7E brightness during engine
        let now = Date()
        if isFinal || now.timeIntervalSince(lastCommandTime) >= minCommandInterval {
            let packet = LEDProtocol.brightness(value, variant: workingVariant)
            sendDirect(packet, via: .long)
            lastCommandTime = now
        }
    }
    
    // MARK: - Effect Engines (Legacy Short Packet Path)
    
    func setEffect(_ id: UInt8) {
        currentMode = .dynamic
        bleQueue.async {
            self.log("Engine: Dynamic Effect [\(id)]")
            self.sendDirect(LEDProtocol.LegacyEffect.select(id), via: .short)
        }
    }
    
    func activateMusicMode() {
        currentMode = .music
        bleQueue.async {
            self.log("Engine: Hardware Music Sync")
            self.sendDirect(LEDProtocol.LegacyEffect.music(), via: .short)
        }
    }
    
    func activateMicrophoneMode() {
        currentMode = .music
        bleQueue.async {
            self.log("Engine: Hardware Mic Sync")
            self.sendDirect(LEDProtocol.LegacyEffect.mic(), via: .short)
        }
    }
    
    // MARK: - BLE Core & Gatekeeper

    private func sendDirect(_ bytes: [UInt8], via path: LEDProtocol.ProtocolPath) {
        guard let peripheral = connectedPeripheral, let characteristic = writeCharacteristic else { return }
        
        bleQueue.async { [weak self] in
            guard let self = self else { return }
            
            if path == .long {
                // Mandate: Block 7E if not in .direct mode
                guard self.currentMode == .direct else {
                    self.log("TX BLOCKED [7E]: Protector active")
                    return
                }
            }

            peripheral.writeValue(Data(bytes), for: characteristic, type: .withoutResponse)
            let hex = bytes.map { String(format: "%02X", $0) }.joined()
            self.log("TX [\(path)]: \(hex)")
        }
    }
    
    func startProbing() {
        guard !availableWriteChars.isEmpty else { return }
        DispatchQueue.main.async { self.isProbing = true }
        
        bleQueue.async {
            self.log("Wakeup: Power + Red (7E)")
            Thread.sleep(forTimeInterval: 0.3)
            
            // Simple Wakeup using fixed Variant .a
            if let best = self.availableWriteChars.first {
                self.writeCharacteristic = best
                
                // Power ON
                self.sendDirect(LEDProtocol.power(on: true, variant: self.workingVariant), via: .long)
                Thread.sleep(forTimeInterval: 0.1)
                
                // Static Red (Confirmation)
                self.sendDirect(LEDProtocol.color(r: 255, g: 0, b: 0, variant: self.workingVariant), via: .long)
            }
            
            DispatchQueue.main.async { self.isProbing = false }
        }
    }
    
    private func handleDiscoveredPeripheral(_ peripheral: CBPeripheral, rssi: Int) {
        let name = peripheral.name ?? "Unknown"
        let lower = name.lowercased()
        if lower.contains("led") || lower.contains("ble") || lower.contains("elk") {
            DispatchQueue.main.async {
                if let index = self.discoveredDevices.firstIndex(where: { $0.id == peripheral.identifier }) {
                    self.discoveredDevices[index] = DiscoveredDevice(id: peripheral.identifier, peripheral: peripheral, rssi: rssi, name: name)
                } else {
                    self.discoveredDevices.append(DiscoveredDevice(id: peripheral.identifier, peripheral: peripheral, rssi: rssi, name: name))
                }
            }
        }
    }
}

extension BluetoothManager: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) { if central.state == .poweredOn { startScanning() } }
    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String : Any], rssi: NSNumber) { handleDiscoveredPeripheral(peripheral, rssi: rssi.intValue) }
    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        isConnected = true
        connectionStatus = "Connected"
        peripheral.delegate = self
        peripheral.discoverServices(nil)
    }
    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) { isConnected = false }
    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) { isConnected = false }
}

extension BluetoothManager: CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        for service in peripheral.services ?? [] { peripheral.discoverCharacteristics(nil, for: service) }
    }
    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        for char in service.characteristics ?? [] {
            if char.properties.contains(.write) || char.properties.contains(.writeWithoutResponse) { availableWriteChars.append(char) }
        }
        availableWriteChars.sort { (c1, c2) -> Bool in
            let idx1 = priorityWriteUUIDs.firstIndex(of: c1.uuid) ?? 99
            let idx2 = priorityWriteUUIDs.firstIndex(of: c2.uuid) ?? 99
            return idx1 < idx2
        }
        if writeCharacteristic == nil, let best = availableWriteChars.first {
            writeCharacteristic = best
            startProbing()
        }
    }
}
