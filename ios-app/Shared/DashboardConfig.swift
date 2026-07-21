// Phone-side dashboard model: an ordered, user-arranged list of cards for the
// app's home screen (今日) and the configurable widgets. Deliberately separate
// from the board's ScreenLayout (Shared/ScreenLayout.swift) — that one is a
// wire format with hardware constraints (≤6 pages, large cards, 480×272).
// The phone has none of those, so it gets its own, richer vocabulary.
// Persisted as JSON in the App Group so widgets can read the same favorites.
import Foundation

/// A card kind on the PHONE. rawValue is persisted — don't rename.
enum DashKind: String, Codable, CaseIterable, Identifiable {
    // Driving (existing data, already on the dashboard)
    case toll, harbour, routes, fuel, meters
    // City — HK-wide, zero configuration
    case weather, aqhi, tide, holiday
    // Finance — zero configuration
    case hsi, fx
    // Personalized — need a picked instance (params)
    case hospital, transit, carpark
    // New HK open-data sources — all HK-wide, zero configuration
    case trafficNews, sushiro, astronomy, lightning

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .toll: return "隧道收費"
        case .harbour: return "過海隧道"
        case .routes: return "主要幹道"
        case .fuel: return "油價"
        case .meters: return "附近咪錶"
        case .weather: return "天氣"
        case .aqhi: return "空氣質素"
        case .tide: return "潮汐"
        case .holiday: return "公眾假期"
        case .hsi: return "恒生指數"
        case .fx: return "匯率"
        case .hospital: return "急症室等候"
        case .transit: return "巴士/港鐵到站"
        case .carpark: return "停車場空位"
        case .trafficNews: return "特別交通消息"
        case .sushiro: return "壽司郎排隊"
        case .astronomy: return "日出日落"
        case .lightning: return "閃電"
        }
    }

    var systemIcon: String {
        switch self {
        case .toll: return "dollarsign.circle.fill"
        case .harbour: return "car.fill"
        case .routes: return "arrow.triangle.branch"
        case .fuel: return "fuelpump.fill"
        case .meters: return "parkingsign.circle.fill"
        case .weather: return "cloud.sun.fill"
        case .aqhi: return "aqi.medium"
        case .tide: return "water.waves"
        case .holiday: return "calendar"
        case .hsi: return "chart.line.uptrend.xyaxis"
        case .fx: return "coloncurrencysign.circle.fill"
        case .hospital: return "cross.case.fill"
        case .transit: return "bus.fill"
        case .carpark: return "parkingsign"
        case .trafficNews: return "exclamationmark.triangle.fill"
        case .sushiro: return "fork.knife"
        case .astronomy: return "sunrise.fill"
        case .lightning: return "bolt.fill"
        }
    }

    /// True when the card renders one picked real-world instance (needs params
    /// from a picker). Tide defaults to a station, so it's optional there.
    var needsParams: Bool {
        switch self {
        case .hospital, .transit, .carpark: return true
        default: return false
        }
    }

    /// Kinds offered in the card picker (all of them — beach has no feed and
    /// isn't a phone kind at all).
    static var addable: [DashKind] { allCases }
}

/// One transit line inside a transit card (a bus route+stop or an MTR station).
/// A transit card holds one or more of these — like a real bus-pole display.
struct TransitLine: Codable, Equatable, Identifiable {
    var id = UUID()
    /// op/route/stop/dir/serviceType/line/sta — same shape the pickers emit.
    var params: [String: String]
    var label: String   // e.g. "296D往尚德" or "將軍澳往寶琳"

    var etaKey: String { TransitService.key(for: params) }
}

/// One card on the phone dashboard / a widget favorite.
struct DashCard: Codable, Equatable, Identifiable {
    var id = UUID()
    var kind: DashKind
    /// Instance parameters, identical shape to what the shared pickers emit:
    /// transit → op/route/stop/dir/serviceType/line/sta (legacy single line) or
    /// params["lines"] JSON; carpark → parkId; hospital → hospital; tide → station.
    var params: [String: String] = [:]
    /// Display label (bus route+dest, carpark name, hospital short name, …).
    var label: String = ""

    /// Stable per-card key for widget-config selection and last-good caches.
    /// HK-wide/singleton kinds collapse to the kind; personalized cards use the
    /// card's own id so it stays stable as its instance params/lines change.
    var favoriteKey: String {
        kind.needsParams ? "\(kind.rawValue)#\(id.uuidString)" : kind.rawValue
    }

    // MARK: transit lines (stored as JSON in params["lines"])

    var transitLines: [TransitLine] {
        get {
            if let json = params["lines"], let data = json.data(using: .utf8),
               let lines = try? JSONDecoder().decode([TransitLine].self, from: data) {
                return lines
            }
            // Legacy single-line transit card → present as one line.
            if kind == .transit, params["op"] != nil {
                return [TransitLine(params: params, label: label)]
            }
            return []
        }
        set {
            if let data = try? JSONEncoder().encode(newValue),
               let json = String(data: data, encoding: .utf8) {
                params = ["lines": json]
            }
            // Summary label = joined route numbers / station names.
            label = newValue.map {
                let r = CityFormat.transitSplitLabel($0.label).route
                return r.isEmpty ? $0.label : r
            }.joined(separator: "、")
        }
    }
}

struct DashboardConfig: Codable, Equatable {
    var cards: [DashCard]

    private static let storageKey = "dashboardCardsV1"

    static func load() -> DashboardConfig? {
        guard let data = AppGroup.defaults.data(forKey: storageKey) else { return nil }
        return try? JSONDecoder().decode(DashboardConfig.self, from: data)
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            AppGroup.defaults.set(data, forKey: Self.storageKey)
        }
    }

    static func clearStored() { AppGroup.defaults.removeObject(forKey: storageKey) }

    /// A fresh install immediately shows the classic driving cards plus the two
    /// zero-config city cards, so the new data is visible without any setup.
    static func defaultConfig() -> DashboardConfig {
        DashboardConfig(cards: [
            DashCard(kind: .toll),
            DashCard(kind: .harbour),
            DashCard(kind: .routes),
            DashCard(kind: .fuel),
            DashCard(kind: .weather),
            DashCard(kind: .aqhi),
        ])
    }

    /// Loaded config, or the default when nothing is stored yet.
    static var current: DashboardConfig { load() ?? defaultConfig() }

    // MARK: derived (used by CityDataStore + widget config)

    /// Cards of a kind that carry a picked instance (transit/carpark/hospital/tide).
    func cards(of kind: DashKind) -> [DashCard] { cards.filter { $0.kind == kind } }

    /// Resolve a card by its favoriteKey (used by the configurable widgets).
    func card(favoriteKey: String) -> DashCard? {
        cards.first { $0.favoriteKey == favoriteKey }
    }

    var hasHKWideCity: Bool {
        cards.contains { [.weather, .aqhi, .tide, .holiday, .hsi, .fx].contains($0.kind) }
    }
}
