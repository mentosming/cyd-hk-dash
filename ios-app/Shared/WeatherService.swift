// HKO open data: current weather (rhrread) + warnings (warnsum) + 9-day
// forecast (fnd, for today's max/min). Cached in the App Group so the board
// push works offline. Produces the 8-byte Weather TLV payload fields.
import Foundation

final class WeatherService {
    static let rhrreadURL = URL(
        string: "https://data.weather.gov.hk/weatherAPI/opendata/weather.php?dataType=rhrread&lang=tc")!
    static let warnsumURL = URL(
        string: "https://data.weather.gov.hk/weatherAPI/opendata/weather.php?dataType=warnsum&lang=tc")!
    static let fndURL = URL(
        string: "https://data.weather.gov.hk/weatherAPI/opendata/weather.php?dataType=fnd&lang=tc")!
    private static let cacheKey = "weatherSnapshot"   // [String: Int]
    private static let fetchedAtKey = "weatherFetchedAt"

    struct Snapshot: Equatable {
        var tempC: Int8 = 0
        var rhPct: UInt8 = 0
        var icon: UInt8 = 0
        var warnMask: UInt16 = 0
        var uvX10: UInt8 = 0xFF
        var tmax: Int8 = 0
        var tmin: Int8 = 0
    }

    private(set) var snapshot: Snapshot?
    private(set) var fetchedAt: Date?

    init() {
        if let d = AppGroup.defaults.dictionary(forKey: Self.cacheKey) as? [String: Int] {
            snapshot = Snapshot(
                tempC: Int8(clamping: d["t"] ?? 0), rhPct: UInt8(clamping: d["rh"] ?? 0),
                icon: UInt8(clamping: d["ic"] ?? 0), warnMask: UInt16(clamping: d["wm"] ?? 0),
                uvX10: UInt8(clamping: d["uv"] ?? 0xFF), tmax: Int8(clamping: d["tx"] ?? 0),
                tmin: Int8(clamping: d["tn"] ?? 0))
        }
        let t = AppGroup.defaults.double(forKey: Self.fetchedAtKey)
        if t > 0 { fetchedAt = Date(timeIntervalSince1970: t) }
    }

    var ageMinutes: Double { fetchedAt.map { -$0.timeIntervalSinceNow / 60 } ?? .infinity }

    @discardableResult
    func refreshIfStale() async -> Bool {
        guard ageMinutes > 10 || snapshot == nil else { return true }
        // rhrread is the core; warnings/forecast are best-effort extras
        guard let cur = await Self.fetch(Self.rhrreadURL) else { return snapshot != nil }
        var s = Self.parseCurrent(cur) ?? Snapshot()
        if let warn = await Self.fetch(Self.warnsumURL) {
            s.warnMask = Self.parseWarnings(warn)
        }
        if let fnd = await Self.fetch(Self.fndURL), let (tx, tn) = Self.parseForecast(fnd) {
            s.tmax = tx
            s.tmin = tn
        }
        snapshot = s
        fetchedAt = Date()
        AppGroup.defaults.set(
            ["t": Int(s.tempC), "rh": Int(s.rhPct), "ic": Int(s.icon), "wm": Int(s.warnMask),
             "uv": Int(s.uvX10), "tx": Int(s.tmax), "tn": Int(s.tmin)],
            forKey: Self.cacheKey)
        AppGroup.defaults.set(fetchedAt!.timeIntervalSince1970, forKey: Self.fetchedAtKey)
        return true
    }

    private static func fetch(_ url: URL) async -> Data? {
        var req = URLRequest(url: url)
        req.timeoutInterval = 15
        return try? await URLSession.shared.data(for: req).0
    }

    /// rhrread: temperature.data[] (prefer 香港天文台), humidity.data[0], icon[0], uvindex
    static func parseCurrent(_ data: Data) -> Snapshot? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        var s = Snapshot()
        if let temp = root["temperature"] as? [String: Any],
           let entries = temp["data"] as? [[String: Any]] {
            let hko = entries.first { ($0["place"] as? String) == "香港天文台" } ?? entries.first
            if let v = hko?["value"] as? Int { s.tempC = Int8(clamping: v) }
            else if let v = hko?["value"] as? Double { s.tempC = Int8(clamping: Int(v.rounded())) }
        }
        if let hum = root["humidity"] as? [String: Any],
           let entries = hum["data"] as? [[String: Any]],
           let v = entries.first?["value"] as? Int {
            s.rhPct = UInt8(clamping: v)
        }
        if let icons = root["icon"] as? [Int], let i = icons.first {
            s.icon = UInt8(clamping: i)
        }
        if let uv = root["uvindex"] as? [String: Any],
           let entries = uv["data"] as? [[String: Any]] {
            if let v = entries.first?["value"] as? Double {
                s.uvX10 = UInt8(clamping: Int((v * 10).rounded()))
            } else if let v = entries.first?["value"] as? Int {
                s.uvX10 = UInt8(clamping: v * 10)
            }
        }
        return s
    }

    /// warnsum: {"WTCSGNL":{"code":"TC3",...},"WRAIN":{"code":"WRAINA"},...}
    /// Bit layout per docs/ble-protocol.md §Weather.
    static func parseWarnings(_ data: Data) -> UInt16 {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return 0 }
        var mask: UInt16 = 0
        func active(_ w: [String: Any]) -> Bool {
            (w["actionCode"] as? String) != "CANCEL"
        }
        for (key, value) in root {
            guard let w = value as? [String: Any], active(w) else { continue }
            let code = (w["code"] as? String) ?? ""
            switch key {
            case "WTCSGNL":
                if code.hasPrefix("TC1") { mask |= 1 << 0 }
                else if code.hasPrefix("TC3") { mask |= 1 << 1 }
                else if code.hasPrefix("TC8") { mask |= 1 << 2 }
                else if code.hasPrefix("TC9") { mask |= 1 << 3 }
                else if code.hasPrefix("TC10") { mask |= 1 << 4 }
            case "WRAIN":
                if code == "WRAINA" { mask |= 1 << 5 }
                else if code == "WRAINR" { mask |= 1 << 6 }
                else if code == "WRAINB" { mask |= 1 << 7 }
            case "WTS": mask |= 1 << 8
            case "WMSGNL": mask |= 1 << 9
            case "WCOLD": mask |= 1 << 10
            case "WHOT": mask |= 1 << 11
            case "WFROST": mask |= 1 << 12
            case "WFIRE": mask |= 1 << 13
            case "WL", "WFNTSA": mask |= 1 << 14
            case "WTMW": mask |= 1 << 15
            default: break
            }
        }
        return mask
    }

    /// fnd: weatherForecast[0].forecastMaxtemp/Mintemp.value = today's range
    static func parseForecast(_ data: Data) -> (tmax: Int8, tmin: Int8)? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let days = root["weatherForecast"] as? [[String: Any]],
              let today = days.first,
              let maxT = (today["forecastMaxtemp"] as? [String: Any])?["value"] as? Int,
              let minT = (today["forecastMintemp"] as? [String: Any])?["value"] as? Int
        else { return nil }
        return (Int8(clamping: maxT), Int8(clamping: minT))
    }
}
