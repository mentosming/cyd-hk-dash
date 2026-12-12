// 醫管局急症室等候時間 (aedwtdata2, 2025-10 format) — per-hospital category
// 4/5 (non-urgent) median wait, banded 1..7 for the 2-byte Hospital TLV.
import Foundation

final class HospitalService {
    static let url = URL(string: "https://www.ha.org.hk/opendata/aed/aedwtdata2-tc.json")!
    private static let cacheKey = "aedWaitBands"      // [hospName: band]
    private static let fetchedAtKey = "aedFetchedAt"

    /// A&E hospitals (TC names as they appear in the feed).
    static let hospitals = [
        "雅麗氏何妙齡那打素醫院", "明愛醫院", "廣華醫院", "北區醫院", "北大嶼山醫院",
        "瑪嘉烈醫院", "博愛醫院", "威爾斯親王醫院", "東區尤德夫人那打素醫院", "律敦治醫院",
        "長洲醫院", "瑪麗醫院", "基督教聯合醫院", "屯門醫院", "仁濟醫院",
        "伊利沙伯醫院", "將軍澳醫院", "天水圍醫院",
    ]

    /// ≤8-char display names for the board card label (CardLabels cap).
    static let shortNames: [String: String] = [
        "雅麗氏何妙齡那打素醫院": "那打素", "明愛醫院": "明愛", "廣華醫院": "廣華",
        "北區醫院": "北區", "北大嶼山醫院": "北大嶼山", "瑪嘉烈醫院": "瑪嘉烈",
        "博愛醫院": "博愛", "威爾斯親王醫院": "威爾斯", "東區尤德夫人那打素醫院": "東區尤德",
        "律敦治醫院": "律敦治", "長洲醫院": "長洲", "瑪麗醫院": "瑪麗",
        "基督教聯合醫院": "聯合", "屯門醫院": "屯門", "仁濟醫院": "仁濟",
        "伊利沙伯醫院": "伊利沙伯", "將軍澳醫院": "將軍澳", "天水圍醫院": "天水圍",
    ]

    static func shortName(_ hospital: String) -> String {
        shortNames[hospital] ?? String(hospital.prefix(8))
    }

    private(set) var bands: [String: UInt8] = [:]
    private(set) var fetchedAt: Date?

    init() {
        if let d = AppGroup.defaults.dictionary(forKey: Self.cacheKey) as? [String: Int] {
            bands = d.mapValues { UInt8(clamping: $0) }
        }
        let t = AppGroup.defaults.double(forKey: Self.fetchedAtKey)
        if t > 0 { fetchedAt = Date(timeIntervalSince1970: t) }
    }

    var ageMinutes: Double { fetchedAt.map { -$0.timeIntervalSinceNow / 60 } ?? .infinity }

    func band(for hospital: String) -> UInt8 { bands[hospital] ?? 0 }

    @discardableResult
    func refreshIfStale() async -> Bool {
        guard ageMinutes > 15 || bands.isEmpty else { return true }
        var req = URLRequest(url: Self.url)
        req.timeoutInterval = 15
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let parsed = Self.parse(data), !parsed.isEmpty else { return !bands.isEmpty }
        bands = parsed
        fetchedAt = Date()
        AppGroup.defaults.set(parsed.mapValues(Int.init), forKey: Self.cacheKey)
        AppGroup.defaults.set(fetchedAt!.timeIntervalSince1970, forKey: Self.fetchedAtKey)
        return true
    }

    /// {"waitTime":[{"hospName":"...","t45p50":"2.5 小時" | "35 分鐘",...},...]}
    /// t45p50 = median wait for triage category 4/5 (the general-public number).
    static func parse(_ data: Data) -> [String: UInt8]? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = root["waitTime"] as? [[String: Any]] else { return nil }
        var out: [String: UInt8] = [:]
        for row in rows {
            guard let name = row["hospName"] as? String,
                  let wait = row["t45p50"] as? String else { continue }
            let b = bandFor(wait)
            if b > 0 { out[name] = b }
        }
        return out
    }

    /// "35 分鐘" / "2.5 小時" → hours → band 1..7
    /// (≤1h → 1, ≤2h → 2, ≤3h → 3, ≤4h → 4, ≤6h → 5, ≤8h → 6, >8h → 7).
    static func bandFor(_ wait: String) -> UInt8 {
        let cleaned = wait.replacingOccurrences(of: " ", with: "")
        guard let value = Double(cleaned.prefix { "0123456789.".contains($0) }),
              value >= 0 else { return 0 }
        let hours: Double
        if cleaned.contains("分鐘") { hours = value / 60 }
        else if cleaned.contains("小時") { hours = value }
        else { return 0 }
        switch hours {
        case ...1: return 1
        case ...2: return 2
        case ...3: return 3
        case ...4: return 4
        case ...6: return 5
        case ...8: return 6
        default: return 7
        }
    }
}
