// Payload encoders — normative spec: docs/ble-protocol.md (PROTOCOL_VERSION 3)
// Mirrors firmware/src/ble/protocol.h. All integers little-endian.
//
// Version bytes are a LAYOUT GENERATION, not the app protocol version: the
// five v2 payloads kept their byte layout and still carry ver 2 (so a v2
// board accepts them unchanged); payloads introduced in v3 carry ver 3.
// Status.protocolVersion reports the board's app protocol (2 or 3) — v3-only
// features must be gated on it.
import Foundation

enum DashProtocol {
    static let protocolVersion: UInt8 = 3
    /// Version byte of the unchanged v2 payload layouts (see header comment).
    static let legacyLayoutVersion: UInt8 = 2

    enum UUIDs {
        static let service = "9A3F0001-6D2C-4C8A-9B4E-1F2E3D4C5B6A"
        static let journey = "9A3F0002-6D2C-4C8A-9B4E-1F2E3D4C5B6A"
        static let timeSync = "9A3F0003-6D2C-4C8A-9B4E-1F2E3D4C5B6A"
        static let meters = "9A3F0004-6D2C-4C8A-9B4E-1F2E3D4C5B6A"
        static let command = "9A3F0005-6D2C-4C8A-9B4E-1F2E3D4C5B6A"
        static let status = "9A3F0006-6D2C-4C8A-9B4E-1F2E3D4C5B6A"
        static let slotNames = "9A3F0008-6D2C-4C8A-9B4E-1F2E3D4C5B6A"
        static let fuelPrices = "9A3F0009-6D2C-4C8A-9B4E-1F2E3D4C5B6A"
        static let auth = "9A3F000A-6D2C-4C8A-9B4E-1F2E3D4C5B6A"
        // Protocol v3
        static let screenConfig = "9A3F000B-6D2C-4C8A-9B4E-1F2E3D4C5B6A"
        static let widgetData = "9A3F000C-6D2C-4C8A-9B4E-1F2E3D4C5B6A"
        static let cardLabels = "9A3F000D-6D2C-4C8A-9B4E-1F2E3D4C5B6A"
        static let wifiConfig = "9A3F000E-6D2C-4C8A-9B4E-1F2E3D4C5B6A"
        static let wifiStatus = "9A3F000F-6D2C-4C8A-9B4E-1F2E3D4C5B6A"
        static let displayConfig = "9A3F0010-6D2C-4C8A-9B4E-1F2E3D4C5B6A"
        static let wifiScan = "9A3F0011-6D2C-4C8A-9B4E-1F2E3D4C5B6A"
        static let cardParams = "9A3F0012-6D2C-4C8A-9B4E-1F2E3D4C5B6A"
    }

    static let cardParamMaxBytes = 48

    /// Screen orientation the board can be rotated to (mirrors firmware
    /// ui::Orientation). rawValue is the wire byte.
    enum Orientation: UInt8, CaseIterable {
        case landscape = 0
        case portrait = 1
        case landscapeFlipped = 2
        case portraitFlipped = 3

        var label: String {
            switch self {
            case .landscape: return "橫向"
            case .portrait: return "直向"
            case .landscapeFlipped: return "橫向（倒轉）"
            case .portraitFlipped: return "直向（倒轉）"
            }
        }
    }

    /// DisplayConfig payload: [ver=3, orientation].
    static func encodeDisplayConfig(_ orient: Orientation) -> Data {
        Data([protocolVersion, orient.rawValue])
    }

    enum Opcode: UInt8 {
        case metersRefresh = 0x01
        case journeyTick = 0x02
        case fullResync = 0x03
        case needPair = 0x04  // connection unauthorised — present the pairing token / scan QR
    }

    // Journey minutes sentinels
    static let minutesNA: UInt8 = 0xFF
    static let minutesCongestion: UInt8 = 0xFE
    static let minutesClosed: UInt8 = 0xFD

    // Fixed harbour slots 1-6; slots 7-9 user-configurable (SlotConfig)
    static let fixedSlots: [(slot: UInt8, location: String, destination: String)] = [
        (1, "H2", "CH"), (2, "H2", "EH"), (3, "H2", "WH"),
        (4, "K03", "CH"), (5, "K03", "EH"), (6, "K03", "WH"),
    ]

    struct JourneyEntry {
        let slot: UInt8
        let minutes: UInt8
        let colour: UInt8
    }

    struct MeterGroup {
        let name: String     // Chinese street name (Street_tc)
        let distM: UInt16
        let vacant: UInt8
        let total: UInt8
        let lpp: UInt8       // minutes 30/60/120, 0 unknown
    }

    struct DeviceStatus {
        let protocolVersion: UInt8
        let fwMajor: UInt8
        let fwMinor: UInt8
        let uptimeS: UInt32
        let journeyAgeS: UInt16
        let metersAgeS: UInt16
    }

    // MARK: Encoders

    /// sunPHFlags bits 0-3: today / +1 / +2 / +3 days (HK local) use Sun/PH schedule.
    static func encodeTimeSync(now: Date = Date(), sunPHFlags: UInt8) -> Data {
        var d = Data([legacyLayoutVersion])
        d.appendLE(UInt32(now.timeIntervalSince1970))
        d.appendLE(UInt16(bitPattern: 480))  // HK = UTC+8
        d.append(sunPHFlags & 0x0F)
        return d
    }

    static func encodeJourney(captureEpoch: UInt32, entries: [JourneyEntry]) -> Data {
        var d = Data([legacyLayoutVersion])
        d.appendLE(captureEpoch)
        d.append(UInt8(entries.count))
        for e in entries.prefix(12) {
            d.append(contentsOf: [e.slot, e.minutes, e.colour])
        }
        return d
    }

    static func encodeMeters(fetchEpoch: UInt32, status: UInt8, groups: [MeterGroup]) -> Data {
        var d = Data([legacyLayoutVersion])
        d.appendLE(fetchEpoch)
        d.append(status)
        let capped = groups.prefix(4)
        d.append(UInt8(capped.count))
        for g in capped {
            // 12 chars keeps CJK names ≤36 bytes and never splits a character
            let name = Data(String(g.name.prefix(12)).utf8)
            d.appendLE(g.distM)
            d.append(g.vacant)
            d.append(g.total)
            d.append(g.lpp)
            d.append(UInt8(name.count))
            d.append(name)
        }
        return d
    }

    static func encodeSlotNames(_ names: [(slot: UInt8, name: String)]) -> Data {
        var d = Data([legacyLayoutVersion])
        let capped = names.prefix(12)
        d.append(UInt8(capped.count))
        for e in capped {
            let name = Data(String(e.name.prefix(8)).utf8)  // ≤24 bytes
            d.append(e.slot)
            d.append(UInt8(name.count))
            d.append(name)
        }
        return d
    }

    /// cents[brand][type], 5 brands × 3 types; nil → 0xFFFF.
    static func encodeFuelPrices(fetchEpoch: UInt32, cents: [[UInt16?]]) -> Data {
        var d = Data([legacyLayoutVersion])
        d.appendLE(fetchEpoch)
        for b in 0..<5 {
            for t in 0..<3 {
                let v = (b < cents.count && t < cents[b].count) ? (cents[b][t] ?? 0xFFFF) : 0xFFFF
                d.appendLE(v)
            }
        }
        return d
    }

    // MARK: Protocol v3 — screen layout + generic widget data

    // Card type ids (registry) — mirror firmware proto::CardType.
    enum CardWire {
        static let none: UInt8 = 0x00
        static let tunnel: UInt8 = 0x01
        static let route: UInt8 = 0x02
        static let meters: UInt8 = 0x03
        static let fuel: UInt8 = 0x04
        static let weather: UInt8 = 0x10
        static let aqhi: UInt8 = 0x11
        static let tide: UInt8 = 0x12
        static let hospital: UInt8 = 0x13
        static let transit: UInt8 = 0x14
        static let carpark: UInt8 = 0x15
        static let beach: UInt8 = 0x16
        static let hsi: UInt8 = 0x17
        static let fx: UInt8 = 0x18
        static let holiday: UInt8 = 0x19
        static let transitBoard: UInt8 = 0x1A
        static let mtrBoard: UInt8 = 0x1B
        static let weatherSkin: UInt8 = 0x1C
        static let tollSkin: UInt8 = 0x1D
        static let clockSkin: UInt8 = 0x1E
        static let tideSkin: UInt8 = 0x1F
        static let trafficNews: UInt8 = 0x20
    }

    /// MTR line code → colour index for the MtrBoard skin, packed into the
    /// transit flags byte's high nibble (see firmware proto::kTransitLineShift).
    /// Order MUST mirror the firmware card_mtr_board.cpp kLines[] table.
    static func mtrLineIndex(_ code: String) -> UInt8 {
        switch code {
        case "TWL": return 0  // 荃灣綫
        case "KTL": return 1  // 觀塘綫
        case "ISL": return 2  // 港島綫
        case "TKL": return 3  // 將軍澳綫
        case "TCL": return 4  // 東涌綫
        case "TML": return 5  // 屯馬綫
        case "EAL": return 6  // 東鐵綫
        case "SIL": return 7  // 南港島綫
        case "AEL": return 8  // 機場快綫
        case "DRL": return 9  // 迪士尼綫
        default: return 0
        }
    }

    static let maxPages = 6
    static let cardsPerPage = 3
    static let cardLabelMaxBytes = 96     // ≤32 CJK: bus dest, or a scrolling traffic headline
    static let widgetPayloadMaxBytes = 20
    static let maxWritePayload = 180      // hard cap for every characteristic write

    // Transit ETA sentinels (mirror proto::kEta*)
    static let etaNA: UInt8 = 0xFF
    static let etaArriving: UInt8 = 0xFE
    static let etaNoService: UInt8 = 0xFD
    static let holidayNone: UInt8 = 0xFF

    struct ScreenPagePayload: Equatable {
        var large: Bool
        /// Split large page: two skins stacked top/bottom (slots 0 + 1).
        var split: Bool = false
        /// Exactly cardsPerPage slots; (type .none, inst 0) = empty. A large
        /// page uses slot 0 only; a split page uses slots 0 (top) + 1 (bottom).
        var types: [UInt8]
        var insts: [UInt8]
    }

    /// 2 + 7·N bytes, N ≤ 6 → max 44 bytes; always a single write.
    static func encodeScreenConfig(_ pages: [ScreenPagePayload]) -> Data {
        var d = Data([protocolVersion])
        let capped = pages.prefix(maxPages)
        d.append(UInt8(capped.count))
        for p in capped {
            d.append((p.large ? 0x01 : 0x00) | (p.split ? 0x02 : 0x00))
            for i in 0..<cardsPerPage {
                d.append(i < p.types.count ? p.types[i] : CardWire.none)
                d.append(i < p.insts.count ? p.insts[i] : 0)
            }
        }
        return d
    }

    static func decodeScreenConfig(_ d: Data) -> [ScreenPagePayload]? {
        let b = [UInt8](d)
        guard b.count >= 2, b[0] == protocolVersion else { return nil }
        let count = Int(b[1])
        guard count >= 1, count <= maxPages, b.count >= 2 + count * 7 else { return nil }
        var pages: [ScreenPagePayload] = []
        for p in 0..<count {
            let e = 2 + p * 7
            pages.append(ScreenPagePayload(
                large: b[e] & 0x01 != 0,
                types: [b[e + 1], b[e + 3], b[e + 5]],
                insts: [b[e + 2], b[e + 4], b[e + 6]]))
        }
        return pages
    }

    /// CardLabels entries, auto-chunked into ≤180-byte writes (the board
    /// merges consecutive writes by (type, instance)).
    static func encodeCardLabels(_ labels: [(type: UInt8, inst: UInt8, label: String)]) -> [Data] {
        var writes: [Data] = []
        var current = Data([protocolVersion, 0])
        var count = 0
        func flush() {
            guard count > 0 else { return }
            current[1] = UInt8(count)
            writes.append(current)
            current = Data([protocolVersion, 0])
            count = 0
        }
        for l in labels {
            // Truncate to cardLabelMaxBytes without splitting a UTF-8 character
            // (the board rejects a whole write whose label exceeds the cap).
            var name = Data()
            for ch in l.label {
                let cb = Data(ch.utf8)
                if name.count + cb.count > cardLabelMaxBytes { break }
                name.append(cb)
            }
            if current.count + 3 + name.count > maxWritePayload { flush() }
            current.append(contentsOf: [l.type, l.inst, UInt8(name.count)])
            current.append(name)
            count += 1
        }
        flush()
        return writes
    }

    /// Same wire shape as CardLabels, for home-mode fetch params (ASCII, ≤48 B).
    static func encodeCardParams(_ items: [(type: UInt8, inst: UInt8, params: String)]) -> [Data] {
        var writes: [Data] = []
        var current = Data([protocolVersion, 0])
        var count = 0
        func flush() {
            guard count > 0 else { return }
            current[1] = UInt8(count)
            writes.append(current)
            current = Data([protocolVersion, 0])
            count = 0
        }
        for it in items {
            let p = Data(it.params.utf8.prefix(cardParamMaxBytes))
            if current.count + 3 + p.count > maxWritePayload { flush() }
            current.append(contentsOf: [it.type, it.inst, UInt8(p.count)])
            current.append(p)
            count += 1
        }
        flush()
        return writes
    }

    struct WidgetRecord {
        let type: UInt8
        let inst: UInt8
        let payload: Data   // ≤ widgetPayloadMaxBytes
    }

    /// TLV records, auto-split into self-contained ≤180-byte batches.
    static func encodeWidgetBatch(_ records: [WidgetRecord]) -> [Data] {
        var writes: [Data] = []
        var current = Data([protocolVersion, 0])
        var count = 0
        func flush() {
            guard count > 0 else { return }
            current[1] = UInt8(count)
            writes.append(current)
            current = Data([protocolVersion, 0])
            count = 0
        }
        for r in records {
            let p = r.payload.prefix(Int(widgetPayloadMaxBytes))
            if current.count + 3 + p.count > maxWritePayload { flush() }
            current.append(contentsOf: [r.type, r.inst, UInt8(p.count)])
            current.append(p)
            count += 1
        }
        flush()
        return writes
    }

    // MARK: v3 per-type TLV payloads (docs/ble-protocol.md §WidgetData)

    static func weatherPayload(tempC: Int8, rhPct: UInt8, icon: UInt8, warnMask: UInt16,
                               uvX10: UInt8, tmax: Int8, tmin: Int8) -> Data {
        var d = Data([UInt8(bitPattern: tempC), rhPct, icon])
        d.appendLE(warnMask)
        d.append(contentsOf: [uvX10, UInt8(bitPattern: tmax), UInt8(bitPattern: tmin)])
        return d
    }

    static func aqhiPayload(generalBand: UInt8, roadsideBand: UInt8, risk: UInt8) -> Data {
        Data([generalBand, roadsideBand, risk, 0])
    }

    /// Two events (next high/low); minOfDay is HK-local, ≥1440 = tomorrow.
    static func tidePayload(_ events: [(kind: UInt8, minOfDay: UInt16, heightDm: UInt8)]) -> Data {
        var d = Data()
        for e in events.prefix(2) {
            d.append(e.kind)
            d.appendLE(e.minOfDay)
            d.append(e.heightDm)
        }
        return d
    }

    static func hospitalPayload(waitBand: UInt8) -> Data { Data([waitBand, 0]) }

    static func transitPayload(eta1: UInt8, eta2: UInt8, eta3: UInt8, flags: UInt8) -> Data {
        Data([eta1, eta2, eta3, flags])
    }

    static func carparkPayload(vacant: UInt16, total: UInt16, flags: UInt8) -> Data {
        var d = Data()
        d.appendLE(vacant)
        d.appendLE(total)
        d.append(flags)
        return d
    }

    static func beachPayload(grade: UInt8) -> Data { Data([grade, 0]) }

    static func hsiPayload(levelX100: UInt32, changeBp: Int16, flags: UInt8) -> Data {
        var d = Data()
        d.appendLE(levelX100)
        d.appendLE(UInt16(bitPattern: changeBp))
        d.append(flags)
        return d
    }

    /// Up to 3 pairs; rate ×10000. Pair codes: 1 USD 2 CNY 3 EUR 4 GBP
    /// 5 JPY(per 100) 6 AUD 7 SGD 8 TWD.
    static func fxPayload(_ pairs: [(code: UInt8, rateX10000: UInt32)]) -> Data {
        var d = Data([UInt8(min(pairs.count, 3))])
        for p in pairs.prefix(3) {
            d.append(p.code)
            d.appendLE(p.rateX10000)
        }
        return d
    }

    /// name must be the SHORT holiday vocab (≤5 CJK chars → ≤15 bytes; the
    /// 16px font subset bakes exactly these strings).
    static func holidayPayload(daysUntil: UInt8, month: UInt8, day: UInt8, name: String) -> Data {
        let n = Data(String(name.prefix(5)).utf8)
        var d = Data([daysUntil, month, day, UInt8(n.count)])
        d.append(n)
        return d
    }

    // MARK: v3 WiFi provisioning (M3)

    enum WifiAction: UInt8 {
        case storeJoinNtp = 1   // save credentials + live join test + NTP
        case ota = 2            // reboot into net-mode and run OTA
        case forget = 3
        case joinNtpOnly = 4
        case homeMode = 5       // 家用: board fetches HK open-data itself over WiFi
        case carMode = 6        // 車用: phone is the bridge (stop autonomous fetch)
        case scan = 7           // scan nearby WiFi (read the list from wifiScan)
    }

    /// WifiScan read: [ver, ready(0/1), count, then per SSID: len + UTF-8].
    /// Returns nil while still scanning; else the found SSID names.
    static func decodeWifiScan(_ d: Data) -> [String]? {
        let b = [UInt8](d)
        guard b.count >= 3, b[0] == protocolVersion else { return nil }
        if b[1] == 0 { return nil }  // not ready yet
        var out: [String] = []
        var i = 3
        let count = Int(b[2])
        while out.count < count, i < b.count {
            let len = Int(b[i]); i += 1
            guard i + len <= b.count else { break }
            if let s = String(bytes: b[i..<i + len], encoding: .utf8) { out.append(s) }
            i += len
        }
        return out
    }

    struct WifiStatus: Equatable {
        let state: UInt8        // see docs/ble-protocol.md §WifiStatus
        let rssi: Int8
        let failReason: UInt8
        let ip: UInt32
        let otaProgress: UInt8
        let availMajor: UInt8   // 0xFF unknown
        let availMinor: UInt8
        let hasCredentials: Bool
        let ntpThisBoot: Bool
    }

    /// ssid/pass empty = use the board's stored credentials (actions 2/4).
    static func encodeWifiConfig(action: WifiAction, ssid: String = "",
                                 pass: String = "") -> Data {
        let s = Data(ssid.utf8.prefix(32))
        let p = Data(pass.utf8.prefix(63))
        var d = Data([protocolVersion, action.rawValue, UInt8(s.count), UInt8(p.count)])
        d.append(s)
        d.append(p)
        return d
    }

    static func decodeWifiStatus(_ d: Data) -> WifiStatus? {
        guard d.count >= 12 else { return nil }
        let b = [UInt8](d)
        guard b[0] == protocolVersion else { return nil }
        return WifiStatus(
            state: b[1], rssi: Int8(bitPattern: b[2]), failReason: b[3],
            ip: UInt32(b[4]) | UInt32(b[5]) << 8 | UInt32(b[6]) << 16 | UInt32(b[7]) << 24,
            otaProgress: b[8], availMajor: b[9], availMinor: b[10],
            hasCredentials: b[11] & 0x01 != 0, ntpThisBoot: b[11] & 0x02 != 0)
    }

    static func decodeStatus(_ d: Data) -> DeviceStatus? {
        guard d.count >= 12 else { return nil }
        let b = [UInt8](d)
        return DeviceStatus(
            protocolVersion: b[0], fwMajor: b[1], fwMinor: b[2],
            uptimeS: UInt32(b[4]) | UInt32(b[5]) << 8 | UInt32(b[6]) << 16 | UInt32(b[7]) << 24,
            journeyAgeS: UInt16(b[8]) | UInt16(b[9]) << 8,
            metersAgeS: UInt16(b[10]) | UInt16(b[11]) << 8)
    }
}

extension Data {
    mutating func appendLE(_ v: UInt32) {
        append(contentsOf: [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF),
                            UInt8((v >> 16) & 0xFF), UInt8((v >> 24) & 0xFF)])
    }
    mutating func appendLE(_ v: UInt16) {
        append(contentsOf: [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)])
    }
}
