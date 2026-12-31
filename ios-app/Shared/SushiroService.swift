// Sushiro HK queue — predicted wait (minutes) per store via the SushiPass API.
// One request returns every HK store; we keep name/area/status/wait + coords so
// widgets and BLE cards can show the nearest open branch and its queue length.
import Foundation

final class SushiroService {
    static let url = URL(
        string: "https://sushipass.sushiro.com.hk/api/2.0/info/storelist?latitude=22.3&longitude=114.2&numresults=30&region=HK")!
    private static let cacheKey = "sushiroStores"
    private static let fetchedAtKey = "sushiroFetchedAt"

    struct Store: Codable, Equatable, Identifiable {
        var id: Int
        var name: String
        var area: String
        var status: String
        var waitMinutes: Int
        var lat: Double
        var lng: Double
        var isOpen: Bool { status.uppercased() != "CLOSED" }
    }

    private(set) var stores: [Store] = []
    private(set) var fetchedAt: Date?

    init() {
        if let data = AppGroup.defaults.data(forKey: Self.cacheKey),
           let cached = try? JSONDecoder().decode([Store].self, from: data) {
            stores = cached
        }
        let t = AppGroup.defaults.double(forKey: Self.fetchedAtKey)
        if t > 0 { fetchedAt = Date(timeIntervalSince1970: t) }
    }

    var ageMinutes: Double { fetchedAt.map { -$0.timeIntervalSinceNow / 60 } ?? .infinity }

    func store(id: Int) -> Store? { stores.first { $0.id == id } }

    /// Nearest open store by squared lat/lng distance; nil if none are open.
    func nearestOpen(lat: Double, lng: Double) -> Store? {
        stores.filter { $0.isOpen }.min { a, b in
            let da = (a.lat - lat) * (a.lat - lat) + (a.lng - lng) * (a.lng - lng)
            let db = (b.lat - lat) * (b.lat - lat) + (b.lng - lng) * (b.lng - lng)
            return da < db
        }
    }

    static func queueURL(storeId: Int) -> URL {
        URL(string: "https://sushipass.sushiro.com.hk/api/2.0/remote/groupqueues"
            + "?region=HK&storeid=\(storeId)")!
    }

    /// Highest ticket number currently being called at the store (max of the
    /// `storeQueue` array), or nil when the queue is empty / unavailable. The
    /// user's "還有多少入座" = their number − this.
    func fetchCalledNumber(storeId: Int) async -> Int? {
        var req = URLRequest(url: Self.queueURL(storeId: storeId))
        req.timeoutInterval = 15
        req.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let q = root["storeQueue"] as? [Any] else { return nil }
        return q.compactMap { Self.intValue($0) }.max()
    }

    @discardableResult
    func refreshIfStale() async -> Bool {
        guard ageMinutes > 2 || stores.isEmpty else { return true }
        var req = URLRequest(url: Self.url)
        req.timeoutInterval = 15
        req.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let parsed = Self.parse(data) else { return !stores.isEmpty }
        stores = parsed
        fetchedAt = Date()
        if let encoded = try? JSONEncoder().encode(parsed) {
            AppGroup.defaults.set(encoded, forKey: Self.cacheKey)
        }
        AppGroup.defaults.set(fetchedAt!.timeIntervalSince1970, forKey: Self.fetchedAtKey)
        return true
    }

    /// [{"id":1,"name":"香港仔利港商場店","area":"南區","storeStatus":"OPEN",
    ///   "wait":25,"latitude":22.24,"longitude":114.15,...}, ...]
    static func parse(_ data: Data) -> [Store]? {
        guard let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
              !rows.isEmpty else { return nil }
        var out: [Store] = []
        for row in rows {
            guard let id = intValue(row["id"]) else { continue }
            let name = (row["name"] as? String) ?? ""
            let area = (row["area"] as? String) ?? ""
            let status = (row["storeStatus"] as? String) ?? ""
            let wait = intValue(row["wait"]) ?? 0
            let lat = doubleValue(row["latitude"]) ?? 0
            let lng = doubleValue(row["longitude"]) ?? 0
            out.append(Store(id: id, name: name, area: area, status: status,
                             waitMinutes: wait, lat: lat, lng: lng))
        }
        return out.isEmpty ? nil : out
    }

    private static func intValue(_ any: Any?) -> Int? {
        if let i = any as? Int { return i }
        if let d = any as? Double { return Int(d) }
        if let s = any as? String { return Int(s) }
        return nil
    }

    private static func doubleValue(_ any: Any?) -> Double? {
        if let d = any as? Double { return d }
        if let i = any as? Int { return Double(i) }
        if let s = any as? String { return Double(s) }
        return nil
    }
}
