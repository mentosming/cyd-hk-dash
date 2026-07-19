// data.gov.hk carpark-info-vacancy — private-car vacancy for the carparks the
// layout references. Names/totals come from the info feed (fetched once and
// cached); vacancy is fetched per tick for just the configured park IDs.
import Foundation

final class CarparkService {
    struct Info: Codable, Equatable {
        var id: String
        var name: String
        var totalSpaces: UInt16
        var lat: Double = 0    // 0 = unknown (feed occasionally omits coords)
        var lon: Double = 0
        var hourlyRate: UInt16 = 0   // $/hr, 0 = feed didn't provide (most don't)
        var hasCoord: Bool { lat != 0 && lon != 0 }
    }

    struct Vacancy: Equatable, Codable {
        var vacant: UInt16   // 0xFFFF = N/A
        var closed: Bool
    }

    private static let infoCacheKey = "carparkInfoList"
    private static let infoAtKey = "carparkInfoFetchedAt"

    // MARK: App Group last-good vacancy (for the carpark widget offline)

    private static func vacKey(_ id: String) -> String { "carparkVacancy_\(id)" }

    /// Last fetched vacancy for a park id (widget fallback when a live fetch fails).
    static func cachedVacancy(id: String) -> Vacancy? {
        guard let data = AppGroup.defaults.data(forKey: vacKey(id)) else { return nil }
        return try? JSONDecoder().decode(Vacancy.self, from: data)
    }

    private(set) var infos: [Info] = []
    private(set) var vacancies: [String: Vacancy] = [:]

    init() {
        if let data = AppGroup.defaults.data(forKey: Self.infoCacheKey),
           let cached = try? JSONDecoder().decode([Info].self, from: data) {
            infos = cached
        }
    }

    func info(for id: String) -> Info? { infos.first { $0.id == id } }

    /// Full carpark directory (name + total spaces), cached for a week —
    /// drives the picker in the layout editor.
    @discardableResult
    func refreshInfoIfStale() async -> Bool {
        let fetchedAt = AppGroup.defaults.double(forKey: Self.infoAtKey)
        let weekAgo = Date().timeIntervalSince1970 - 7 * 86400
        guard infos.isEmpty || fetchedAt < weekAgo else { return true }
        let url = URL(string: "https://api.data.gov.hk/v1/carpark-info-vacancy"
            + "?data=info&lang=zh_TW&vehicleTypes=privateCar")!
        var req = URLRequest(url: url)
        req.timeoutInterval = 20
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let parsed = Self.parseInfo(data), !parsed.isEmpty else { return !infos.isEmpty }
        infos = parsed
        if let encoded = try? JSONEncoder().encode(parsed) {
            AppGroup.defaults.set(encoded, forKey: Self.infoCacheKey)
        }
        AppGroup.defaults.set(Date().timeIntervalSince1970, forKey: Self.infoAtKey)
        return true
    }

    /// Vacancy for specific park IDs only (one request, comma-joined).
    func refreshVacancy(ids: [String]) async {
        guard !ids.isEmpty else { return }
        let url = URL(string: "https://api.data.gov.hk/v1/carpark-info-vacancy"
            + "?data=vacancy&lang=zh_TW&vehicleTypes=privateCar"
            + "&carparkIds=\(ids.joined(separator: ","))")!
        var req = URLRequest(url: url)
        req.timeoutInterval = 15
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let parsed = Self.parseVacancy(data) else { return }
        vacancies.merge(parsed) { _, new in new }
        for (id, v) in parsed {
            if let encoded = try? JSONEncoder().encode(v) {
                AppGroup.defaults.set(encoded, forKey: Self.vacKey(id))
            }
        }
    }

    /// info feed: results[].{park_Id, name, latitude, longitude, privateCar.space}
    static func parseInfo(_ data: Data) -> [Info]? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = root["results"] as? [[String: Any]] else { return nil }
        var out: [Info] = []
        for row in rows {
            guard let id = row["park_Id"] as? String,
                  let name = row["name"] as? String else { continue }
            let pc = row["privateCar"] as? [String: Any]
            let space = (pc?["space"] as? Int) ?? 0
            let lat = (row["latitude"] as? Double) ?? 0
            let lon = (row["longitude"] as? Double) ?? 0
            out.append(Info(id: id, name: name, totalSpaces: UInt16(clamping: space),
                            lat: lat, lon: lon, hourlyRate: Self.hourlyRate(pc)))
        }
        return out
    }

    /// First positive hourly price from privateCar.hourlyCharges, else 0.
    private static func hourlyRate(_ pc: [String: Any]?) -> UInt16 {
        guard let charges = pc?["hourlyCharges"] as? [[String: Any]] else { return 0 }
        for c in charges {
            if let p = c["price"] as? Int, p > 0 { return UInt16(clamping: p) }
            if let p = c["price"] as? Double, p > 0 { return UInt16(clamping: Int(p)) }
        }
        return 0
    }

    /// All private-car carparks' vacancy in one request (for the map). Also
    /// writes each to the last-good cache. Returns the full snapshot.
    @discardableResult
    func refreshAllVacancy() async -> [String: Vacancy] {
        let url = URL(string: "https://api.data.gov.hk/v1/carpark-info-vacancy"
            + "?data=vacancy&lang=zh_TW&vehicleTypes=privateCar")!
        var req = URLRequest(url: url)
        req.timeoutInterval = 20
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let parsed = Self.parseVacancy(data) else { return vacancies }
        vacancies.merge(parsed) { _, new in new }
        for (id, v) in parsed {
            if let encoded = try? JSONEncoder().encode(v) {
                AppGroup.defaults.set(encoded, forKey: Self.vacKey(id))
            }
        }
        return vacancies
    }

    /// vacancy feed: results[].{park_Id, privateCar: [{vacancy_type, vacancy}]}
    /// vacancy_type "A" = actual count; -1 or type "C" (closed) → N/A/closed.
    static func parseVacancy(_ data: Data) -> [String: Vacancy]? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = root["results"] as? [[String: Any]] else { return nil }
        var out: [String: Vacancy] = [:]
        for row in rows {
            guard let id = row["park_Id"] as? String,
                  let pc = (row["privateCar"] as? [[String: Any]])?.first else { continue }
            let type = (pc["vacancy_type"] as? String) ?? ""
            let raw = (pc["vacancy"] as? Int) ?? -1
            if type == "C" {
                out[id] = Vacancy(vacant: 0, closed: true)
            } else if raw >= 0 {
                out[id] = Vacancy(vacant: UInt16(clamping: raw), closed: false)
            } else {
                out[id] = Vacancy(vacant: 0xFFFF, closed: false)
            }
        }
        return out
    }
}
