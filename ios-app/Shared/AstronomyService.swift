// HKO Astronomy — daily sunrise/sunset (SRS) + moonrise/moonset (MRS) for today.
// Fetches the whole-year JSON table once per day, picks today's Hong Kong row.
// Moon rise/set can be empty ("") on days with no rise/set event.
import Foundation

final class AstronomyService {
    private static let cacheKey = "astronomySnapshot"
    private static let fetchedAtKey = "astronomyFetchedAt"

    private static let hkTZ = TimeZone(identifier: "Asia/Hong_Kong")!

    private static func sunURL(year: Int) -> URL {
        URL(string: "https://data.weather.gov.hk/weatherAPI/opendata/opendata.php?dataType=SRS&year=\(year)&rformat=json")!
    }
    private static func moonURL(year: Int) -> URL {
        URL(string: "https://data.weather.gov.hk/weatherAPI/opendata/opendata.php?dataType=MRS&year=\(year)&rformat=json")!
    }

    struct Snapshot: Codable, Equatable {
        var date: String = ""
        var sunrise: String = ""
        var sunset: String = ""
        var moonrise: String = ""
        var moonset: String = ""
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

    /// "yyyy-MM-dd" for the current instant in Hong Kong time.
    private static func todayString(_ now: Date = Date()) -> String {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = hkTZ
        df.dateFormat = "yyyy-MM-dd"
        return df.string(from: now)
    }

    /// Current year derived from the Hong Kong calendar (never hardcoded).
    private static func currentYear(_ now: Date = Date()) -> Int {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = hkTZ
        return cal.component(.year, from: now)
    }

    @discardableResult
    func refreshIfStale() async -> Bool {
        let today = Self.todayString()
        guard snapshot?.date != today else { return true }

        let year = Self.currentYear()
        var sunReq = URLRequest(url: Self.sunURL(year: year))
        sunReq.timeoutInterval = 15
        var moonReq = URLRequest(url: Self.moonURL(year: year))
        moonReq.timeoutInterval = 15

        guard let (sunData, _) = try? await URLSession.shared.data(for: sunReq),
              let (moonData, _) = try? await URLSession.shared.data(for: moonReq),
              let s = Self.parse(sunData: sunData, moonData: moonData, today: today)
        else { return snapshot != nil }

        snapshot = s
        fetchedAt = Date()
        if let encoded = try? JSONEncoder().encode(s) {
            AppGroup.defaults.set(encoded, forKey: Self.cacheKey)
        }
        AppGroup.defaults.set(fetchedAt!.timeIntervalSince1970, forKey: Self.fetchedAtKey)
        return true
    }

    /// Root: {"fields":["YYYY-MM-DD","RISE","TRAN.","SET"],"data":[["2026-01-01","07:03","12:27","17:51"], ...]}.
    /// Sun columns → sunrise/sunset; moon columns → moonrise/moonset (may be "").
    static func parse(sunData: Data, moonData: Data, today: String) -> Snapshot? {
        guard let sunRow = row(in: sunData, forDate: today) else { return nil }
        var s = Snapshot()
        s.date = today
        s.sunrise = sunRow.count > 1 ? sunRow[1] : ""
        s.sunset  = sunRow.count > 3 ? sunRow[3] : ""

        if let moonRow = row(in: moonData, forDate: today) {
            s.moonrise = moonRow.count > 1 ? moonRow[1] : ""
            s.moonset  = moonRow.count > 3 ? moonRow[3] : ""
        }
        return s
    }

    /// Finds the data row whose first column equals `date`.
    private static func row(in data: Data, forDate date: String) -> [String]? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = obj["data"] as? [[String]] else { return nil }
        return rows.first { $0.first == date }
    }
}
