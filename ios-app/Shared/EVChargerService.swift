// 公眾電動車充電站 — EPD/EMSD real-time availability feed. One JSON carries all
// ~970 public charging locations with coordinates, charger counts by speed, live
// available count and opening hours. Powers the 充電 layer on the parking map.
import Foundation

final class EVChargerService {
    static let url = URL(
        string: "https://ev-charger.epd.gov.hk/resource/ev_charger_avail/evca_ver_1_0.json")!
    private static let cacheKey = "evChargers"
    private static let fetchedAtKey = "evChargersFetchedAt"

    struct Charger: Codable, Equatable, Identifiable {
        var id: Int
        var nameTc: String
        var nameEn: String
        var addressTc: String
        var lat: Double
        var lng: Double
        var total: Int?         // numOfCharger (nil when missing/invalid)
        var available: Int?     // availableCharger (nil when missing; 0 = explicitly full)
        var openingHoursCh: String
        var typesTc: String     // e.g. "中速×29、快速×2"

        enum State: Equatable { case free, full, unknown }
        var state: State {
            guard let available, available >= 0 else { return .unknown }
            if let total {
                guard total > 0 else { return .unknown }
                return available > 0 ? .free : .full
            }
            return available > 0 ? .free : .unknown
        }

        /// Human-readable availability string distinguishing unknown from zero.
        var availabilityText: String {
            switch state {
            case .unknown:
                if let total, total > 0 {
                    return "冇即時資料（共 \(total) 支）"
                }
                return "冇即時資料"
            case .full:
                if let total, total > 0 {
                    return "可用 0 / \(total)"
                }
                return "已滿"
            case .free:
                let avail = available ?? 0
                if let total, total > 0 {
                    return "可用 \(avail) / \(total)"
                }
                return "可用 \(avail)"
            }
        }
    }

    private(set) var chargers: [Charger] = []
    private(set) var fetchedAt: Date?

    init() {
        if let data = AppGroup.defaults.data(forKey: Self.cacheKey),
           let cached = try? JSONDecoder().decode([Charger].self, from: data) {
            chargers = cached
        }
        let t = AppGroup.defaults.double(forKey: Self.fetchedAtKey)
        if t > 0 { fetchedAt = Date(timeIntervalSince1970: t) }
    }

    var ageMinutes: Double { fetchedAt.map { -$0.timeIntervalSinceNow / 60 } ?? .infinity }

    @discardableResult
    func refreshIfStale() async -> Bool {
        guard ageMinutes > 2 || chargers.isEmpty else { return true }
        var req = URLRequest(url: Self.url)
        req.timeoutInterval = 20
        req.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let parsed = Self.parse(data) else { return !chargers.isEmpty }
        chargers = parsed
        fetchedAt = Date()
        if let encoded = try? JSONEncoder().encode(parsed) {
            AppGroup.defaults.set(encoded, forKey: Self.cacheKey)
        }
        AppGroup.defaults.set(fetchedAt!.timeIntervalSince1970, forKey: Self.fetchedAtKey)
        return true
    }

    /// {"data":[{"id":1,"carParkCName":"北角政府合署","location":{"lat":..,"lng":..},
    ///   "numOfCharger":29,"availableCharger":0,"openingHoursCh":"…",
    ///   "chargerTotalByCombinations":[{"typeCName":"中速充電器 (<20kW )","numOfCharger":29,...}]}]}
    static func parse(_ data: Data) -> [Charger]? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = root["data"] as? [[String: Any]], !rows.isEmpty else { return nil }
        var out: [Charger] = []
        for row in rows {
            guard let id = row["id"] as? Int,
                  let loc = row["location"] as? [String: Any],
                  let lat = doubleValue(loc["lat"]), let lng = doubleValue(loc["lng"]),
                  lat != 0, lng != 0 else { continue }
            out.append(Charger(
                id: id,
                nameTc: (row["carParkCName"] as? String) ?? (row["carParkEName"] as? String) ?? "充電站",
                nameEn: (row["carParkEName"] as? String) ?? "",
                addressTc: (row["carParkCAddress"] as? String) ?? "",
                lat: lat, lng: lng,
                total: nonNegativeIntValue(row["numOfCharger"]),
                available: nonNegativeIntValue(row["availableCharger"]),
                openingHoursCh: (row["openingHoursCh"] as? String) ?? "",
                typesTc: typesSummary(row["chargerTotalByCombinations"])))
        }
        return out.isEmpty ? nil : out
    }

    /// Condense the type breakdown into "中速×29、快速×2".
    private static func typesSummary(_ any: Any?) -> String {
        guard let combos = any as? [[String: Any]] else { return "" }
        var parts: [String] = []
        for c in combos {
            let name = (c["typeCName"] as? String) ?? ""
            let n = nonNegativeIntValue(c["numOfCharger"]) ?? 0
            guard n > 0 else { continue }
            let speed = name.contains("超快") ? "超快"
                : name.contains("快速") ? "快速"
                : name.contains("中速") ? "中速"
                : name.contains("標準") ? "標準" : "其他"
            parts.append("\(speed)×\(n)")
        }
        return parts.joined(separator: "、")
    }

    /// Parses a non-negative integer count while preserving missing, null,
    /// boolean, negative (-1 sentinel), and non-numeric values as `nil`.
    private static func nonNegativeIntValue(_ any: Any?) -> Int? {
        guard let any, !(any is NSNull) else { return nil }
        if let num = any as? NSNumber {
            if CFGetTypeID(num) == CFBooleanGetTypeID() { return nil }
            let d = num.doubleValue
            guard d.isFinite, d >= 0 else { return nil }
            return Int(d)
        }
        if let s = any as? String {
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, let v = Int(trimmed), v >= 0 else { return nil }
            return v
        }
        return nil
    }
    private static func doubleValue(_ any: Any?) -> Double? {
        guard let any, !(any is NSNull) else { return nil }
        if let num = any as? NSNumber {
            if CFGetTypeID(num) == CFBooleanGetTypeID() { return nil }
            let d = num.doubleValue
            return d.isFinite ? d : nil
        }
        if let s = any as? String {
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let d = Double(trimmed), d.isFinite else { return nil }
            return d
        }
        return nil
    }
}
