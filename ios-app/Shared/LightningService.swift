// HKO lightning location (LHL) — cloud-to-ground/cloud-to-cloud strike counts
// per region. Aggregates a total count and the distinct regions with activity,
// with region names localised to Traditional Chinese.
import Foundation

final class LightningService {
    static let url = URL(
        string: "https://data.weather.gov.hk/weatherAPI/opendata/opendata.php?dataType=LHL&lang=en&rformat=json")!
    private static let cacheKey = "lightningSnapshot"
    private static let fetchedAtKey = "lightningFetchedAt"

    static let regionZh: [String: String] = [
        "Hong Kong": "香港",
        "Kowloon": "九龍",
        "New Territories West": "新界西",
        "New Territories East": "新界東",
        "Lantau": "大嶼山",
    ]

    struct Snapshot: Codable, Equatable {
        var window: String = ""
        var totalCount: Int = 0
        var activeRegions: [String] = []
    }

    private(set) var snapshot: Snapshot?
    private(set) var fetchedAt: Date?

    init() {
        if let data = AppGroup.defaults.data(forKey: Self.cacheKey),
           let s = try? JSONDecoder().decode(Snapshot.self, from: data) {
            snapshot = s
        }
        let t = AppGroup.defaults.double(forKey: Self.fetchedAtKey)
        if t > 0 { fetchedAt = Date(timeIntervalSince1970: t) }
    }

    var ageMinutes: Double { fetchedAt.map { -$0.timeIntervalSinceNow / 60 } ?? .infinity }

    @discardableResult
    func refreshIfStale() async -> Bool {
        guard ageMinutes > 10 || snapshot == nil else { return true }
        var req = URLRequest(url: Self.url)
        req.timeoutInterval = 15
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let s = Self.parse(data) else { return snapshot != nil }
        snapshot = s
        fetchedAt = Date()
        if let encoded = try? JSONEncoder().encode(s) {
            AppGroup.defaults.set(encoded, forKey: Self.cacheKey)
        }
        AppGroup.defaults.set(fetchedAt!.timeIntervalSince1970, forKey: Self.fetchedAtKey)
        return true
    }

    /// {"fields":["DateTime","Type","Region","lightning count"],
    ///  "data":[["202607210800-202607210859","Cloud-to-ground","New Territories West","0"], ...]}
    /// totalCount = Σ counts; activeRegions = distinct regions (any type) with count > 0.
    static func parse(_ data: Data) -> Snapshot? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = root["data"] as? [[String]] else { return nil }
        var s = Snapshot()
        var active: [String] = []
        var seen = Set<String>()
        for row in rows where row.count >= 4 {
            s.window = row[0]
            let region = row[2]
            let count = Int(row[3]) ?? 0
            s.totalCount += count
            guard count > 0 else { continue }
            let name = regionZh[region] ?? region
            if seen.insert(name).inserted { active.append(name) }
        }
        s.activeRegions = active
        return s
    }
}
