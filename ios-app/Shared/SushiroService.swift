// Sushiro HK queue — predicted wait (minutes) per store via the SushiPass API.
// One request returns every HK store; we keep name/area/status/wait + coords so
// widgets and BLE cards can show the nearest open branch and its queue length.
import Foundation

final class SushiroService {
    static let url = URL(
        string: "https://sushipass.sushiro.com.hk/api/2.0/info/storelist?latitude=22.3&longitude=114.2&numresults=30&region=HK")!
    private static let cacheKey = "sushiroStores"
    private static let fetchedAtKey = "sushiroFetchedAt"

    enum OperatingStatus: Equatable {
        case open
        case closed
        case unknown
    }

    enum WaitDisplay: Equatable {
        case immediate
        case minutes(Int)
        case closed
        case unknown
    }

    enum ListSummaryState: Equatable {
        case noData
        case open([Store])
        case allClosed
        case statusUnavailable
    }

    struct Store: Codable, Equatable, Identifiable {
        var id: Int
        var name: String
        var area: String
        var status: String
        var waitMinutes: Int?
        var lat: Double
        var lng: Double

        init(id: Int, name: String, area: String, status: String,
             waitMinutes: Int?, lat: Double, lng: Double) {
            self.id = id
            self.name = name
            self.area = area
            self.status = status
            self.waitMinutes = waitMinutes.flatMap { $0 >= 0 ? $0 : nil }
            self.lat = lat
            self.lng = lng
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(Int.self, forKey: .id)
            name = try c.decode(String.self, forKey: .name)
            area = try c.decode(String.self, forKey: .area)
            status = try c.decode(String.self, forKey: .status)
            let rawWait = try c.decodeIfPresent(Int.self, forKey: .waitMinutes)
            waitMinutes = rawWait.flatMap { $0 >= 0 ? $0 : nil }
            lat = try c.decode(Double.self, forKey: .lat)
            lng = try c.decode(Double.self, forKey: .lng)
        }

        var operatingStatus: OperatingStatus {
            switch status.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() {
            case "OPEN": return .open
            case "CLOSED": return .closed
            default: return .unknown
            }
        }

        var isOpen: Bool { operatingStatus == .open }
        var isClosed: Bool { operatingStatus == .closed }

        /// Valid wait minutes only when the branch is OPEN and has a non-negative wait.
        var openWaitMinutes: Int? {
            guard isOpen, let wait = waitMinutes, wait >= 0 else { return nil }
            return wait
        }

        /// Shared display semantics for card, picker, and widget.
        /// Only an actual 0 on an OPEN branch can show 即座.
        var waitDisplay: WaitDisplay {
            switch operatingStatus {
            case .closed: return .closed
            case .unknown: return .unknown
            case .open:
                guard let wait = openWaitMinutes else { return .unknown }
                return wait == 0 ? .immediate : .minutes(wait)
            }
        }

        var shortWaitText: String {
            switch waitDisplay {
            case .immediate: return "即座"
            case .minutes(let m): return "\(m)分"
            case .closed: return "休息"
            case .unknown: return "未知"
            }
        }

        var detailedWaitText: String {
            switch waitDisplay {
            case .immediate: return "即座"
            case .minutes(let m): return "\(m) 分鐘"
            case .closed: return "休息中"
            case .unknown: return "暫未知"
            }
        }

        var statusLabel: String {
            switch operatingStatus {
            case .open: return area.isEmpty ? "營業中" : area
            case .closed: return "休息中"
            case .unknown: return "狀態未知"
            }
        }
    }

    private let defaults: UserDefaults
    private(set) var stores: [Store] = []
    private(set) var fetchedAt: Date?

    init(defaults: UserDefaults = AppGroup.defaults) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.cacheKey),
           let cached = try? JSONDecoder().decode([Store].self, from: data) {
            stores = cached
        }
        if let raw = defaults.object(forKey: Self.fetchedAtKey),
           let t = Self.doubleValue(raw), t > 0 {
            fetchedAt = Date(timeIntervalSince1970: t)
        }
    }

    /// Open branches ordered by known wait ascending, with unknown waits last.
    static func openStoresByWait(_ stores: [Store]) -> [Store] {
        stores.filter { $0.isOpen }.sorted(by: compareByWaitAndName)
    }

    /// Picker ordering: OPEN (known wait first, then unknown wait) → unknown status → CLOSED.
    static func pickerSortedStores(_ stores: [Store]) -> [Store] {
        stores.sorted { a, b in
            let ga = statusSortRank(a.operatingStatus)
            let gb = statusSortRank(b.operatingStatus)
            if ga != gb { return ga < gb }
            if a.isOpen && b.isOpen {
                return compareByWaitAndName(a, b)
            }
            if a.name != b.name { return a.name < b.name }
            return a.id < b.id
        }
    }

    static func listSummary(for stores: [Store]) -> ListSummaryState {
        guard !stores.isEmpty else { return .noData }
        let open = openStoresByWait(stores)
        if !open.isEmpty { return .open(open) }
        if stores.allSatisfy({ $0.isClosed }) { return .allClosed }
        return .statusUnavailable
    }

    static func updatedLabel(fetchedAt: Date?, now: Date = Date()) -> String {
        guard let fetchedAt else { return "暫未更新" }
        let df = DateFormatter()
        df.locale = Locale(identifier: "zh_Hant_HK")
        df.dateFormat = Calendar.current.isDate(fetchedAt, inSameDayAs: now) ? "HH:mm" : "M/d HH:mm"
        return "更新 \(df.string(from: fetchedAt))"
    }

    private static func statusSortRank(_ status: OperatingStatus) -> Int {
        switch status {
        case .open: return 0
        case .unknown: return 1
        case .closed: return 2
        }
    }

    private static func compareByWaitAndName(_ a: Store, _ b: Store) -> Bool {
        switch (a.openWaitMinutes, b.openWaitMinutes) {
        case let (wa?, wb?):
            if wa != wb { return wa < wb }
        case (_?, nil):
            return true
        case (nil, _?):
            return false
        case (nil, nil):
            break
        }
        if a.name != b.name { return a.name < b.name }
        return a.id < b.id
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
    func refreshIfStale(force: Bool = false) async -> Bool {
        guard force || ageMinutes > 2 || stores.isEmpty else { return true }
        var req = URLRequest(url: Self.url)
        req.timeoutInterval = 15
        req.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let parsed = Self.parse(data) else { return !stores.isEmpty }
        stores = parsed
        let now = Date()
        fetchedAt = now
        if let encoded = try? JSONEncoder().encode(parsed) {
            defaults.set(encoded, forKey: Self.cacheKey)
        }
        defaults.set(now.timeIntervalSince1970, forKey: Self.fetchedAtKey)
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
            let wait = waitValue(row["wait"])
            let lat = doubleValue(row["latitude"]) ?? 0
            let lng = doubleValue(row["longitude"]) ?? 0
            out.append(Store(id: id, name: name, area: area, status: status,
                             waitMinutes: wait, lat: lat, lng: lng))
        }
        return out.isEmpty ? nil : out
    }

    private static func isBool(_ any: Any?) -> Bool {
        guard let num = any as? NSNumber else { return false }
        return CFGetTypeID(num) == CFBooleanGetTypeID()
    }

    private static func intValue(_ any: Any?) -> Int? {
        guard let any, !(any is NSNull), !isBool(any) else { return nil }
        if let num = any as? NSNumber {
            let type = String(cString: num.objCType)
            if type == "f" || type == "d" {
                return Int(exactly: num.doubleValue)
            }
            return num.intValue
        }
        if let s = any as? String {
            return Int(s.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return nil
    }

    private static func waitValue(_ any: Any?) -> Int? {
        guard let value = intValue(any), value >= 0 else { return nil }
        return value
    }

    private static func doubleValue(_ any: Any?) -> Double? {
        guard let any, !(any is NSNull), !isBool(any) else { return nil }
        if let num = any as? NSNumber {
            let d = num.doubleValue
            return d.isFinite ? d : nil
        }
        if let s = any as? String {
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            if let d = Double(trimmed), d.isFinite { return d }
        }
        return nil
    }
}
