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

    /// Default column span in the two-column Today dashboard when the card has
    /// no explicit user width preference (including legacy saved layouts).
    var defaultWidth: DashCardWidth {
        switch self {
        case .weather, .carpark, .aqhi, .meters, .holiday, .hsi, .hospital, .tide, .lightning:
            return .compact
        case .transit, .toll, .harbour, .routes, .fuel, .trafficNews, .sushiro, .astronomy, .fx:
            return .wide
        }
    }
}

/// Persistent width preference for a phone dashboard card in the 2-column grid.
enum DashCardWidth: String, Codable, CaseIterable, Equatable {
    case compact   // 1 column (half width)
    case wide      // 2 columns (full width)

    var displayName: String {
        switch self {
        case .compact: return "半寬"
        case .wide: return "全寬"
        }
    }

    var toggled: DashCardWidth { self == .compact ? .wide : .compact }
}

/// One transit line inside a transit card (a bus route+stop or an MTR station).
/// A transit card holds one or more of these — like a real bus-pole display.
struct TransitLine: Codable, Equatable, Identifiable {
    var id = UUID()
    /// op/route/stop/dir/serviceType/line/sta — same shape the pickers emit.
    var params: [String: String]
    var label: String   // e.g. "296D往尚德" or "將軍澳往寶琳"
    /// Optional KMB station metadata (backward-compatible with older saved JSON).
    var stopName: String? = nil
    var destName: String? = nil
    var stopSeq: Int? = nil

    init(id: UUID = UUID(),
         params: [String: String],
         label: String,
         stopName: String? = nil,
         destName: String? = nil,
         stopSeq: Int? = nil) {
        self.id = id
        self.params = params
        self.label = label
        self.stopName = stopName
        self.destName = destName
        self.stopSeq = stopSeq
    }

    private enum CodingKeys: String, CodingKey {
        case id, params, label, stopName, destName, stopSeq
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        params = try c.decodeIfPresent([String: String].self, forKey: .params) ?? [:]
        label = try c.decodeIfPresent(String.self, forKey: .label) ?? ""
        stopName = try c.decodeIfPresent(String.self, forKey: .stopName)
        destName = try c.decodeIfPresent(String.self, forKey: .destName)
        stopSeq = try c.decodeIfPresent(Int.self, forKey: .stopSeq)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(params, forKey: .params)
        try c.encode(label, forKey: .label)
        try c.encodeIfPresent(stopName, forKey: .stopName)
        try c.encodeIfPresent(destName, forKey: .destName)
        try c.encodeIfPresent(stopSeq, forKey: .stopSeq)
    }

    var etaKey: String {
        TransitService.key(for: params, stopSeq: stopSeq)
    }

    var isKMB: Bool { params["op"] == "kmb" }

    /// Matches the stable KMB stop+route+dir+serviceType identity (ignoring `seq`).
    func matchesKMBStopRoute(stopId: String, route: String, dir: String,
                             serviceType: String) -> Bool {
        guard params["op"] == "kmb",
              params["stop"] == stopId,
              (params["route"] ?? "").uppercased() == route.uppercased(),
              (params["dir"] ?? "O").uppercased() == dir.uppercased() else {
            return false
        }
        let existingST = (params["serviceType"]?.isEmpty == false) ? params["serviceType"]! : "1"
        let wantST = serviceType.isEmpty ? "1" : serviceType
        return existingST == wantST
    }

    /// Exact KMB stop+route+dir+serviceType(+seq) match. Legacy lines without
    /// `stopSeq` match the same stop/route/dir/serviceType so they dedupe cleanly
    /// without duplicating existing widgets or cards.
    func matchesKMBChoice(stopId: String, route: String, dir: String,
                          serviceType: String, seq: Int?) -> Bool {
        guard matchesKMBStopRoute(stopId: stopId, route: route, dir: dir, serviceType: serviceType) else {
            return false
        }
        if let existingSeq = stopSeq, existingSeq > 0, let wantSeq = seq, wantSeq > 0 {
            return existingSeq == wantSeq
        }
        return true
    }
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
    /// Optional backward-compatible width override. Nil resolves via `kind.defaultWidth`.
    var width: DashCardWidth? = nil

    var effectiveWidth: DashCardWidth { width ?? kind.defaultWidth }

    init(id: UUID = UUID(), kind: DashKind, params: [String: String] = [:],
         label: String = "", width: DashCardWidth? = nil) {
        self.id = id
        self.kind = kind
        self.params = params
        self.label = label
        self.width = width
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, params, label, width
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        kind = try c.decode(DashKind.self, forKey: .kind)
        params = try c.decodeIfPresent([String: String].self, forKey: .params) ?? [:]
        label = try c.decodeIfPresent(String.self, forKey: .label) ?? ""
        if let rawWidth = try c.decodeIfPresent(String.self, forKey: .width) {
            width = DashCardWidth(rawValue: rawWidth)
        } else {
            width = nil
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(kind, forKey: .kind)
        try c.encode(params, forKey: .params)
        try c.encode(label, forKey: .label)
        try c.encodeIfPresent(width, forKey: .width)
    }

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

/// Deterministic two-column row packing for Today dashboard cards.
enum DashboardGridRow: Equatable, Identifiable {
    case full(DashCard)
    case pair(DashCard, DashCard?)

    var id: String {
        switch self {
        case .full(let c): return "full-\(c.id.uuidString)"
        case .pair(let a, let b):
            if let b { return "pair-\(a.id.uuidString)-\(b.id.uuidString)" }
            return "single-\(a.id.uuidString)"
        }
    }

    static func pack(_ cards: [DashCard]) -> [DashboardGridRow] {
        var rows: [DashboardGridRow] = []
        var pending: DashCard?
        for card in cards {
            if card.effectiveWidth == .wide {
                if let left = pending {
                    rows.append(.pair(left, nil))
                    pending = nil
                }
                rows.append(.full(card))
            } else {
                if let left = pending {
                    rows.append(.pair(left, card))
                    pending = nil
                } else {
                    pending = card
                }
            }
        }
        if let left = pending {
            rows.append(.pair(left, nil))
        }
        return rows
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

    // MARK: grid packing & identity-preserving mutations

    func gridRows() -> [DashboardGridRow] {
        DashboardGridRow.pack(cards)
    }

    /// Reorder a card to the position of another card, preserving exact UUID,
    /// favoriteKey, params, label and width.
    @discardableResult
    mutating func moveCard(fromID sourceID: UUID, toID targetID: UUID) -> Bool {
        guard sourceID != targetID,
              let fromIndex = cards.firstIndex(where: { $0.id == sourceID }),
              let toIndex = cards.firstIndex(where: { $0.id == targetID }) else {
            return false
        }
        let item = cards.remove(at: fromIndex)
        cards.insert(item, at: toIndex)
        return true
    }

    /// Shift a card by a relative offset (-1 = earlier, +1 = later) for
    /// accessible button/action rearrangement while preserving identity.
    @discardableResult
    mutating func moveCard(id: UUID, by offset: Int) -> Bool {
        guard offset != 0,
              let fromIndex = cards.firstIndex(where: { $0.id == id }) else {
            return false
        }
        let targetIndex = max(0, min(cards.count - 1, fromIndex + offset))
        guard targetIndex != fromIndex else { return false }
        let item = cards.remove(at: fromIndex)
        cards.insert(item, at: targetIndex)
        return true
    }

    /// Set or clear a card's width preference in place without altering identity.
    @discardableResult
    mutating func setWidth(_ width: DashCardWidth?, forCardID id: UUID) -> Bool {
        guard let idx = cards.firstIndex(where: { $0.id == id }) else { return false }
        cards[idx].width = width
        return true
    }

    /// Toggle a card between compact (1-col) and wide (2-col) in place.
    @discardableResult
    mutating func toggleWidth(forCardID id: UUID) -> Bool {
        guard let idx = cards.firstIndex(where: { $0.id == id }) else { return false }
        cards[idx].width = cards[idx].effectiveWidth.toggled
        return true
    }

    // MARK: KMB bus-map Add to Today (stable identity + dedupe + legacy migration)

    enum KMBUpsertResult: Equatable {
        case added(UUID)
        case updatedExisting(UUID)
        case alreadyExists(UUID)
    }

    /// True if any transit card on Today already tracks this KMB stop+route+dir+serviceType(+seq).
    /// `isUniqueAtStop` MUST ONLY be `true` when official `TransitCatalog.kmbRouteStops(route:dir:serviceType:)`
    /// proved exact single-visit membership for this `stopId` and branch (never inferred from a single
    /// ETA or board row). Legacy no-sequence cards still match via `matchesKMBChoice`.
    func containsKMBChoice(stopId: String, route: String, dir: String,
                           serviceType: String, seq: Int? = nil,
                           isUniqueAtStop: Bool = false) -> Bool {
        if cards.contains(where: { card in
            card.kind == .transit && card.transitLines.contains { line in
                line.matchesKMBChoice(stopId: stopId, route: route, dir: dir,
                                      serviceType: serviceType, seq: seq)
            }
        }) {
            return true
        }
        guard isUniqueAtStop else { return false }
        var matchCount = 0
        for card in cards where card.kind == .transit {
            for line in card.transitLines where line.matchesKMBStopRoute(
                stopId: stopId, route: route, dir: dir, serviceType: serviceType
            ) {
                matchCount += 1
            }
        }
        return matchCount == 1
    }

    /// True when no exact sequence match exists, but Today has a single saved KMB line for
    /// this same `(stopId, route, dir, serviceType)` with a different `stopSeq`. Callers use
    /// this to trigger on-demand canonical `/route-stop/` verification only for candidate
    /// migration targets instead of prefetching every route on a stop board blindly.
    func hasRenumberingCandidate(stopId: String, route: String, dir: String,
                                 serviceType: String, seq: Int?) -> Bool {
        guard let seq, seq > 0 else { return false }
        if containsKMBChoice(stopId: stopId, route: route, dir: dir,
                             serviceType: serviceType, seq: seq,
                             isUniqueAtStop: false) {
            return false
        }
        var matchCount = 0
        for card in cards where card.kind == .transit {
            for line in card.transitLines where line.matchesKMBStopRoute(
                stopId: stopId, route: route, dir: dir, serviceType: serviceType
            ) {
                matchCount += 1
            }
        }
        return matchCount == 1
    }

    /// Adds a KMB stop+route branch choice to Today without duplicating an existing
    /// card. Preserves existing card UUID and `favoriteKey` (so configured widgets
    /// keep working) when enriching legacy cards or re-adding a unique stop whose
    /// stop/destination name or sequence number changed.
    @discardableResult
    mutating func upsertKMBTransitCard(
        stopId: String,
        stopName: String,
        route: String,
        dir: String,
        serviceType: String,
        destTc: String,
        seq: Int? = nil,
        isUniqueAtStop: Bool = false
    ) -> KMBUpsertResult {
        let normRoute = route.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let normDir = dir.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let normST = serviceType.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "1" : serviceType
        let cleanStopName = stopName.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanDest = destTc.trimmingCharacters(in: .whitespacesAndNewlines)
        let normSeq = (seq ?? 0) > 0 ? seq : nil
        let lineLabel = cleanDest.isEmpty ? normRoute : "\(normRoute)往\(cleanDest)"

        var matchedLocation: (cardIndex: Int, lineIndex: Int)?
        for ci in cards.indices where cards[ci].kind == .transit {
            let lines = cards[ci].transitLines
            if let li = lines.firstIndex(where: {
                $0.matchesKMBChoice(stopId: stopId, route: normRoute, dir: normDir,
                                    serviceType: normST, seq: normSeq)
            }) {
                matchedLocation = (ci, li)
                break
            }
        }

        // For a unique stop visit, fall back to matching by stop+route+dir+serviceType
        // only when there is exactly one saved line for that tuple (never ambiguous circular visits).
        if matchedLocation == nil && isUniqueAtStop {
            var candidates: [(Int, Int)] = []
            for ci in cards.indices where cards[ci].kind == .transit {
                let lines = cards[ci].transitLines
                for li in lines.indices where lines[li].matchesKMBStopRoute(
                    stopId: stopId, route: normRoute, dir: normDir, serviceType: normST
                ) {
                    candidates.append((ci, li))
                }
            }
            if candidates.count == 1 {
                matchedLocation = candidates[0]
            }
        }

        if let (ci, li) = matchedLocation {
            var lines = cards[ci].transitLines
            var changed = false
            var destChanged = false
            if !cleanStopName.isEmpty && lines[li].stopName != cleanStopName {
                lines[li].stopName = cleanStopName
                changed = true
            }
            if !cleanDest.isEmpty && lines[li].destName != cleanDest {
                if lines[li].destName != nil {
                    destChanged = true
                }
                lines[li].destName = cleanDest
                if lines[li].label != lineLabel {
                    lines[li].label = lineLabel
                }
                changed = true
            }
            if let normSeq, lines[li].stopSeq != normSeq {
                lines[li].stopSeq = normSeq
                changed = true
            }
            if lines[li].params["serviceType"] != normST {
                lines[li].params["serviceType"] = normST
                changed = true
            }
            if changed {
                let preservedLabel = cards[ci].label
                cards[ci].transitLines = lines
                if lines.count == 1 {
                    if destChanged || preservedLabel.isEmpty {
                        cards[ci].label = lines[li].label
                    } else {
                        cards[ci].label = preservedLabel
                    }
                }
                return .updatedExisting(cards[ci].id)
            }
            return .alreadyExists(cards[ci].id)
        }

        let newLine = TransitLine(
            params: [
                "op": "kmb",
                "stop": stopId,
                "route": normRoute,
                "dir": normDir,
                "serviceType": normST,
            ],
            label: lineLabel,
            stopName: cleanStopName.isEmpty ? nil : cleanStopName,
            destName: cleanDest.isEmpty ? nil : cleanDest,
            stopSeq: normSeq)
        var card = DashCard(kind: .transit)
        card.transitLines = [newLine]
        card.label = lineLabel
        cards.append(card)
        return .added(card.id)
    }
}
