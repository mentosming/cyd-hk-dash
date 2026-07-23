// Assembles due WidgetData TLV records for the cards in the active screen
// layout and writes them as auto-split batches. Owns the per-content services
// and their staleness clocks; rides the board's journeyTick like fuel does.
// Only instances the layout references are ever fetched.
import Foundation

@MainActor
final class WidgetPusher {
    private unowned let central: DashCentral
    private let holidays: HolidayService
    var log: (String) -> Void = { _ in }

    let weather = WeatherService()
    let aqhi = AQHIService()
    let hospitals = HospitalService()
    let finance = FinanceService()
    let tides = TideService()
    let carparks = CarparkService()
    let transit = TransitService()
    let trafficNews = TrafficNewsService()

    private var lastPush: [String: Date] = [:]  // "kind#inst" → last push
    private var pushing = false                 // re-entrancy guard (async flow)

    init(central: DashCentral, holidays: HolidayService) {
        self.central = central
        self.holidays = holidays
    }

    /// Push every due record for the layout's cards. `force` ignores staleness
    /// (connect / resync / layout change). Safe to call from any tick — actual
    /// work happens in one guarded Task.
    func pushDue(layout: ScreenLayout, force: Bool) {
        guard central.deviceProtocolVersion >= 3, !pushing else { return }
        pushing = true
        Task {
            await push(layout: layout, force: force)
            pushing = false
        }
    }

    private func push(layout: ScreenLayout, force: Bool) async {
        var records: [DashProtocol.WidgetRecord] = []

        // Batch the carpark vacancy fetch (one request for all configured ids)
        let carparkCards = layout.allCards.filter { $0.kind == .carpark }
        let dueCarparkIDs = carparkCards
            .filter { isDue($0, every: 110, force: force) }
            .compactMap { $0.params["parkId"] }
        if !dueCarparkIDs.isEmpty {
            await carparks.refreshVacancy(ids: dueCarparkIDs)
        }

        // 特別交通消息: count in the payload, newest headline as a dynamic label
        // (the card text is not user-set, so it can't ride the static labelEntries).
        let trafficCards = layout.allCards.filter { $0.kind == .trafficNews }
        if !trafficCards.isEmpty {
            if trafficCards.contains(where: { isDue($0, every: 180, force: force) }) {
                await trafficNews.refreshIfStale()
            }
            let wire = DashProtocol.CardWire.trafficNews
            let active = trafficNews.incidents.filter { $0.status != 2 }
            let total = UInt8(clamping: active.count)
            let pushed = min(active.count, 6)   // board cycles these; store is shared (18 slots)
            // Push each incident as an instance 0..pushed-1; the board rotates them.
            // Drop board-missing glyphs first (no □), then take 13 renderable chars.
            var labels: [(type: UInt8, inst: UInt8, label: String)] = []
            for i in 0..<max(pushed, active.isEmpty ? 0 : 1) {
                // Drop board-missing glyphs (no □); the encoder caps to 96 bytes
                // (~32 CJK) and the board scrolls anything wider than the card.
                let headline = i < active.count ? GlyphSet.sanitize(active[i].textCht) : ""
                records.append(.init(type: wire, inst: UInt8(i),
                                     payload: Data([total, UInt8(max(pushed, 1))])))
                labels.append((wire, UInt8(i), headline))
            }
            if active.isEmpty {   // 0 incidents: instance 0 carries the "正常" state
                records.append(.init(type: wire, inst: 0, payload: Data([0, 1])))
            }
            for chunk in DashProtocol.encodeCardLabels(labels) {
                central.write(chunk, to: DashProtocol.UUIDs.cardLabels)
            }
            for card in trafficCards { lastPush[key(card)] = Date() }
        }

        for card in layout.allCards {
            if let rec = await record(for: card, force: force) {
                records.append(rec)
                lastPush[key(card)] = Date()
            }
        }

        // 巴士站牌 / 港鐵月台 large cards: push their up to 4 routes/lines as
        // transit instances base..base+3 (base = card.instance × 4, so a split
        // page's bottom skin uses 4..7). The MtrBoard packs the line-colour
        // index into the flags high nibble so the skin can colour each row.
        let boardInst = layout.boardInstanceMap()
        for board in layout.allCards.filter({ $0.kind == .transitBoard || $0.kind == .mtrBoard }) {
            guard isDue(board, every: 60, force: force) else { continue }
            let isMtr = board.kind == .mtrBoard
            let base = Int(boardInst[board.id] ?? 0) * 4

            // 站頭模式: merge 九巴全站 (all routes at one KMB stop) and/or 城巴揀線
            // (specific CTB routes), sort by soonest ETA, push the top 4 with
            // dynamically-fetched labels. stopOp = kmb | ctb | mix.
            if board.kind == .transitBoard, board.params["stopMode"] == "1" {
                let op = board.params["stopOp"] ?? "kmb"
                var rows: [(label: String, mins: [UInt8], flags: UInt8)] = []
                if op != "ctb", let stopId = board.params["stopId"] {
                    for r in await TransitService.kmbStopETAs(stopId: stopId) {
                        rows.append((TransitCatalog.busLabel(route: r.route, dest: r.destTc),
                                     r.minutes, r.flags))
                    }
                }
                if op != "kmb" {
                    for line in board.transitBoardLines {
                        if let etas = await transit.fetch(params: line.params) {
                            rows.append((line.label, etas.minutes, etas.flags))
                        }
                    }
                }
                rows.sort { stopSoonest($0.mins) < stopSoonest($1.mins) }
                var labels: [(type: UInt8, inst: UInt8, label: String)] = []
                for (i, r) in rows.prefix(4).enumerated() {
                    labels.append((DashProtocol.CardWire.transit, UInt8(base + i), r.label))
                    records.append(.init(type: DashProtocol.CardWire.transit, inst: UInt8(base + i),
                                         payload: DashProtocol.transitPayload(
                                            eta1: r.mins[0], eta2: r.mins[1],
                                            eta3: r.mins[2], flags: r.flags)))
                }
                for chunk in DashProtocol.encodeCardLabels(labels) {
                    central.write(chunk, to: DashProtocol.UUIDs.cardLabels)
                }
                lastPush[key(board)] = Date()
                continue
            }

            for (i, line) in board.transitBoardLines.enumerated() where i < 4 {
                if let etas = await transit.fetch(params: line.params) {
                    var flags = etas.flags
                    if isMtr {
                        let idx = DashProtocol.mtrLineIndex(line.params["line"] ?? "")
                        flags = (flags & 0x0F) | (idx << 4)
                    }
                    records.append(.init(type: DashProtocol.CardWire.transit, inst: UInt8(base + i),
                                         payload: DashProtocol.transitPayload(
                                            eta1: etas.minutes[0], eta2: etas.minutes[1],
                                            eta3: etas.minutes[2], flags: flags)))
                }
            }
            lastPush[key(board)] = Date()
        }

        guard !records.isEmpty else { return }
        for data in DashProtocol.encodeWidgetBatch(records) {
            central.write(data, to: DashProtocol.UUIDs.widgetData)
        }
        log("已推送 widget 數據（\(records.count) 項）")
    }

    /// Sort key for stop-mode rows: 即到 first, real minutes next, N/A last.
    private func stopSoonest(_ m: [UInt8]) -> Int {
        switch m.first ?? DashProtocol.etaNA {
        case DashProtocol.etaArriving: return 0
        case DashProtocol.etaNA, DashProtocol.etaNoService: return 999
        default: return Int(m.first ?? DashProtocol.etaNA)
        }
    }

    // MARK: per-kind assembly

    private func key(_ card: ScreenLayout.Card) -> String {
        "\(card.kind.rawValue)#\(card.instance)"
    }

    private func isDue(_ card: ScreenLayout.Card, every interval: TimeInterval,
                       force: Bool) -> Bool {
        force || -(lastPush[key(card)] ?? .distantPast).timeIntervalSinceNow > interval
    }

    private func record(for card: ScreenLayout.Card,
                        force: Bool) async -> DashProtocol.WidgetRecord? {
        let type = card.kind.wireType
        let inst = card.instance
        switch card.kind {
        case .holiday:
            guard isDue(card, every: 6 * 3600, force: force),
                  let h = holidays.nextHoliday() else { return nil }
            return .init(type: type, inst: inst, payload: DashProtocol.holidayPayload(
                daysUntil: h.daysUntil, month: h.month, day: h.day, name: h.name))

        case .weather:
            guard isDue(card, every: 600, force: force) else { return nil }
            await weather.refreshIfStale()
            guard let s = weather.snapshot else { return nil }
            return .init(type: type, inst: inst, payload: DashProtocol.weatherPayload(
                tempC: s.tempC, rhPct: s.rhPct, icon: s.icon, warnMask: s.warnMask,
                uvX10: s.uvX10, tmax: s.tmax, tmin: s.tmin))

        case .aqhi:
            guard isDue(card, every: 1200, force: force) else { return nil }
            await aqhi.refreshIfStale()
            guard let s = aqhi.snapshot else { return nil }
            return .init(type: type, inst: inst, payload: DashProtocol.aqhiPayload(
                generalBand: s.generalBand, roadsideBand: s.roadsideBand, risk: s.risk))

        case .hospital:
            guard isDue(card, every: 900, force: force),
                  let name = card.params["hospital"] else { return nil }
            await hospitals.refreshIfStale()
            let band = hospitals.band(for: name)
            guard band > 0 else { return nil }
            return .init(type: type, inst: inst,
                         payload: DashProtocol.hospitalPayload(waitBand: band))

        case .hsi:
            let interval: TimeInterval = FinanceService.isMarketHours() ? 900 : 6 * 3600
            guard isDue(card, every: interval, force: force) else { return nil }
            await finance.refreshHSIIfStale()
            guard let s = finance.hsi else { return nil }
            var flags: UInt8 = s.marketOpen ? 0x01 : 0
            if finance.hsiAgeMinutes > 60 { flags |= 0x02 }
            return .init(type: type, inst: inst, payload: DashProtocol.hsiPayload(
                levelX100: s.levelX100, changeBp: s.changeBp, flags: flags))

        case .fx:
            guard isDue(card, every: 3600, force: force) else { return nil }
            await finance.refreshFXIfStale()
            let wanted: [UInt8] = [1, 2, 5]  // USD, CNY, JPY(/100)
            let pairs = wanted.compactMap { code in
                finance.fxRates[code].map { (code: code, rateX10000: $0) }
            }
            guard !pairs.isEmpty else { return nil }
            return .init(type: type, inst: inst, payload: DashProtocol.fxPayload(pairs))

        case .tide:
            guard isDue(card, every: 1800, force: force) else { return nil }
            let station = card.params["station"] ?? "QUB"
            let events = await tides.nextEvents(station: station)
            guard !events.isEmpty else { return nil }
            return .init(type: type, inst: inst, payload: DashProtocol.tidePayload(
                events.map { ($0.kind, $0.minOfDay, $0.heightDm) }))

        case .carpark:
            guard isDue(card, every: 110, force: force),
                  let parkID = card.params["parkId"],
                  let v = carparks.vacancies[parkID] else { return nil }
            let total = carparks.info(for: parkID)?.totalSpaces ?? 0
            return .init(type: type, inst: inst, payload: DashProtocol.carparkPayload(
                vacant: v.vacant, total: total, flags: v.closed ? 0x01 : 0))

        case .transit:
            guard isDue(card, every: 110, force: force), !card.params.isEmpty,
                  let etas = await transit.fetch(params: card.params) else { return nil }
            return .init(type: type, inst: inst, payload: DashProtocol.transitPayload(
                eta1: etas.minutes[0], eta2: etas.minutes[1], eta3: etas.minutes[2],
                flags: etas.flags))

        case .beach:
            // No clean live feed (EPD publishes HTML only) — card stays "--"
            // until a machine-readable source lands.
            return nil

        case .tunnel, .route, .meters, .fuel:
            return nil  // fed by the legacy characteristics, not WidgetData
        case .transitBoard, .mtrBoard:
            return nil  // handled in push() — expands to transit instances 0..3

        // Full-screen skins read an underlying widget; push it on instance 0.
        case .weatherSkin:
            guard isDue(card, every: 600, force: force) else { return nil }
            await weather.refreshIfStale()
            guard let s = weather.snapshot else { return nil }
            return .init(type: DashProtocol.CardWire.weather, inst: 0,
                         payload: DashProtocol.weatherPayload(
                            tempC: s.tempC, rhPct: s.rhPct, icon: s.icon, warnMask: s.warnMask,
                            uvX10: s.uvX10, tmax: s.tmax, tmin: s.tmin))
        case .tideSkin:
            guard isDue(card, every: 1800, force: force) else { return nil }
            let events = await tides.nextEvents(station: card.params["station"] ?? "QUB")
            guard !events.isEmpty else { return nil }
            return .init(type: DashProtocol.CardWire.tide, inst: 0,
                         payload: DashProtocol.tidePayload(
                            events.map { ($0.kind, $0.minOfDay, $0.heightDm) }))
        case .tollSkin, .clockSkin:
            return nil  // computed on-board (toll engine / clock) — no data push
        case .trafficNews:
            return nil  // handled in push() — count payload + dynamic headline label
        }
    }
}
