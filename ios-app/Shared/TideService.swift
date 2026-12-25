// HKO HHOT (hourly predicted tide heights) → next high/low events for the
// 8-byte Tide TLV. Extrema are derived from the hourly curve of today +
// tomorrow (HK time). Month data is cached — predictions are astronomical,
// so one fetch a month per station suffices.
import Foundation

final class TideService {
    /// Official HKO tide stations (code → display name).
    static let stations: [(code: String, name: String)] = [
        ("QUB", "鰂魚涌"), ("CCH", "長洲"), ("CLK", "赤鱲角"), ("TPK", "大埔滘"),
        ("MWC", "馬灣"), ("TBT", "尖鼻咀"), ("TAO", "大澳"), ("WAG", "橫瀾島"),
    ]

    struct Event: Equatable, Codable {
        var kind: UInt8       // 0 high, 1 low
        var minOfDay: UInt16  // HK local; ≥1440 = tomorrow
        var heightDm: UInt8   // height in decimetres
    }

    private var monthCache: [String: Data] = [:]  // "STA-yyyyMM" → raw JSON

    // MARK: App Group last-good cache (for the city widget / tide card offline)

    private static func cacheKey(_ station: String) -> String { "tideNext_\(station)" }
    private static func atKey(_ station: String) -> String { "tideNextAt_\(station)" }

    /// Cached next-events for a station, plus when they were computed. minOfDay
    /// is absolute wall-clock, so the reader must drop events already in the past.
    static func cachedEvents(station: String) -> (events: [Event], at: Date)? {
        guard let data = AppGroup.defaults.data(forKey: cacheKey(station)),
              let events = try? JSONDecoder().decode([Event].self, from: data) else { return nil }
        let at = AppGroup.defaults.double(forKey: atKey(station))
        return (events, at > 0 ? Date(timeIntervalSince1970: at) : Date())
    }

    private static func writeCache(_ events: [Event], station: String) {
        if let data = try? JSONEncoder().encode(events) {
            AppGroup.defaults.set(data, forKey: cacheKey(station))
            AppGroup.defaults.set(Date().timeIntervalSince1970, forKey: atKey(station))
        }
    }

    private static func url(station: String, year: Int, month: Int) -> URL {
        URL(string: "https://data.weather.gov.hk/weatherAPI/opendata/opendata.php"
            + "?dataType=HHOT&station=\(station)&year=\(year)&month=\(month)&rformat=json")!
    }

    /// Next ≤2 high/low events for the station, from now (HK time).
    func nextEvents(station: String) async -> [Event] {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Hong_Kong")!
        let now = Date()
        let comps = cal.dateComponents([.year, .month, .day, .hour, .minute], from: now)
        guard let y = comps.year, let m = comps.month, let d = comps.day,
              let hh = comps.hour, let mm = comps.minute else { return [] }

        guard let data = await monthData(station: station, year: y, month: m) else { return [] }
        var hours = Self.hourly(data, day: d)  // today, indices 0..23 (01:00..24:00)
        var extendDays = 1
        // Month boundary: tomorrow may live in next month's file
        if d == cal.range(of: .day, in: .month, for: now)?.count {
            let nm = m == 12 ? 1 : m + 1
            let ny = m == 12 ? y + 1 : y
            if let nextData = await monthData(station: station, year: ny, month: nm) {
                hours += Self.hourly(nextData, day: 1)
            } else { extendDays = 0 }
        } else {
            hours += Self.hourly(data, day: d + 1)
        }
        guard hours.count >= 24 * (1 + extendDays) else { return [] }
        let nowMin = hh * 60 + mm
        let events = Array(Self.extrema(hours).filter { Int($0.minOfDay) > nowMin }.prefix(2))
        if !events.isEmpty { Self.writeCache(events, station: station) }
        return events
    }

    private func monthData(station: String, year: Int, month: Int) async -> Data? {
        let key = "\(station)-\(year)\(month)"
        if let cached = monthCache[key] { return cached }
        var req = URLRequest(url: Self.url(station: station, year: year, month: month))
        req.timeoutInterval = 15
        guard let (data, _) = try? await URLSession.shared.data(for: req) else { return nil }
        monthCache[key] = data
        return data
    }

    /// HHOT JSON {"fields":["MM","DD","01".."24"],"data":[["07","01",h1..h24],..]}
    /// → 24 heights (metres) for the given day, or [] if missing.
    static func hourly(_ data: Data, day: Int) -> [Double] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = root["data"] as? [[Any]] else { return [] }
        let dd = String(format: "%02d", day)
        guard let row = rows.first(where: { ($0.count >= 26) && ($0[1] as? String) == dd })
        else { return [] }
        var out: [Double] = []
        for i in 2..<26 {
            if let s = row[i] as? String, let v = Double(s) { out.append(v) }
            else if let v = row[i] as? Double { out.append(v) }
            else { return [] }
        }
        return out
    }

    /// Local extrema of the hourly curve. hours[i] = height at (i+1)*60 min
    /// from today 01:00; a point is high/low if it beats both neighbours.
    static func extrema(_ hours: [Double]) -> [Event] {
        var events: [Event] = []
        guard hours.count >= 3 else { return events }
        for i in 1..<(hours.count - 1) {
            let isHigh = hours[i] >= hours[i - 1] && hours[i] > hours[i + 1]
            let isLow = hours[i] <= hours[i - 1] && hours[i] < hours[i + 1]
            guard isHigh || isLow else { continue }
            let minOfDay = (i + 1) * 60  // hour column "01" = 01:00
            events.append(Event(kind: isHigh ? 0 : 1, minOfDay: UInt16(minOfDay),
                                heightDm: UInt8(clamping: Int((hours[i] * 10).rounded()))))
        }
        return events
    }
}
