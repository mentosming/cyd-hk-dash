// EPD AQHI — current per-station bands via the data.gov.hk dashboard API.
// General = max over general stations; roadside = max over the three roadside
// stations (銅鑼灣/中環/旺角). Produces the 4-byte AQHI TLV fields.
import Foundation

final class AQHIService {
    static let url = URL(
        string: "https://dashboard.data.gov.hk/api/aqhi-individual?format=json")!
    private static let cacheKey = "aqhiSnapshot"
    private static let fetchedAtKey = "aqhiFetchedAt"

    static let roadsideStations: Set<String> = [
        "Causeway Bay", "Central", "Mong Kok", "銅鑼灣", "中環", "旺角",
    ]

    struct Snapshot: Equatable {
        var generalBand: UInt8 = 0   // 1..11 (11 = 10+), 0 = N/A
        var roadsideBand: UInt8 = 0
        var risk: UInt8 = 0          // 1..5
    }

    private(set) var snapshot: Snapshot?
    private(set) var fetchedAt: Date?

    init() {
        if let d = AppGroup.defaults.dictionary(forKey: Self.cacheKey) as? [String: Int] {
            snapshot = Snapshot(generalBand: UInt8(clamping: d["g"] ?? 0),
                                roadsideBand: UInt8(clamping: d["r"] ?? 0),
                                risk: UInt8(clamping: d["k"] ?? 0))
        }
        let t = AppGroup.defaults.double(forKey: Self.fetchedAtKey)
        if t > 0 { fetchedAt = Date(timeIntervalSince1970: t) }
    }

    var ageMinutes: Double { fetchedAt.map { -$0.timeIntervalSinceNow / 60 } ?? .infinity }

    @discardableResult
    func refreshIfStale() async -> Bool {
        guard ageMinutes > 20 || snapshot == nil else { return true }
        var req = URLRequest(url: Self.url)
        req.timeoutInterval = 15
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let s = Self.parse(data) else { return snapshot != nil }
        snapshot = s
        fetchedAt = Date()
        AppGroup.defaults.set(["g": Int(s.generalBand), "r": Int(s.roadsideBand),
                               "k": Int(s.risk)], forKey: Self.cacheKey)
        AppGroup.defaults.set(fetchedAt!.timeIntervalSince1970, forKey: Self.fetchedAtKey)
        return true
    }

    /// [{"station":"Central/Western","aqhi":"4","health_risk":"Moderate",...}, ...]
    /// "10+" encodes as band 11.
    static func parse(_ data: Data) -> Snapshot? {
        guard let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
              !rows.isEmpty else { return nil }
        var s = Snapshot()
        var worstRisk = 0
        for row in rows {
            let station = (row["station"] as? String) ?? ""
            let raw = (row["aqhi"] as? String) ?? String(describing: row["aqhi"] ?? "")
            let band: UInt8 = raw.contains("+") ? 11 : UInt8(raw) ?? 0
            guard band > 0 else { continue }
            let roadside = roadsideStations.contains { station.contains($0) }
            if roadside {
                s.roadsideBand = max(s.roadsideBand, band)
            } else {
                s.generalBand = max(s.generalBand, band)
            }
            let riskStr = ((row["health_risk"] as? String) ?? "").lowercased()
            let risk: Int
            switch true {
            case riskStr.contains("serious"): risk = 5
            case riskStr.contains("very"): risk = 4
            case riskStr.contains("high"): risk = 3
            case riskStr.contains("moderate"): risk = 2
            case riskStr.contains("low"): risk = 1
            default: risk = 0
            }
            worstRisk = max(worstRisk, risk)
        }
        s.risk = UInt8(worstRisk)
        return (s.generalBand > 0 || s.roadsideBand > 0) ? s : nil
    }
}
