// CoreBluetooth central: pairing, background auto-reconnect via state
// restoration, characteristic IO. The whole car UX depends on this file:
// a pending connect() never times out, so iOS completes it whenever the
// ESP32 powers up — even with the app suspended.
import CoreBluetooth
import Foundation

protocol DashCentralDelegate: AnyObject {
    func dashCentralReady(_ central: DashCentral, status: DashProtocol.DeviceStatus?)
    func dashCentral(_ central: DashCentral, didReceiveOpcode opcode: DashProtocol.Opcode)
    func dashCentralDisconnected(_ central: DashCentral)
    func dashCentral(_ central: DashCentral, log message: String)
    /// v3: board echoed its active screen layout (raw ScreenConfig payload).
    func dashCentral(_ central: DashCentral, didReadScreenConfig data: Data)
    /// v3 M3: WifiStatus read/notify decoded.
    func dashCentral(_ central: DashCentral, didUpdateWifiStatus status: DashProtocol.WifiStatus)
}

extension DashCentralDelegate {
    func dashCentral(_ central: DashCentral, didReadScreenConfig data: Data) {}
    func dashCentral(_ central: DashCentral,
                     didUpdateWifiStatus status: DashProtocol.WifiStatus) {}
}

final class DashCentral: NSObject {
    weak var delegate: DashCentralDelegate?

    private static let savedPeripheralKey = "savedPeripheralUUID"
    private static let restoreId = "com.kmai.hkcardash.central"

    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var chrJourney: CBCharacteristic?
    private var chrTimeSync: CBCharacteristic?
    private var chrMeters: CBCharacteristic?
    private var chrSlotNames: CBCharacteristic?
    private var chrFuelPrices: CBCharacteristic?
    private var chrAuth: CBCharacteristic?
    private var chrCommand: CBCharacteristic?
    private var chrStatus: CBCharacteristic?
    private var chrScreenConfig: CBCharacteristic?
    private var chrWidgetData: CBCharacteristic?
    private var chrCardLabels: CBCharacteristic?
    private var chrWifiConfig: CBCharacteristic?
    private var chrWifiStatus: CBCharacteristic?
    private var chrDisplayConfig: CBCharacteristic?
    private var chrWifiScan: CBCharacteristic?
    private var chrCardParams: CBCharacteristic?
    private var wifiScanCompletion: ((Data?) -> Void)?
    private var lastStatus: DashProtocol.DeviceStatus?

    /// Board's app protocol from the last Status read (0 = unknown). All
    /// v3-only writes (screen config / widget data / labels) gate on >= 3.
    var deviceProtocolVersion: UInt8 { lastStatus?.protocolVersion ?? 0 }

    private(set) var isConnected = false
    // Auto-reconnect stays on until the user explicitly taps 取消配對. Without
    // this, cancelPeripheralConnection() → didDisconnect → startPairing() would
    // immediately re-scan and reconnect, so unpair could never stick.
    private var autoReconnect = true
    var willReconnect: Bool { autoReconnect }
    var hasPairedDevice: Bool {
        UserDefaults.standard.string(forKey: Self.savedPeripheralKey) != nil
    }

    override init() {
        super.init()
        // State restoration lets iOS relaunch us in the BACKGROUND when the board
        // has a BLE event (so the link survives the app being suspended/killed in
        // the car). The old stale-peripheral hazard is gone: the board now uses a
        // stable static-random address, so a restored peripheral is always the
        // same board, and willRestoreState re-discovers before trusting it.
        central = CBCentralManager(delegate: self, queue: nil,
                                   options: [CBCentralManagerOptionRestoreIdentifierKey: Self.restoreId])
    }

    /// Scan for the device by name. Scanning with nil services (then filtering
    /// on the local name) is more reliable than a 128-bit service-UUID filter,
    /// which iOS may miss when the UUID sits in the scan response.
    func startPairing() {
        guard central.state == .poweredOn, !central.isScanning else { return }
        log("掃描 CYD-DASH…")
        central.scanForPeripherals(withServices: nil,
                                   options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
    }

    func forgetDevice() {
        autoReconnect = false                       // user intent: stay disconnected
        if central.isScanning { central.stopScan() }
        if let p = peripheral { central.cancelPeripheralConnection(p) }
        UserDefaults.standard.removeObject(forKey: Self.savedPeripheralKey)
        peripheral = nil
        isConnected = false
    }

    /// User is (re)pairing — resume the auto-reconnect that forgetDevice() disabled.
    func enableReconnect() { autoReconnect = true }

    func write(_ data: Data, to uuid: String) {
        guard let p = peripheral, let chr = characteristic(for: uuid) else {
            log("⚠️ write 丟棄（characteristic 未就緒）: …\(uuid.suffix(4)) \(data.count)B")
            return
        }
        p.writeValue(data, for: chr, type: .withResponse)
    }

    // MARK: private

    private func characteristic(for uuid: String) -> CBCharacteristic? {
        switch uuid {
        case DashProtocol.UUIDs.journey: return chrJourney
        case DashProtocol.UUIDs.timeSync: return chrTimeSync
        case DashProtocol.UUIDs.meters: return chrMeters
        case DashProtocol.UUIDs.slotNames: return chrSlotNames
        case DashProtocol.UUIDs.fuelPrices: return chrFuelPrices
        case DashProtocol.UUIDs.auth: return chrAuth
        case DashProtocol.UUIDs.screenConfig: return chrScreenConfig
        case DashProtocol.UUIDs.widgetData: return chrWidgetData
        case DashProtocol.UUIDs.cardLabels: return chrCardLabels
        case DashProtocol.UUIDs.wifiConfig: return chrWifiConfig
        case DashProtocol.UUIDs.cardParams: return chrCardParams
        case DashProtocol.UUIDs.displayConfig: return chrDisplayConfig
        default: return nil
        }
    }

    /// v3: ask the board for its active layout (delivered via
    /// dashCentral(_:didReadScreenConfig:)). No-op on v2 boards.
    func readScreenConfig() {
        guard let p = peripheral, let chr = chrScreenConfig else { return }
        p.readValue(for: chr)
    }

    /// v3 M3: poll WifiStatus (updates also arrive via notify).
    func readWifiScan(_ completion: @escaping (Data?) -> Void) {
        guard let p = peripheral else { completion(nil); return }
        guard let chr = chrWifiScan else {
            // Characteristic missing → the OS is holding a pre-update GATT
            // cache. Re-discover so the retry poll can find it.
            log("⚠️ WifiScan 特徵未見 — 重新讀取 GATT")
            p.discoverServices([CBUUID(string: DashProtocol.UUIDs.service)])
            completion(nil)
            return
        }
        wifiScanCompletion = completion
        p.readValue(for: chr)
    }

    func readWifiStatus() {
        guard let p = peripheral, let chr = chrWifiStatus else { return }
        p.readValue(for: chr)
    }

    /// Ensure we're connected + discovered. Uses a background pending-connect
    /// to the known peripheral (for auto-reconnect when the car powers up) AND
    /// a name-filtered scan in parallel — the scan catches the case where the
    /// peripheral identifier changed (e.g. after bonds were cleared).
    func ensureConnected() {
        guard central.state == .poweredOn else { return }
        if let p = peripheral, p.state == .connected, chrAuth != nil {
            return  // genuinely connected + discovered
        }
        // Adopt a live OS-level connection to our service if one exists…
        let svc = CBUUID(string: DashProtocol.UUIDs.service)
        if let p = central.retrieveConnectedPeripherals(withServices: [svc]).first {
            log("採用已連接嘅 CYD-DASH")
            adoptAndConnect(p)
            return
        }
        // …else register a PERSISTENT pending connect to the known peripheral.
        // Unlike a scan, connect(_:) survives the app being backgrounded/relaunched
        // and reconnects the moment the board is back in range (car powers up).
        if let saved = retrieveSaved() {
            adoptAndConnect(saved)
        }
        // Scan too — catches an identifier change (e.g. bonds were cleared).
        startPairing()
    }

    /// The bonded peripheral by its saved identifier (disconnected is fine).
    private func retrieveSaved() -> CBPeripheral? {
        guard let s = UserDefaults.standard.string(forKey: Self.savedPeripheralKey),
              let uuid = UUID(uuidString: s) else { return nil }
        return central.retrievePeripherals(withIdentifiers: [uuid]).first
    }

    /// Adopt a peripheral and make sure it's connected & (re)discovered.
    private func adoptAndConnect(_ p: CBPeripheral) {
        peripheral = p
        p.delegate = self
        switch p.state {
        case .connected:
            isConnected = true
            log("已連接，發現服務中…")
            p.discoverServices([CBUUID(string: DashProtocol.UUIDs.service)])
        case .connecting:
            break  // already in progress — don't stack connect() calls
        default:
            log("connect() 已排隊（iOS 會喺裝置出現時完成）")
            central.connect(p)
        }
    }

    private func connect(_ p: CBPeripheral) { adoptAndConnect(p) }

    private func log(_ s: String) { delegate?.dashCentral(self, log: s) }
}

extension DashCentral: CBCentralManagerDelegate {
    // iOS relaunched us in the background (or restored on cold start) with our
    // previously-connected board. Re-adopt it so the existing link keeps working
    // without a fresh scan; re-discover services to rebuild every characteristic
    // ref (also covers a GATT change while we were away).
    func centralManager(_ central: CBCentralManager,
                        willRestoreState dict: [String: Any]) {
        guard let peripherals =
                dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral],
              let p = peripherals.first else { return }
        log("背景還原連接")
        peripheral = p
        p.delegate = self
        if p.state == .connected {
            isConnected = true
            p.discoverServices([CBUUID(string: DashProtocol.UUIDs.service)])
        }
        // If it isn't connected, poweredOn → ensureConnected() reconnects below.
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            log("藍牙就緒")
            if autoReconnect { ensureConnected() }
        case .unauthorized: log("藍牙權限被拒")
        case .poweredOff: log("藍牙已關閉")
        default: break
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover p: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let advName = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? p.name
        let svcs = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID]) ?? []
        log("見到裝置 name=\(advName ?? "?") rssi=\(RSSI) svcs=\(svcs.count)")
        let byName = advName?.contains("CYD-DASH") ?? false
        let byUUID = svcs.contains(CBUUID(string: DashProtocol.UUIDs.service))
        guard byName || byUUID else { return }
        central.stopScan()
        UserDefaults.standard.set(p.identifier.uuidString, forKey: Self.savedPeripheralKey)
        log("搵到 CYD-DASH，連接中…")
        adoptAndConnect(p)
    }

    func centralManager(_ central: CBCentralManager, didConnect p: CBPeripheral) {
        isConnected = true
        peripheral = p
        p.delegate = self
        if central.isScanning { central.stopScan() }
        UserDefaults.standard.set(p.identifier.uuidString, forKey: Self.savedPeripheralKey)
        log("已連接，發現服務中…")
        p.discoverServices([CBUUID(string: DashProtocol.UUIDs.service)])
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral p: CBPeripheral,
                        error: Error?) {
        isConnected = false
        chrJourney = nil; chrTimeSync = nil; chrMeters = nil
        chrSlotNames = nil; chrFuelPrices = nil; chrAuth = nil
        chrCommand = nil; chrStatus = nil
        chrScreenConfig = nil; chrWidgetData = nil; chrCardLabels = nil
        chrWifiConfig = nil; chrWifiStatus = nil
        delegate?.dashCentralDisconnected(self)
        if autoReconnect {
            log("已斷線，等待自動重連")
            // Persistent pending reconnect — iOS re-links the moment the board is
            // seen again, even while we're backgrounded/suspended. Scan as backup.
            if let p = peripheral { central.connect(p, options: nil) }
            startPairing()
        } else {
            log("已取消配對，停止自動連接")
        }
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect p: CBPeripheral,
                        error: Error?) {
        log("連接失敗：\(error?.localizedDescription ?? "?")，重試")
        connect(p)
    }
}

extension DashCentral: CBPeripheralDelegate {
    func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        guard let svc = p.services?.first(where: {
            $0.uuid == CBUUID(string: DashProtocol.UUIDs.service)
        }) else { return }
        p.discoverCharacteristics(nil, for: svc)
    }

    /// The board fired Service Changed (its GATT table gained a characteristic
    /// after a firmware update). iOS invalidates the old service objects and
    /// calls this — WITHOUT re-discovering, every stored characteristic ref is
    /// dead and new characteristics (e.g. WifiScan) are never found.
    func peripheral(_ p: CBPeripheral, didModifyServices invalidatedServices: [CBService]) {
        log("GATT 有變 — 重新讀取特徵")
        p.discoverServices([CBUUID(string: DashProtocol.UUIDs.service)])
    }

    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor service: CBService,
                    error: Error?) {
        for chr in service.characteristics ?? [] {
            switch chr.uuid.uuidString {
            case DashProtocol.UUIDs.journey: chrJourney = chr
            case DashProtocol.UUIDs.timeSync: chrTimeSync = chr
            case DashProtocol.UUIDs.meters: chrMeters = chr
            case DashProtocol.UUIDs.slotNames: chrSlotNames = chr
            case DashProtocol.UUIDs.fuelPrices: chrFuelPrices = chr
            case DashProtocol.UUIDs.auth: chrAuth = chr
            case DashProtocol.UUIDs.screenConfig: chrScreenConfig = chr
            case DashProtocol.UUIDs.widgetData: chrWidgetData = chr
            case DashProtocol.UUIDs.cardLabels: chrCardLabels = chr
            case DashProtocol.UUIDs.wifiConfig: chrWifiConfig = chr
            case DashProtocol.UUIDs.displayConfig: chrDisplayConfig = chr
            case DashProtocol.UUIDs.wifiScan: chrWifiScan = chr
            case DashProtocol.UUIDs.cardParams: chrCardParams = chr
            case DashProtocol.UUIDs.wifiStatus:
                chrWifiStatus = chr
                p.setNotifyValue(true, for: chr)
            case DashProtocol.UUIDs.command:
                chrCommand = chr
                p.setNotifyValue(true, for: chr)
            case DashProtocol.UUIDs.status:
                chrStatus = chr
            default: break
            }
        }
        // Authorise FIRST (writes are FIFO, so this lands before any data
        // write), then read Status to trigger the ready → push sequence.
        writeAuthToken()
        if let st = chrStatus { p.readValue(for: st) }
    }

    /// Write the stored pairing token to the Auth characteristic. No-op (but
    /// logged) if the app hasn't been enrolled via the QR deep link yet.
    func writeAuthToken() {
        guard let token = PairingToken.data else {
            log("未有配對 token — 請掃描顯示屏 QR")
            return
        }
        guard let p = peripheral, let chr = chrAuth else { return }
        p.writeValue(token, for: chr, type: .withResponse)
        log("已提交配對 token")
    }

    func peripheral(_ p: CBPeripheral, didUpdateValueFor chr: CBCharacteristic, error: Error?) {
        guard error == nil, let data = chr.value else { return }
        switch chr.uuid.uuidString {
        case DashProtocol.UUIDs.status:
            lastStatus = DashProtocol.decodeStatus(data)
            if let s = lastStatus {
                log("裝置 fw \(s.fwMajor).\(s.fwMinor) proto \(s.protocolVersion)")
                if s.protocolVersion < 2 || s.protocolVersion > 4 {
                    // Nonsense Status = iOS is reading a stale attribute-handle
                    // cache from an older firmware's GATT table. Data is
                    // untrustworthy until the OS re-discovers.
                    log("⚠️ 讀到亂碼狀態 — iOS 藍牙快取過期。請去 設定→藍牙 忘記"
                        + " CYD-DASH，再喺 App 重新掃 QR 配對")
                    lastStatus = nil
                } else if s.protocolVersion < 3 {
                    // Legacy data still flows (v2 layouts unchanged) — only the
                    // v3 extras are gated off.
                    log("⚠️ 顯示屏 firmware 係 v2 — 版面自訂需要更新 firmware")
                } else if s.protocolVersion > DashProtocol.protocolVersion {
                    log("⚠️ 顯示屏協議較新，請更新 App")
                }
            }
            delegate?.dashCentralReady(self, status: lastStatus)
        case DashProtocol.UUIDs.screenConfig:
            delegate?.dashCentral(self, didReadScreenConfig: data)
        case DashProtocol.UUIDs.wifiScan:
            wifiScanCompletion?(data)
            wifiScanCompletion = nil
        case DashProtocol.UUIDs.wifiStatus:
            if let s = DashProtocol.decodeWifiStatus(data) {
                delegate?.dashCentral(self, didUpdateWifiStatus: s)
            }
        case DashProtocol.UUIDs.command:
            if let op = data.first.flatMap(DashProtocol.Opcode.init(rawValue:)) {
                delegate?.dashCentral(self, didReceiveOpcode: op)
            }
        default: break
        }
    }
}
