// Phone dashboard model + shared city formatters — pure-logic locks.
import XCTest
@testable import HKCarDash

final class DashboardConfigTests: XCTestCase {

    override func tearDown() {
        DashboardConfig.clearStored()
        super.tearDown()
    }

    func testDefaultConfigHasDrivingPlusCity() {
        let cfg = DashboardConfig.defaultConfig()
        let kinds = cfg.cards.map(\.kind)
        XCTAssertEqual(kinds, [.toll, .harbour, .routes, .fuel, .weather, .aqhi])
    }

    func testSaveLoadRoundTrip() {
        var cfg = DashboardConfig.defaultConfig()
        cfg.cards.append(DashCard(kind: .transit,
                                  params: ["op": "kmb", "route": "296D", "stop": "ABC", "dir": "O"],
                                  label: "296D往尚德"))
        cfg.save()
        let loaded = DashboardConfig.load()
        XCTAssertEqual(loaded?.cards.count, 7)
        XCTAssertEqual(loaded?.cards.last?.label, "296D往尚德")
    }

    func testCurrentFallsBackToDefault() {
        DashboardConfig.clearStored()
        XCTAssertEqual(DashboardConfig.current.cards.count, 6)
    }

    func testFavoriteKeySemantics() {
        // HK-wide / singleton cards collapse to the kind
        XCTAssertEqual(DashCard(kind: .weather).favoriteKey, "weather")
        XCTAssertEqual(DashCard(kind: .toll).favoriteKey, "toll")
        // Personalized cards get a stable, per-card id (survives param/line edits)
        let c = DashCard(kind: .transit)
        XCTAssertTrue(c.favoriteKey.hasPrefix("transit#"))
        XCTAssertEqual(c.favoriteKey, c.favoriteKey)
        XCTAssertNotEqual(DashCard(kind: .carpark).favoriteKey,
                          DashCard(kind: .carpark).favoriteKey)
    }

    func testTransitLinesRoundTrip() {
        var card = DashCard(kind: .transit)
        card.transitLines = [
            TransitLine(params: ["op": "kmb", "route": "296D", "stop": "X", "dir": "O"],
                        label: "296D往尚德"),
            TransitLine(params: ["op": "mtr", "line": "TKL", "sta": "TKO", "dir": "UP"],
                        label: "將軍澳往寶琳"),
        ]
        XCTAssertEqual(card.transitLines.count, 2)
        XCTAssertEqual(card.label, "296D、將軍澳往寶琳")   // route-number summary

        var cfg = DashboardConfig.defaultConfig(); cfg.cards.append(card); cfg.save()
        let loaded = DashboardConfig.load()!.cards.last!
        XCTAssertEqual(loaded.transitLines.count, 2)
        XCTAssertEqual(loaded.transitLines.first?.params["route"], "296D")
    }

    func testLegacySingleLineTransitReadsAsOneLine() {
        let card = DashCard(kind: .transit,
                            params: ["op": "kmb", "route": "1", "stop": "Y", "dir": "O"],
                            label: "1往中環")
        XCTAssertEqual(card.transitLines.count, 1)
        XCTAssertEqual(card.transitLines.first?.label, "1往中環")
    }

    func testCardsOfAndResolveByKey() {
        var cfg = DashboardConfig.defaultConfig()
        let cp = DashCard(kind: .carpark, params: ["parkId": "12"], label: "淘大商場")
        cfg.cards.append(cp)
        XCTAssertEqual(cfg.cards(of: .carpark).count, 1)
        XCTAssertEqual(cfg.card(favoriteKey: cp.favoriteKey)?.label, "淘大商場")
        XCTAssertNil(cfg.card(favoriteKey: "transit?route=1"))
    }

    // MARK: CityFormat

    func testWeatherWarningPriority() {
        // T8 (bit2) + amber rain (bit5) both active → highest of each group
        let mask: UInt16 = (1 << 2) | (1 << 5)
        let w = CityFormat.weatherWarnings(mask)
        XCTAssertEqual(w.first, "八號風球")
        XCTAssertTrue(w.contains("黃色暴雨"))
        XCTAssertTrue(CityFormat.weatherWarnings(0).isEmpty)
    }

    func testAQHIBandText() {
        XCTAssertEqual(CityFormat.aqhiBandText(0), "--")
        XCTAssertEqual(CityFormat.aqhiBandText(11), "10+")
        XCTAssertEqual(CityFormat.aqhiBandText(7), "7")
    }

    func testHSILevelTextGroups() {
        XCTAssertEqual(CityFormat.hsiLevelText(2_450_050), "24,500")
    }

    func testTransitSplitLabel() {
        XCTAssertEqual(CityFormat.transitSplitLabel("296D往粉嶺站").route, "296D")
        XCTAssertEqual(CityFormat.transitSplitLabel("296D往粉嶺站").dest, "往粉嶺站")
        XCTAssertEqual(CityFormat.transitSplitLabel("將軍澳往寶琳").route, "")
    }

    func testTideTimeText() {
        XCTAssertEqual(CityFormat.tideTimeText(512), "08:32")
        XCTAssertEqual(CityFormat.tideTimeText(1440 + 64), "明 01:04")
    }

    func testFXRateText() {
        XCTAssertEqual(CityFormat.fxRateText(78394), "7.8394")
        XCTAssertEqual(CityFormat.fxRateText(nil), "--")
    }

    // MARK: Phase 1A — legacy layout encode/decode, move/resize identity, freshness

    func testLegacyLayoutDecodeWithoutWidthPreservesIdentityAndParams() throws {
        let transitID = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
        let carparkID = UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!
        let legacyJSON = """
        {
          "cards": [
            {
              "id": "\(transitID.uuidString)",
              "kind": "transit",
              "params": {"op": "kmb", "route": "1A", "stop": "STOP01", "dir": "O"},
              "label": "1A往尖沙咀碼頭"
            },
            {
              "id": "\(carparkID.uuidString)",
              "kind": "carpark",
              "params": {"parkId": "42"},
              "label": "海港停車場"
            },
            {
              "id": "99999999-8888-7777-6666-555555555555",
              "kind": "weather",
              "params": {},
              "label": ""
            }
          ]
        }
        """.data(using: .utf8)!

        let decoded = try JSONDecoder().decode(DashboardConfig.self, from: legacyJSON)
        XCTAssertEqual(decoded.cards.count, 3)

        let transit = decoded.cards[0]
        XCTAssertEqual(transit.id, transitID)
        XCTAssertEqual(transit.favoriteKey, "transit#\(transitID.uuidString)")
        XCTAssertEqual(transit.params["route"], "1A")
        XCTAssertEqual(transit.label, "1A往尖沙咀碼頭")
        XCTAssertNil(transit.width)
        XCTAssertEqual(transit.effectiveWidth, .wide)

        let carpark = decoded.cards[1]
        XCTAssertEqual(carpark.id, carparkID)
        XCTAssertEqual(carpark.favoriteKey, "carpark#\(carparkID.uuidString)")
        XCTAssertNil(carpark.width)
        XCTAssertEqual(carpark.effectiveWidth, .compact)

        // Unknown future width strings must degrade to nil instead of breaking decode
        let unknownWidthJSON = """
        {"cards":[{"id":"\(carparkID.uuidString)","kind":"weather","params":{},"label":"","width":"ultraWide"}]}
        """.data(using: .utf8)!
        let degraded = try JSONDecoder().decode(DashboardConfig.self, from: unknownWidthJSON)
        XCTAssertNil(degraded.cards.first?.width)
        XCTAssertEqual(degraded.cards.first?.effectiveWidth, .compact)
    }

    func testWidthPreferenceEncodeDecodeRoundTrip() throws {
        let cardID = UUID()
        var cfg = DashboardConfig(cards: [
            DashCard(id: cardID, kind: .weather, width: .wide),
            DashCard(kind: .toll, width: .compact),
            DashCard(kind: .sushiro), // width == nil
        ])
        cfg.save()

        let loaded = try XCTUnwrap(DashboardConfig.load())
        XCTAssertEqual(loaded.cards.count, 3)
        XCTAssertEqual(loaded.cards[0].id, cardID)
        XCTAssertEqual(loaded.cards[0].width, .wide)
        XCTAssertEqual(loaded.cards[1].width, .compact)
        XCTAssertNil(loaded.cards[2].width)
        XCTAssertEqual(loaded.cards[2].effectiveWidth, .wide)
    }

    func testMoveAndResizePreserveCardIdentityAndFavoriteKey() {
        let transitID = UUID()
        let weatherID = UUID()
        let carparkID = UUID()
        var cfg = DashboardConfig(cards: [
            DashCard(id: transitID, kind: .transit,
                     params: ["op": "kmb", "route": "1A", "stop": "S1", "dir": "O"],
                     label: "1A往尖沙咀碼頭"),
            DashCard(id: weatherID, kind: .weather),
            DashCard(id: carparkID, kind: .carpark, params: ["parkId": "99"], label: "海港停車場"),
        ])
        let origTransitKey = cfg.cards[0].favoriteKey
        let origCarparkKey = cfg.cards[2].favoriteKey

        // Resize weather (compact -> wide) and transit (wide -> compact)
        XCTAssertTrue(cfg.toggleWidth(forCardID: weatherID))
        XCTAssertTrue(cfg.toggleWidth(forCardID: transitID))
        XCTAssertEqual(cfg.cards[0].id, transitID)
        XCTAssertEqual(cfg.cards[0].favoriteKey, origTransitKey)
        XCTAssertEqual(cfg.cards[0].width, .compact)
        XCTAssertEqual(cfg.cards[1].width, .wide)

        // Drag reorder: move carpark to transit's slot
        XCTAssertTrue(cfg.moveCard(fromID: carparkID, toID: transitID))
        XCTAssertEqual(cfg.cards.map(\.id), [carparkID, transitID, weatherID])
        XCTAssertEqual(cfg.cards[0].favoriteKey, origCarparkKey)
        XCTAssertEqual(cfg.cards[0].params["parkId"], "99")
        XCTAssertEqual(cfg.cards[1].favoriteKey, origTransitKey)
        XCTAssertEqual(cfg.cards[1].params["route"], "1A")

        // Accessible step move: shift transit down by +1
        XCTAssertTrue(cfg.moveCard(id: transitID, by: 1))
        XCTAssertEqual(cfg.cards.map(\.id), [carparkID, weatherID, transitID])
        XCTAssertEqual(cfg.card(favoriteKey: origTransitKey)?.id, transitID)
        XCTAssertEqual(cfg.card(favoriteKey: origCarparkKey)?.id, carparkID)
    }

    func testTwoColumnGridRowPacking() {
        let a = DashCard(kind: .transit)                  // wide
        let b = DashCard(kind: .weather)                  // compact
        let c = DashCard(kind: .carpark)                  // compact
        let d = DashCard(kind: .toll)                     // wide
        let e = DashCard(kind: .aqhi)                     // compact (trailing single)
        let rows = DashboardGridRow.pack([a, b, c, d, e])
        XCTAssertEqual(rows, [
            .full(a),
            .pair(b, c),
            .full(d),
            .pair(e, nil),
        ])
    }

    func testTransitFreshnessLabelsTruthfulAndStale() {
        let base = ISO8601DateFormatter().date(from: "2026-07-17T14:32:00+08:00")!
        let fresh = TransitFreshness(fetchedAt: base, isFallbackCache: false, loadAttempted: true)
        XCTAssertFalse(fresh.isStale(now: base.addingTimeInterval(60)))
        XCTAssertEqual(fresh.widgetStatusText(now: base.addingTimeInterval(60)), "14:32 更新")

        // Aged beyond 5 minutes becomes stale truthfully
        XCTAssertTrue(fresh.isStale(now: base.addingTimeInterval(6 * 60)))
        XCTAssertEqual(fresh.widgetStatusText(now: base.addingTimeInterval(6 * 60)), "舊快照 · 14:32")

        // Fallback cache is immediately flagged stale even if recent
        let fallback = TransitFreshness(fetchedAt: base, isFallbackCache: true, loadAttempted: true)
        XCTAssertTrue(fallback.isStale(now: base.addingTimeInterval(10)))
        XCTAssertEqual(fallback.appStatusText(now: base.addingTimeInterval(10)), "舊資料 · 14:32")

        // No data after fetch attempt
        let noData = TransitFreshness(fetchedAt: nil, isFallbackCache: false, loadAttempted: true)
        XCTAssertEqual(noData.appStatusText(now: base), "暫無即時資料")
        XCTAssertEqual(noData.widgetStatusText(now: base), "暫無資料")
    }

    func testTransitWidgetAbsoluteArrivalElapsedAndStaleTransition() {
        let observed = ISO8601DateFormatter().date(from: "2026-07-17T14:32:00+08:00")!

        // 3 min observed at 14:32 -> absolute HK local arrival "14:35", not elapsed at 14:32
        let fresh = TransitWidgetArrival.resolve(
            minutes: 3, observedAt: observed, displayDate: observed)
        XCTAssertEqual(fresh.text, "14:35")
        XCTAssertFalse(fresh.isElapsed)

        // At stale transition (14:37, 5 min later), 14:35 has elapsed while keeping truthful time
        let staleDisplay = observed.addingTimeInterval(5 * 60)
        let elapsed = TransitWidgetArrival.resolve(
            minutes: 3, observedAt: observed, displayDate: staleDisplay)
        XCTAssertEqual(elapsed.text, "14:35")
        XCTAssertTrue(elapsed.isElapsed)

        // Arriving sentinel: "即到" while fresh, flips to "已過" once elapsed
        let arrivingFresh = TransitWidgetArrival.resolve(
            minutes: DashProtocol.etaArriving, observedAt: observed,
            displayDate: observed.addingTimeInterval(30))
        XCTAssertEqual(arrivingFresh.kind, .arriving)
        XCTAssertEqual(arrivingFresh.text, "即到")
        XCTAssertFalse(arrivingFresh.isElapsed)

        let arrivingElapsed = TransitWidgetArrival.resolve(
            minutes: DashProtocol.etaArriving, observedAt: observed,
            displayDate: observed.addingTimeInterval(180))
        XCTAssertEqual(arrivingElapsed.kind, .arriving)
        XCTAssertEqual(arrivingElapsed.text, "已過")
        XCTAssertTrue(arrivingElapsed.isElapsed)

        // Preserve unknown, timetable-only scheduled, and no-service semantics
        XCTAssertEqual(
            TransitWidgetArrival.resolve(minutes: DashProtocol.etaNA, flags: 0,
                                         observedAt: observed, displayDate: observed).text,
            "—")
        XCTAssertEqual(
            TransitWidgetArrival.resolve(minutes: DashProtocol.etaNA, flags: 0x01,
                                         observedAt: observed, displayDate: observed).text,
            "預定")
        XCTAssertEqual(
            TransitWidgetArrival.resolve(minutes: DashProtocol.etaNoService,
                                         observedAt: observed, displayDate: observed).text,
            "尾班")
        XCTAssertEqual(
            TransitWidgetArrival.resolve(minutes: 4, observedAt: nil, displayDate: observed).text,
            "—")

        // Timeline builder emits both immediate and stale-transition entry dates inside 15m budget
        let freshness = TransitFreshness(fetchedAt: observed, isFallbackCache: false, loadAttempted: true)
        let dates = TransitWidgetArrival.timelineEntryDates(
            now: observed, freshness: freshness, refreshInterval: 15 * 60)
        XCTAssertEqual(dates.count, 2)
        XCTAssertEqual(dates[0], observed)
        XCTAssertEqual(dates[1], observed.addingTimeInterval(TransitFreshness.staleThresholdSeconds))
        XCTAssertFalse(freshness.isStale(now: dates[0]))
        XCTAssertTrue(freshness.isStale(now: dates[1]))
        XCTAssertEqual(freshness.widgetStatusText(now: dates[0]), "14:32 更新")
        XCTAssertEqual(freshness.widgetStatusText(now: dates[1]), "舊快照 · 14:32")

        // Already-stale fallback cache emits only the single immediate entry
        let staleFreshness = TransitFreshness(fetchedAt: observed, isFallbackCache: true, loadAttempted: true)
        let staleDates = TransitWidgetArrival.timelineEntryDates(
            now: observed, freshness: staleFreshness, refreshInterval: 15 * 60)
        XCTAssertEqual(staleDates, [observed])
    }

    func testMultiRouteObservationAggregationOrderIndependentAndMissingTruthful() {
        let olderCache = ISO8601DateFormatter().date(from: "2026-07-17T14:15:00+08:00")!
        let liveNow = ISO8601DateFormatter().date(from: "2026-07-17T14:32:00+08:00")!

        // Order A: cached then live -> must still report oldest valid (14:15) + fallback stale
        let cachedFirst = TransitObservationSummary.aggregate([
            (observedAt: olderCache, isFallbackCache: true),
            (observedAt: liveNow, isFallbackCache: false),
        ])
        // Order B: live then cached -> identical aggregate
        let liveFirst = TransitObservationSummary.aggregate([
            (observedAt: liveNow, isFallbackCache: false),
            (observedAt: olderCache, isFallbackCache: true),
        ])
        XCTAssertEqual(cachedFirst, liveFirst)
        XCTAssertEqual(cachedFirst.oldestObservedAt, olderCache)
        XCTAssertTrue(cachedFirst.hasFallbackCache)
        XCTAssertEqual(cachedFirst.missingCount, 0)
        XCTAssertEqual(cachedFirst.freshness.widgetStatusText(now: liveNow), "舊快照 · 14:15")

        // Partial missing source: keeps valid timestamp AND indicates partial missing truthfully
        let partialA = TransitObservationSummary.aggregate([
            (observedAt: liveNow, isFallbackCache: false),
            (observedAt: nil, isFallbackCache: false),
        ])
        let partialB = TransitObservationSummary.aggregate([
            (observedAt: nil, isFallbackCache: false),
            (observedAt: liveNow, isFallbackCache: false),
        ])
        XCTAssertEqual(partialA, partialB)
        XCTAssertEqual(partialA.oldestObservedAt, liveNow)
        XCTAssertEqual(partialA.missingCount, 1)
        XCTAssertTrue(partialA.freshness.hasMissingSource)
        XCTAssertEqual(partialA.freshness.widgetStatusText(now: liveNow), "部分缺資料 · 14:32")
        XCTAssertEqual(partialA.freshness.widgetStatusText(now: liveNow.addingTimeInterval(6 * 60)),
                       "部分缺資料 · 舊快照 14:32")

        // All sources missing -> "暫無資料"
        let allMissing = TransitObservationSummary.aggregate([
            (observedAt: nil, isFallbackCache: false),
            (observedAt: nil, isFallbackCache: false),
        ])
        XCTAssertNil(allMissing.oldestObservedAt)
        XCTAssertEqual(allMissing.missingCount, 2)
        XCTAssertEqual(allMissing.freshness.widgetStatusText(now: liveNow), "暫無資料")
    }

    func testUpsertKMBTransitCardMigratesLegacyAndPreventsDuplicates() throws {
        let legacyID = UUID(uuidString: "12345678-1234-1234-1234-1234567890AB")!
        let legacyCard = DashCard(
            id: legacyID,
            kind: .transit,
            params: ["op": "kmb", "stop": "STOP_NORTH", "route": "1A", "dir": "O"],
            label: "1A往中秀茂坪")
        let origFavoriteKey = legacyCard.favoriteKey
        var cfg = DashboardConfig(cards: [legacyCard])

        // Re-adding the same KMB stop+route+dir+serviceType enriches legacy card in place
        // without creating a duplicate or changing its UUID/favoriteKey.
        let first = cfg.upsertKMBTransitCard(
            stopId: "STOP_NORTH", stopName: "旺角奶路臣街",
            route: "1A", dir: "O", serviceType: "1", destTc: "中秀茂坪", seq: 12)
        XCTAssertEqual(first, .updatedExisting(legacyID))
        XCTAssertEqual(cfg.cards.count, 1)
        XCTAssertEqual(cfg.cards[0].id, legacyID)
        XCTAssertEqual(cfg.cards[0].favoriteKey, origFavoriteKey)
        XCTAssertEqual(cfg.cards[0].transitLines.first?.stopName, "旺角奶路臣街")
        XCTAssertEqual(cfg.cards[0].transitLines.first?.destName, "中秀茂坪")
        XCTAssertEqual(cfg.cards[0].transitLines.first?.stopSeq, 12)

        // Adding the exact same choice again is a no-op duplicate check.
        let second = cfg.upsertKMBTransitCard(
            stopId: "STOP_NORTH", stopName: "旺角奶路臣街",
            route: "1A", dir: "O", serviceType: "1", destTc: "中秀茂坪", seq: 12)
        XCTAssertEqual(second, .alreadyExists(legacyID))
        XCTAssertEqual(cfg.cards.count, 1)

        // Same stop name on opposite side (different stopId) MUST add a distinct card.
        let sameNamePair = cfg.upsertKMBTransitCard(
            stopId: "STOP_SOUTH", stopName: "旺角奶路臣街",
            route: "1A", dir: "O", serviceType: "1", destTc: "中秀茂坪", seq: 12)
        if case .added(let newID) = sameNamePair {
            XCTAssertNotEqual(newID, legacyID)
        } else {
            XCTFail("Expected distinct card for same-name pair with different stopId")
        }
        XCTAssertEqual(cfg.cards.count, 2)

        // Different service_type on same stop MUST add a distinct card.
        let specialBranch = cfg.upsertKMBTransitCard(
            stopId: "STOP_NORTH", stopName: "旺角奶路臣街",
            route: "1A", dir: "O", serviceType: "2", destTc: "秀茂坪(特別班)", seq: 12)
        if case .added = specialBranch {
            XCTAssertEqual(cfg.cards.count, 3)
        } else {
            XCTFail("Expected distinct card for different KMB service_type")
        }

        // Circular route repeat call at same stop with different seq MUST add a distinct card.
        let repeatSeq = cfg.upsertKMBTransitCard(
            stopId: "STOP_NORTH", stopName: "旺角奶路臣街",
            route: "1A", dir: "O", serviceType: "1", destTc: "中秀茂坪", seq: 24)
        if case .added = repeatSeq {
            XCTAssertEqual(cfg.cards.count, 4)
        } else {
            XCTFail("Expected distinct card for different KMB stop sequence")
        }
    }

    func testUpsertKMBTransitCardUpdatesUniqueRenamedAndRenumberedStopPreservingUUID() throws {
        var cfg = DashboardConfig(cards: [])
        let added = cfg.upsertKMBTransitCard(
            stopId: "STOP_UNIQ", stopName: "舊站名",
            route: "1A", dir: "O", serviceType: "1", destTc: "中秀茂坪", seq: 12,
            isUniqueAtStop: true)
        guard case .added(let origID) = added else {
            return XCTFail("Expected initial card to be added")
        }
        let origFavoriteKey = cfg.cards[0].favoriteKey

        // Unique stop is later renumbered (12 -> 15) and renamed -> containsKMBChoice recognizes it
        // and upsert updates the existing card in place while preserving UUID and favoriteKey.
        XCTAssertTrue(cfg.containsKMBChoice(
            stopId: "STOP_UNIQ", route: "1A", dir: "O", serviceType: "1", seq: 15,
            isUniqueAtStop: true))

        let updated = cfg.upsertKMBTransitCard(
            stopId: "STOP_UNIQ", stopName: "新站名",
            route: "1A", dir: "O", serviceType: "1", destTc: "秀茂坪總站", seq: 15,
            isUniqueAtStop: true)
        XCTAssertEqual(updated, .updatedExisting(origID))
        XCTAssertEqual(cfg.cards.count, 1)
        XCTAssertEqual(cfg.cards[0].id, origID)
        XCTAssertEqual(cfg.cards[0].favoriteKey, origFavoriteKey)
        XCTAssertEqual(cfg.cards[0].label, "1A往秀茂坪總站")
        XCTAssertEqual(cfg.cards[0].transitLines.first?.stopName, "新站名")
        XCTAssertEqual(cfg.cards[0].transitLines.first?.destName, "秀茂坪總站")
        XCTAssertEqual(cfg.cards[0].transitLines.first?.stopSeq, 15)

        // When two circular visits already exist for the same stop+route+dir+serviceType,
        // even isUniqueAtStop: true must never ambiguously overwrite either visit.
        var circularCfg = DashboardConfig(cards: [])
        circularCfg.upsertKMBTransitCard(
            stopId: "STOP_CIRC", stopName: "循環站",
            route: "2A", dir: "O", serviceType: "1", destTc: "美孚", seq: 3,
            isUniqueAtStop: false)
        circularCfg.upsertKMBTransitCard(
            stopId: "STOP_CIRC", stopName: "循環站",
            route: "2A", dir: "O", serviceType: "1", destTc: "樂華", seq: 24,
            isUniqueAtStop: false)
        XCTAssertEqual(circularCfg.cards.count, 2)
        XCTAssertFalse(circularCfg.containsKMBChoice(
            stopId: "STOP_CIRC", route: "2A", dir: "O", serviceType: "1", seq: 10,
            isUniqueAtStop: true))
    }

    func testTwoVisitRouteWithSingleVisibleBoardRowDoesNotMisidentifyOrOverwriteOtherVisit() throws {
        // Official /route-stop/ for 2A/O/1 visits STOP_CIRC twice (seq 3 and seq 24).
        let routeStopJSON = """
        {"data":[
          {"route":"2A","bound":"O","service_type":"1","seq":"3","stop":"STOP_CIRC"},
          {"route":"2A","bound":"O","service_type":"1","seq":"12","stop":"STOP_MID"},
          {"route":"2A","bound":"O","service_type":"1","seq":"24","stop":"STOP_CIRC"}
        ]}
        """.data(using: .utf8)!
        let routeStops = TransitCatalog.parseKMBRouteStops(routeStopJSON, stopsById: [:])
        let membership = TransitCatalog.kmbStopVisitMembership(stopId: "STOP_CIRC", in: routeStops)
        XCTAssertEqual(membership, .repeated(seqs: [3, 24]))

        // User already saved visit seq 3 on Today.
        var cfg = DashboardConfig(cards: [])
        let added3 = cfg.upsertKMBTransitCard(
            stopId: "STOP_CIRC", stopName: "循環站",
            route: "2A", dir: "O", serviceType: "1", destTc: "美孚", seq: 3,
            isUniqueAtStop: false)
        guard case .added(let visit3ID) = added3 else {
            return XCTFail("Expected visit 3 to be added")
        }

        // Stop board currently returns ONLY ONE visible row (visit seq 24).
        // A single board row must NEVER infer uniqueness — it only flags a renumbering
        // candidate for on-demand canonical verification.
        XCTAssertTrue(cfg.hasRenumberingCandidate(
            stopId: "STOP_CIRC", route: "2A", dir: "O", serviceType: "1", seq: 24))
        // Exact match on seq 3 is NOT a renumbering candidate (no unnecessary /route-stop/ fetch).
        XCTAssertFalse(cfg.hasRenumberingCandidate(
            stopId: "STOP_CIRC", route: "2A", dir: "O", serviceType: "1", seq: 3))

        let provenUnique: Bool = {
            if case .unique(let seq) = membership { return seq == 24 }
            return false
        }()
        XCTAssertFalse(provenUnique)

        // "已在今日" MUST be false for visit 24, and tapping "加到今日" MUST add a distinct card
        // without overwriting visit 3's UUID or stopSeq.
        XCTAssertFalse(cfg.containsKMBChoice(
            stopId: "STOP_CIRC", route: "2A", dir: "O", serviceType: "1", seq: 24,
            isUniqueAtStop: provenUnique))

        let added24 = cfg.upsertKMBTransitCard(
            stopId: "STOP_CIRC", stopName: "循環站",
            route: "2A", dir: "O", serviceType: "1", destTc: "樂華", seq: 24,
            isUniqueAtStop: provenUnique)
        guard case .added(let visit24ID) = added24 else {
            return XCTFail("Expected distinct card for visit 24 instead of overwriting visit 3")
        }
        XCTAssertNotEqual(visit24ID, visit3ID)
        XCTAssertEqual(cfg.cards.count, 2)
        XCTAssertEqual(cfg.cards[0].id, visit3ID)
        XCTAssertEqual(cfg.cards[0].transitLines.first?.stopSeq, 3)
        XCTAssertEqual(cfg.cards[1].id, visit24ID)
        XCTAssertEqual(cfg.cards[1].transitLines.first?.stopSeq, 24)
    }
}
