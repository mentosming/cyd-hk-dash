// HK public holidays from the 1823 iCal JSON feed, cached in UserDefaults
// and refreshed opportunistically (the feed covers the current + next year).
// The TC feed additionally provides Chinese names for the 假期 widget card.
import Foundation

final class HolidayService {
    static let url = URL(string: "https://www.1823.gov.hk/common/ical/en.json")!
    static let urlTC = URL(string: "https://www.1823.gov.hk/common/ical/tc.json")!
    private static let cacheKey = "phDates"       // ["yyyyMMdd"]
    private static let cachedAtKey = "phFetchedAt"
    private static let namesKey = "phNames"       // ["yyyyMMdd": short TC name]

    private var dates: Set<String>
    private var names: [String: String]

    init() {
        dates = Set(AppGroup.defaults.stringArray(forKey: Self.cacheKey) ?? [])
        names = (AppGroup.defaults.dictionary(forKey: Self.namesKey) as? [String: String]) ?? [:]
    }

    /// bits 0-3: today / +1 / +2 / +3 days (HK local) use the Sun/PH schedule.
    var sunPHFlags: UInt8 {
        var flags: UInt8 = 0
        for i in 0..<4 where isSundayOrPH(Date().addingTimeInterval(Double(i) * 86400)) {
            flags |= 1 << i
        }
        return flags
    }

    /// True if `date` (HK time) is a Sunday or a public holiday.
    func isSundayOrPH(_ date: Date) -> Bool {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Hong_Kong")!
        if cal.component(.weekday, from: date) == 1 { return true }
        return dates.contains(Self.dayKey(date))
    }

    func refreshIfStale() async {
        let fetchedAt = AppGroup.defaults.double(forKey: Self.cachedAtKey)
        let weekAgo = Date().timeIntervalSince1970 - 7 * 86400
        guard dates.isEmpty || names.isEmpty || fetchedAt < weekAgo else { return }
        do {
            let (data, _) = try await URLSession.shared.data(from: Self.url)
            let parsed = Self.parse(data)
            guard !parsed.isEmpty else { return }
            dates = parsed
            AppGroup.defaults.set(Array(parsed), forKey: Self.cacheKey)
            AppGroup.defaults.set(Date().timeIntervalSince1970, forKey: Self.cachedAtKey)
        } catch {
            // keep the stale cache; Sundays still work without it
        }
        do {
            let (data, _) = try await URLSession.shared.data(from: Self.urlTC)
            let parsed = Self.parseNames(data)
            guard !parsed.isEmpty else { return }
            names = parsed
            AppGroup.defaults.set(parsed, forKey: Self.namesKey)
        } catch {
            // names are cosmetic (假期 card); dates alone keep tolls correct
        }
    }

    /// The next public holiday on/after `from` within the u8 countdown range.
    /// Returns the SHORT display name (≤5 chars — the board font bakes these).
    func nextHoliday(from: Date = Date()) -> (daysUntil: UInt8, month: UInt8, day: UInt8,
                                              name: String)? {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Hong_Kong")!
        for offset in 0...254 {
            guard let d = cal.date(byAdding: .day, value: offset, to: from) else { break }
            let key = Self.dayKey(d)
            if dates.contains(key) {
                let comps = cal.dateComponents([.month, .day], from: d)
                return (UInt8(offset), UInt8(comps.month ?? 0), UInt8(comps.day ?? 0),
                        Self.shortName(names[key] ?? ""))
            }
        }
        return nil
    }

    /// 1823 TC vcalendar JSON: vevent[].{dtstart: ["yyyyMMdd"], summary: name}
    static func parseNames(_ data: Data) -> [String: String] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let cal = root["vcalendar"] as? [[String: Any]],
              let events = cal.first?["vevent"] as? [[String: Any]] else { return [:] }
        var out: [String: String] = [:]
        for ev in events {
            if let dt = ev["dtstart"] as? [Any], let day = dt.first as? String, day.count == 8,
               let summary = ev["summary"] as? String {
                out[day] = summary
            }
        }
        return out
    }

    /// Shorten official 1823 names to ≤5 CJK chars (≤15 UTF-8 bytes) so they
    /// fit the TLV payload and the baked board font vocabulary.
    static func shortName(_ official: String) -> String {
        let map: [String: String] = [
            "耶穌受難節": "受難節",
            "耶穌受難節翌日": "受難節翌日",
            "復活節星期一": "復活節",
            "香港特別行政區成立紀念日": "回歸日",
            "聖誕節後第一個周日": "拆禮物日",
            "國慶日翌日": "國慶翌日",
        ]
        if let short = map[official] { return short }
        return String(official.prefix(5))
    }

    /// 1823 vcalendar JSON: vevent[].dtstart = ["yyyyMMdd", ...]
    static func parse(_ data: Data) -> Set<String> {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let cal = root["vcalendar"] as? [[String: Any]],
              let events = cal.first?["vevent"] as? [[String: Any]] else { return [] }
        var out = Set<String>()
        for ev in events {
            if let dt = ev["dtstart"] as? [Any], let day = dt.first as? String, day.count == 8 {
                out.insert(day)
            }
        }
        return out
    }

    static func dayKey(_ date: Date) -> String {
        let df = DateFormatter()
        df.dateFormat = "yyyyMMdd"
        df.timeZone = TimeZone(identifier: "Asia/Hong_Kong")
        return df.string(from: date)
    }
}
