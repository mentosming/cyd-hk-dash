// Phone-side model of the CYD-DASH screen layout (protocol v3): pages of
// card slots the user arranges like widgets. The phone owns the mapping from
// a card instance to the real world (route, hospital, bus stop, …); the board
// only ever sees (type, instance) + pushed labels/data.
// Persisted as JSON in the App Group so widgets can reflect it later.
import Foundation

/// One selectable card kind. rawValue is persisted in JSON — don't rename.
enum CardKind: String, Codable, CaseIterable, Identifiable {
    case tunnel, route, meters, fuel
    case weather, aqhi, tide, hospital, transit, carpark, beach, hsi, fx, holiday
    case transitBoard   // 巴士站牌 large skin (reads transit inst 0..3)
    case mtrBoard       // 港鐵月台 large skin (reads transit inst 0..3, line-coloured)
    case weatherSkin    // 天氣 full-screen skin (reads Weather inst 0)
    case tollSkin       // 過海收費 full-screen skin (on-board toll engine)
    case clockSkin      // 時鐘 full-screen skin
    case tideSkin       // 潮汐 full-screen skin (reads Tide inst 0)
    case trafficNews    // 特別交通消息 small card (count + newest headline label)

    var id: String { rawValue }

    var wireType: UInt8 {
        switch self {
        case .tunnel: return DashProtocol.CardWire.tunnel
        case .route: return DashProtocol.CardWire.route
        case .meters: return DashProtocol.CardWire.meters
        case .fuel: return DashProtocol.CardWire.fuel
        case .weather: return DashProtocol.CardWire.weather
        case .aqhi: return DashProtocol.CardWire.aqhi
        case .tide: return DashProtocol.CardWire.tide
        case .hospital: return DashProtocol.CardWire.hospital
        case .transit: return DashProtocol.CardWire.transit
        case .carpark: return DashProtocol.CardWire.carpark
        case .beach: return DashProtocol.CardWire.beach
        case .hsi: return DashProtocol.CardWire.hsi
        case .fx: return DashProtocol.CardWire.fx
        case .holiday: return DashProtocol.CardWire.holiday
        case .transitBoard: return DashProtocol.CardWire.transitBoard
        case .mtrBoard: return DashProtocol.CardWire.mtrBoard
        case .weatherSkin: return DashProtocol.CardWire.weatherSkin
        case .tollSkin: return DashProtocol.CardWire.tollSkin
        case .clockSkin: return DashProtocol.CardWire.clockSkin
        case .tideSkin: return DashProtocol.CardWire.tideSkin
        case .trafficNews: return DashProtocol.CardWire.trafficNews
        }
    }

    /// Large cards occupy a whole page.
    var isLarge: Bool {
        switch self {
        case .meters, .fuel, .transitBoard, .mtrBoard,
             .weatherSkin, .tollSkin, .clockSkin, .tideSkin: return true
        default: return false
        }
    }

    var displayName: String {
        switch self {
        case .tunnel: return "過海隧道"
        case .route: return "幹道路線"
        case .meters: return "附近咪錶"
        case .fuel: return "油價"
        case .weather: return "天氣"
        case .aqhi: return "空氣質素"
        case .tide: return "潮汐"
        case .hospital: return "急症室等候"
        case .transit: return "巴士/港鐵 ETA"
        case .carpark: return "停車場空位"
        case .beach: return "泳灘水質"
        case .hsi: return "恒生指數"
        case .fx: return "匯率"
        case .holiday: return "公眾假期"
        case .transitBoard: return "巴士站牌"
        case .mtrBoard: return "港鐵月台"
        case .weatherSkin: return "天氣（全屏）"
        case .tollSkin: return "過海收費（全屏）"
        case .clockSkin: return "時鐘（全屏）"
        case .tideSkin: return "潮汐（全屏）"
        case .trafficNews: return "特別交通消息"
        }
    }

    /// Kinds offered in the layout editor. `.beach` stays out until a
    /// machine-readable water-quality feed exists (EPD publishes HTML only);
    /// the firmware renderer is already in place for when it lands.
    static var selectable: [CardKind] {
        [.tunnel, .route, .transitBoard, .mtrBoard, .weather, .transit, .carpark,
         .hospital, .aqhi, .tide, .trafficNews, .hsi, .fx, .holiday, .meters, .fuel]
    }
}

struct ScreenLayout: Codable, Equatable {
    struct Card: Codable, Equatable, Identifiable {
        var id = UUID()
        var kind: CardKind
        /// Wire instance id. For .route this IS the journey slot (7…12);
        /// for .tunnel it's the crossing (0 紅隧 1 東隧 2 西隧); for catalog
        /// kinds it's an opaque per-kind counter the phone allocates.
        var instance: UInt8
        /// Kind-specific parameters (route option id, stop/station ids, …).
        var params: [String: String] = [:]
        /// Display label pushed via CardLabels ("" = none / board default).
        var label: String = ""

        /// For a .transitBoard card: up to 4 routes stored as JSON in
        /// params["lines"], pushed to the board as transit instances 0..3.
        var transitBoardLines: [TransitLine] {
            get {
                guard let json = params["lines"], let data = json.data(using: .utf8),
                      let lines = try? JSONDecoder().decode([TransitLine].self, from: data)
                else { return [] }
                return Array(lines.prefix(4))
            }
            set {
                let capped = Array(newValue.prefix(4))
                if let data = try? JSONEncoder().encode(capped),
                   let json = String(data: data, encoding: .utf8) {
                    params["lines"] = json
                }
                label = capped.map {
                    let r = CityFormat.transitSplitLabel($0.label).route
                    return r.isEmpty ? $0.label : r
                }.joined(separator: "、")
            }
        }
    }

    struct Page: Codable, Equatable, Identifiable {
        var id = UUID()
        var large: Bool
        var cards: [Card]  // exactly 1 when large, else 1…3
    }

    var pages: [Page]

    // MARK: persistence (App Group)

    private static let storageKey = "screenLayoutV1"

    static func load() -> ScreenLayout? {
        guard let data = AppGroup.defaults.data(forKey: storageKey) else { return nil }
        return try? JSONDecoder().decode(ScreenLayout.self, from: data)
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            AppGroup.defaults.set(data, forKey: Self.storageKey)
        }
    }

    static func clearStored() { AppGroup.defaults.removeObject(forKey: storageKey) }

    /// Mirrors the firmware's baked default (the classic four pages).
    static func defaultLayout() -> ScreenLayout {
        ScreenLayout(pages: [
            Page(large: false, cards: [
                Card(kind: .tunnel, instance: 0),
                Card(kind: .tunnel, instance: 1),
                Card(kind: .tunnel, instance: 2),
            ]),
            Page(large: false, cards: [
                Card(kind: .route, instance: 7),
                Card(kind: .route, instance: 8),
                Card(kind: .route, instance: 9),
            ]),
            Page(large: true, cards: [Card(kind: .meters, instance: 0)]),
            Page(large: true, cards: [Card(kind: .fuel, instance: 0)]),
        ])
    }

    // MARK: derived

    var allCards: [Card] { pages.flatMap(\.cards) }

    /// Journey slots referenced by route cards (7…12).
    var routeSlots: [UInt8] {
        allCards.filter { $0.kind == .route }.map(\.instance).filter { (7...12).contains($0) }
    }

    func contains(_ kind: CardKind) -> Bool { allCards.contains { $0.kind == kind } }

    /// Next free instance for a kind (route → free journey slot 7…12,
    /// tunnel → 0…2, others → smallest unused counter).
    func nextInstance(for kind: CardKind) -> UInt8? {
        let used = Set(allCards.filter { $0.kind == kind }.map(\.instance))
        let range: ClosedRange<UInt8>
        switch kind {
        case .route: range = 7...12
        case .tunnel: range = 0...2
        default: range = 0...17
        }
        return range.first { !used.contains($0) }
    }

    var totalCardCount: Int { allCards.count }

    /// Each skin card (巴士站牌 / 港鐵月台, incl. split panes) reads transit
    /// instances base…base+3 with base = instance × 4. Two skins sharing an
    /// instance would collide on the same transit data (a bus board showing MTR
    /// lines), so assign every skin card a UNIQUE instance in layout order,
    /// capped at 4 groups (transit 0-15 fits kMaxWidgetInstances=18).
    func boardInstanceMap() -> [UUID: UInt8] {
        var map: [UUID: UInt8] = [:]
        var next: UInt8 = 0
        for page in pages {
            for card in page.cards where card.kind == .transitBoard || card.kind == .mtrBoard {
                if next > 3 { continue }  // out of transit-instance space
                map[card.id] = next
                next += 1
            }
        }
        return map
    }

    // MARK: wire payloads

    func screenConfigPayload() -> Data {
        let boardInst = boardInstanceMap()
        return DashProtocol.encodeScreenConfig(pages.map { page in
            var types = [UInt8](repeating: DashProtocol.CardWire.none, count: 3)
            var insts = [UInt8](repeating: 0, count: 3)
            for (i, card) in page.cards.prefix(3).enumerated() {
                types[i] = card.kind.wireType
                insts[i] = boardInst[card.id] ?? card.instance
            }
            let split = page.large && page.cards.count >= 2
            return DashProtocol.ScreenPagePayload(large: page.large, split: split,
                                                  types: types, insts: insts)
        })
    }

    /// All non-empty labels, ready for encodeCardLabels. A .transitBoard /
    /// .mtrBoard card expands to its 4 routes' labels on transit instances
    /// 0..3 (that's what the board's bus-pole / MTR skins read).
    func labelEntries() -> [(type: UInt8, inst: UInt8, label: String)] {
        let boardInst = boardInstanceMap()
        var out: [(type: UInt8, inst: UInt8, label: String)] = []
        for c in allCards {
            if c.kind == .transitBoard || c.kind == .mtrBoard {
                // A skin reads transit instances base..base+3; base = its unique
                // group × 4 so bus/MTR boards never share transit data.
                let base = Int(boardInst[c.id] ?? 0) * 4
                for (i, line) in c.transitBoardLines.enumerated() where !line.label.isEmpty {
                    out.append((DashProtocol.CardWire.transit, UInt8(base + i), line.label))
                }
            } else if !c.label.isEmpty {
                out.append((c.kind.wireType, c.instance, c.label))
            }
        }
        return out
    }

    /// A card's params as a comma string the board can fetch from, or "" if the
    /// board can't fetch this kind autonomously yet.
    static func fetchParamString(kind: CardKind, params: [String: String]) -> String {
        switch kind {
        case .transit, .transitBoard, .mtrBoard:
            switch params["op"] {
            case "kmb":
                return "kmb,\(params["route"] ?? ""),\(params["stop"] ?? ""),"
                     + "\(params["dir"] ?? "O"),\(params["serviceType"] ?? "1")"
            case "ctb":
                return "ctb,\(params["route"] ?? ""),\(params["stop"] ?? ""),\(params["dir"] ?? "O")"
            case "mtr":
                return "mtr,\(params["line"] ?? ""),\(params["sta"] ?? ""),\(params["dir"] ?? "UP")"
            default: return ""
            }
        case .tide, .tideSkin:
            return params["station"] ?? ""  // board fetches HHOT for this station
        default: return ""  // hospital/carpark added later
        }
    }

    /// Fetch params per card, for the board's home-mode autonomous fetch.
    /// Boards expand to their 4 lines on transit instances base..base+3.
    func paramEntries() -> [(type: UInt8, inst: UInt8, params: String)] {
        let boardInst = boardInstanceMap()
        var out: [(type: UInt8, inst: UInt8, params: String)] = []
        for c in allCards {
            if c.kind == .transitBoard || c.kind == .mtrBoard {
                if c.params["stopMode"] == "1" { continue }  // stop mode: board can't fetch yet
                let base = Int(boardInst[c.id] ?? 0) * 4
                for (i, line) in c.transitBoardLines.enumerated() {
                    let s = ScreenLayout.fetchParamString(kind: c.kind, params: line.params)
                    if !s.isEmpty { out.append((DashProtocol.CardWire.transit, UInt8(base + i), s)) }
                }
            } else if c.kind == .tideSkin {
                // The tide skin reads the Tide widget inst 0.
                let s = ScreenLayout.fetchParamString(kind: .tide, params: c.params)
                if !s.isEmpty { out.append((DashProtocol.CardWire.tide, 0, s)) }
            } else {
                let s = ScreenLayout.fetchParamString(kind: c.kind, params: c.params)
                if !s.isEmpty { out.append((c.kind.wireType, c.instance, s)) }
            }
        }
        return out
    }
}
