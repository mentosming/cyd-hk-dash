// 順豐自取點 — bundled snapshot of SF Express HK pickup points (順豐站 + 智能櫃).
// SF has no public geolocation API; this list is parsed from SF's published
// network tables (code + address, no coordinates) and shipped as a static
// resource. Update by re-running tools; a "查最新" link points at SF's site.
import Foundation

struct SFPickupPoint: Codable, Identifiable, Equatable {
    let code: String        // 網點代碼, e.g. H852PC02S
    let type: String        // 順豐站 / 智能櫃
    let region: String      // 香港島 / 九龍 / 新界
    let area: String        // 東區 / 元朗區 …
    let name: String        // 站名（順豐站有，智能櫃為空）
    let address: String
    var id: String { code }
}

enum SFPickup {
    /// Loaded once from the bundled JSON.
    static let all: [SFPickupPoint] = {
        guard let url = Bundle.main.url(forResource: "sf_pickup", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let points = try? JSONDecoder().decode([SFPickupPoint].self, from: data)
        else { return [] }
        return points
    }()

    static let officialListURL = URL(string: "https://hk.sf-express.com/hk/tc/more/sf-locker")!
    static let partnerListURL = URL(string: "https://hk.sf-express.com/hk/tc/more/sf-service-partner-address")!

    /// Search by code, address, region or area (case-insensitive for the code).
    static func search(_ q: String) -> [SFPickupPoint] {
        let t = q.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return all }
        let upper = t.uppercased()
        return all.filter {
            $0.code.contains(upper) || $0.address.contains(t)
                || $0.area.contains(t) || $0.region.contains(t)
        }
    }

    // MARK: cascading selection (地區 → 分區 → 地址)

    /// Regions in display order (香港島 / 九龍 / 新界 / …).
    static let regions: [String] = {
        let order = ["香港島", "九龍", "新界"]
        let present = Set(all.map(\.region))
        return order.filter(present.contains) + present.subtracting(order).sorted()
    }()

    /// (area, count) within a region, area order stable.
    static func areas(in region: String) -> [(area: String, count: Int)] {
        var seen: [String] = []
        var counts: [String: Int] = [:]
        for p in all where p.region == region {
            if counts[p.area] == nil { seen.append(p.area) }
            counts[p.area, default: 0] += 1
        }
        return seen.map { ($0, counts[$0] ?? 0) }
    }

    static func points(region: String, area: String) -> [SFPickupPoint] {
        all.filter { $0.region == region && $0.area == area }
    }

    static func count(region: String) -> Int { all.filter { $0.region == region }.count }
}
