// The toll widget's whole value is that it flips at the exact moment the price
// changes. That relies on TollEngine.nextChangeSec being honest, so assert the
// timeline logic against the official schedule vectors (docs/toll-schedule.md).
import CoreLocation
import MapKit
import XCTest
@testable import HKCarDash

final class TollTimelineTests: XCTestCase {

    /// Walk the same next-change chain the widget's TimelineProvider walks and
    /// check every hop lands exactly on a real price change.
    func testTimelineHopsLandOnRealChanges() {
        for sunPH in [false, true] {
            var sec = 0
            var hops = 0
            while sec < 86400, hops < 200 {
                let results = TollEngine.Crossing.allCases.map {
                    TollEngine.query($0, secOfDay: sec, sundayOrPH: sunPH)
                }
                let next = results.map(\.nextChangeSec).min() ?? 86400
                guard next < 86400 else { break }

                // At least one crossing must actually change value at `next`
                let changed = TollEngine.Crossing.allCases.contains { c in
                    TollEngine.query(c, secOfDay: next - 1, sundayOrPH: sunPH).dollars
                        != TollEngine.query(c, secOfDay: next, sundayOrPH: sunPH).dollars
                }
                XCTAssertTrue(changed,
                              "timeline hop to \(next)s (\(sunPH ? "Sun/PH" : "weekday")) changes nothing")
                sec = next
                hops += 1
            }
            XCTAssertGreaterThan(hops, 5, "expected several price changes per day")
            XCTAssertLessThan(hops, 200, "timeline must not thrash")
        }
    }

    /// A weekday morning ramp steps every 2 minutes — the timeline must not
    /// collapse those into one entry, or the widget would show a stale price.
    func testRampStepsAreDistinctEntries() {
        // 07:31 weekday: CHT is mid-ramp, next step is 07:32
        let sec = 7 * 3600 + 31 * 60
        let r = TollEngine.query(.cht, secOfDay: sec, sundayOrPH: false)
        XCTAssertEqual(r.nextChangeSec, 7 * 3600 + 32 * 60)
        XCTAssertNotEqual(r.nextDollars, r.dollars)
    }

    func testNoChangesLateAtNight() {
        let r = TollEngine.query(.whc, secOfDay: 23 * 3600, sundayOrPH: false)
        XCTAssertEqual(r.nextChangeSec, 86400)   // widget shows "今日冇再轉價"
        XCTAssertEqual(r.dollars, 20)
    }
}

final class MapRegionTests: XCTestCase {
    private func makeStore() -> MeterStore {
        let store = MeterStore()
        let csv = """
        \u{FEFF}2026-07-11\r
        ,,,,,,,,,,,,,,,,,,,,,,,\r
        PoleId,ParkingSpaceId,Region,Region_tc,Region_sc,District,District_tc,District_sc,SubDistrict,SubDistrict_tc,SubDistrict_sc,Street,Street_tc,Street_sc,SectionOfStreet,SectionOfStreet_tc,SectionOfStreet_sc,Latitude,Longitude,VehicleType,LPP,OperatingPeriod,TimeUnit,PaymentUnit\r
        1,1A,HONG KONG,香港島,香港岛,WAN CHAI,灣仔,湾仔,WAN CHAI,灣仔,湾仔,LOCKHART ROAD,駱克道,骆克道,X,X,X,22.2800,114.1750,A,120,A,15,2\r
        2,2A,KOWLOON,九龍,九龙,YAU TSIM MONG,油尖旺,油尖旺,MONG KOK,旺角,旺角,NATHAN ROAD,彌敦道,弥敦道,X,X,X,22.3200,114.1690,A,60,A,15,2\r
        3,3A,KOWLOON,九龍,九龙,YAU TSIM MONG,油尖旺,油尖旺,MONG KOK,旺角,旺角,NATHAN ROAD,彌敦道,弥敦道,X,X,X,22.3201,114.1691,G,60,A,15,2\r
        90001,90001A,KOWLOON,九龍,九龙,TEST,測試,测试,TEST,測試,测试,TEST ROAD,測試路,测试路,X,X,X,22.3000,114.1700,A,60,A,15,2\r
        """
        store.ingest(Data(csv.utf8))
        return store
    }

    /// The map only materialises pins inside the visible rect; make sure the
    /// region query actually filters (a bug here means 20k annotations).
    func testRegionQueryFiltersToBounds() {
        let store = makeStore()
        // Goods-vehicle bay (G) and the >90000 test meter must be excluded
        XCTAssertEqual(store.count, 2)

        let region = MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: 22.2800, longitude: 114.1750),
            span: MKCoordinateSpan(latitudeDelta: 0.01, longitudeDelta: 0.01))
        let hits = store.spaces(inRegion: region)
        XCTAssertEqual(hits.count, 1)
        XCTAssertEqual(hits.first?.street, "駱克道")
        XCTAssertEqual(hits.first?.lpp, 120)
    }

    /// MKMapView can hand back a degenerate region before its first layout —
    /// Int(Double.nan) traps, so this must return empty, not crash.
    func testRegionQuerySurvivesDegenerateRegions() {
        let store = makeStore()
        let bad = [
            MKCoordinateRegion(center: .init(latitude: .nan, longitude: .nan),
                               span: .init(latitudeDelta: .nan, longitudeDelta: .nan)),
            MKCoordinateRegion(center: .init(latitude: 22.3, longitude: 114.17),
                               span: .init(latitudeDelta: 0, longitudeDelta: 0)),
            MKCoordinateRegion(center: .init(latitude: 22.3, longitude: 114.17),
                               span: .init(latitudeDelta: 180, longitudeDelta: 360)),
        ]
        for r in bad { XCTAssertTrue(store.spaces(inRegion: r).isEmpty) }
    }

    /// Concurrent loads must not publish `spaces` and `grid` out of step —
    /// that used to index the new array with a stale grid index and crash.
    func testConcurrentIngestAndRegionQueriesAreSafe() {
        let store = makeStore()
        let done = expectation(description: "concurrent")
        done.expectedFulfillmentCount = 2

        DispatchQueue.global().async {
            for _ in 0..<200 { store.ingest(Data(self.makeCSV().utf8)) }
            done.fulfill()
        }
        DispatchQueue.global().async {
            let r = MKCoordinateRegion(
                center: .init(latitude: 22.29, longitude: 114.17),
                span: .init(latitudeDelta: 0.1, longitudeDelta: 0.1))
            for _ in 0..<200 { _ = store.spaces(inRegion: r); _ = store.count; _ = store.allIDs }
            done.fulfill()
        }
        wait(for: [done], timeout: 20)
    }

    private func makeCSV() -> String {
        """
        \u{FEFF}2026-07-11\r
        ,,,,,,,,,,,,,,,,,,,,,,,\r
        PoleId,ParkingSpaceId,Region,Region_tc,Region_sc,District,District_tc,District_sc,SubDistrict,SubDistrict_tc,SubDistrict_sc,Street,Street_tc,Street_sc,SectionOfStreet,SectionOfStreet_tc,SectionOfStreet_sc,Latitude,Longitude,VehicleType,LPP,OperatingPeriod,TimeUnit,PaymentUnit\r
        1,1A,HONG KONG,香港島,香港岛,WAN CHAI,灣仔,湾仔,WAN CHAI,灣仔,湾仔,LOCKHART ROAD,駱克道,骆克道,X,X,X,22.2800,114.1750,A,120,A,15,2\r
        2,2A,KOWLOON,九龍,九龙,YAU TSIM MONG,油尖旺,油尖旺,MONG KOK,旺角,旺角,NATHAN ROAD,彌敦道,弥敦道,X,X,X,22.3200,114.1690,A,60,A,15,2\r
        """
    }
}

final class DemoModeTests: XCTestCase {
    /// The TD CSV is a third-party file; a duplicate ParkingSpaceId must not
    /// trap Dictionary(uniqueKeysWithValues:) and crash the map in demo mode.
    func testOccupancySnapshotToleratesDuplicateIDs() {
        let snap = DemoMode.occupancySnapshot(for: ["1A", "1A", "2B"])
        XCTAssertEqual(snap.count, 2)
        XCTAssertNotNil(snap["1A"])
        XCTAssertNotNil(snap["2B"])
    }

    /// Demo occupancy must be stable across calls, or pins would flicker colour
    /// on every 60 s refresh.
    func testOccupancyIsDeterministic() {
        let a = DemoMode.occupancy(for: "22730A")
        let b = DemoMode.occupancy(for: "22730A")
        XCTAssertEqual(a.working, b.working)
        XCTAssertEqual(a.vacant, b.vacant)
    }
}

final class ParkingMapAndEVTests: XCTestCase {
    func testMapAllFilterIncludesMetersCarparksAndEV() {
        XCTAssertTrue(MapLayer.both.showsMeters)
        XCTAssertTrue(MapLayer.both.showsCarparks)
        XCTAssertTrue(MapLayer.both.showsEV)

        XCTAssertTrue(MapLayer.meters.showsMeters)
        XCTAssertFalse(MapLayer.meters.showsCarparks)
        XCTAssertFalse(MapLayer.meters.showsEV)

        XCTAssertTrue(MapLayer.carparks.showsCarparks)
        XCTAssertFalse(MapLayer.carparks.showsEV)

        XCTAssertTrue(MapLayer.ev.showsEV)
        XCTAssertFalse(MapLayer.ev.showsMeters)
    }

    func testEVChargerParsePreservesUnknownVsZeroAvailability() throws {
        let json = """
        {"data":[
          {"id":1,"carParkCName":"海港充電站","location":{"lat":22.29,"lng":114.17},
           "numOfCharger":12,"availableCharger":4},
          {"id":2,"carParkCName":"爆滿充電站","location":{"lat":22.30,"lng":114.18},
           "numOfCharger":12,"availableCharger":0},
          {"id":3,"carParkCName":"缺可用數充電站","location":{"lat":22.31,"lng":114.19},
           "numOfCharger":12},
          {"id":4,"carParkCName":"Null可用數充電站","location":{"lat":22.32,"lng":114.20},
           "numOfCharger":8,"availableCharger":null},
          {"id":5,"carParkCName":"負一哨兵充電站","location":{"lat":22.33,"lng":114.21},
           "numOfCharger":6,"availableCharger":-1},
          {"id":6,"carParkCName":"缺總數與零可用","location":{"lat":22.34,"lng":114.22},
           "availableCharger":0},
          {"id":7,"carParkCName":"零總數充電站","location":{"lat":22.35,"lng":114.23},
           "numOfCharger":0,"availableCharger":0}
        ]}
        """.data(using: .utf8)!

        let chargers = try XCTUnwrap(EVChargerService.parse(json))
        XCTAssertEqual(chargers.count, 7)

        let byID = Dictionary(uniqueKeysWithValues: chargers.map { ($0.id, $0) })

        // Explicit positive availability -> free
        XCTAssertEqual(byID[1]?.available, 4)
        XCTAssertEqual(byID[1]?.total, 12)
        XCTAssertEqual(byID[1]?.state, .free)
        XCTAssertEqual(byID[1]?.availabilityText, "可用 4 / 12")

        // Explicit zero with positive total -> full (NOT unknown)
        XCTAssertEqual(byID[2]?.available, 0)
        XCTAssertEqual(byID[2]?.total, 12)
        XCTAssertEqual(byID[2]?.state, .full)
        XCTAssertEqual(byID[2]?.availabilityText, "可用 0 / 12")

        // Missing availableCharger -> unknown (MUST NOT become 0 / full)
        XCTAssertNil(byID[3]?.available)
        XCTAssertEqual(byID[3]?.total, 12)
        XCTAssertEqual(byID[3]?.state, .unknown)
        XCTAssertEqual(byID[3]?.availabilityText, "冇即時資料（共 12 支）")

        // Explicit null availableCharger -> unknown
        XCTAssertNil(byID[4]?.available)
        XCTAssertEqual(byID[4]?.state, .unknown)

        // Negative sentinel (-1) -> unknown
        XCTAssertNil(byID[5]?.available)
        XCTAssertEqual(byID[5]?.state, .unknown)

        // Missing total + 0 available -> unknown
        XCTAssertNil(byID[6]?.total)
        XCTAssertEqual(byID[6]?.state, .unknown)

        // Zero total -> unknown
        XCTAssertEqual(byID[7]?.total, 0)
        XCTAssertEqual(byID[7]?.state, .unknown)

        // Annotation subtitle surfaces unknown truthfully rather than "可用 0 / 12"
        let unknownAnn = EVAnnotation(charger: try XCTUnwrap(byID[3]))
        XCTAssertTrue(unknownAnn.subtitle?.contains("冇即時資料") == true)
        let fullAnn = EVAnnotation(charger: try XCTUnwrap(byID[2]))
        XCTAssertTrue(fullAnn.subtitle?.contains("可用 0 / 12") == true)
    }

    func testCombinedPinLayoutSeparatesOverlappingScreenPointsDeterministically() {
        let layout = CombinedPinLayout.compute(
            carparkPoints: [
                (id: "cp-same", point: CGPoint(x: 100, y: 100)),
                (id: "cp-east", point: CGPoint(x: 210, y: 100)),
                (id: "cp-multi", point: CGPoint(x: 300, y: 100)),
                (id: "cp-far", point: CGPoint(x: 500, y: 100)),
            ],
            evPoints: [
                (id: 101, point: CGPoint(x: 100, y: 100)),
                (id: 102, point: CGPoint(x: 200, y: 100)),
                (id: 103, point: CGPoint(x: 298, y: 100)),
                (id: 104, point: CGPoint(x: 302, y: 100)),
                (id: 105, point: CGPoint(x: 600, y: 100)),
            ])

        func frame(at p: CGPoint, offset: CGPoint, size: CGSize) -> CGRect {
            CGRect(
                x: p.x + offset.x - size.width / 2,
                y: p.y + offset.y - size.height / 2,
                width: size.width,
                height: size.height)
        }

        // Same projected point: separated horizontally with >= minGapPt gap and required priority.
        let cpSame = layout.carparkPresentation(id: "cp-same")
        let evSame = layout.evPresentation(id: 101)
        XCTAssertEqual(cpSame.displayPriority, .required)
        XCTAssertEqual(evSame.displayPriority, .required)
        let cpRect = frame(at: CGPoint(x: 100, y: 100), offset: cpSame.centerOffset, size: CombinedPinLayout.carparkPinSize)
        let evRect = frame(at: CGPoint(x: 100, y: 100), offset: evSame.centerOffset, size: CombinedPinLayout.evPinSize)
        XCTAssertFalse(cpRect.intersects(evRect))
        XCTAssertGreaterThanOrEqual(evRect.minX - cpRect.maxX, CombinedPinLayout.minGapPt)

        // Nearby pair preserves left/right screen order without overlapping.
        let cpEast = layout.carparkPresentation(id: "cp-east")
        let evWest = layout.evPresentation(id: 102)
        XCTAssertGreaterThan(cpEast.centerOffset.x, 0)
        XCTAssertLessThan(evWest.centerOffset.x, 0)
        XCTAssertFalse(
            frame(at: CGPoint(x: 210, y: 100), offset: cpEast.centerOffset, size: CombinedPinLayout.carparkPinSize)
                .intersects(frame(at: CGPoint(x: 200, y: 100), offset: evWest.centerOffset, size: CombinedPinLayout.evPinSize)))

        // Multi-overlap splits layers vertically without overlap.
        let cpMulti = layout.carparkPresentation(id: "cp-multi")
        let evMulti = layout.evPresentation(id: 103)
        XCTAssertLessThan(cpMulti.centerOffset.y, 0)
        XCTAssertGreaterThan(evMulti.centerOffset.y, 0)
        XCTAssertFalse(
            frame(at: CGPoint(x: 300, y: 100), offset: cpMulti.centerOffset, size: CombinedPinLayout.carparkPinSize)
                .intersects(frame(at: CGPoint(x: 298, y: 100), offset: evMulti.centerOffset, size: CombinedPinLayout.evPinSize)))

        // Non-overlapping pins stay at standard presentation.
        XCTAssertEqual(layout.carparkPresentation(id: "cp-far"), .standard)
        XCTAssertEqual(layout.evPresentation(id: 105), .standard)
    }

    func testCombinedPinLayoutMultiOverlapVerticalSplitGuaranteesMinGap() {
        let carparkPoint = CGPoint(x: 300, y: 100)
        let evAbovePoint = CGPoint(x: 300, y: 78)
        let evBelowPoint = CGPoint(x: 300, y: 122)

        let layout = CombinedPinLayout.compute(
            carparkPoints: [(id: "cp-multi-y", point: carparkPoint)],
            evPoints: [
                (id: 201, point: evAbovePoint),
                (id: 202, point: evBelowPoint),
            ])

        func frame(at p: CGPoint, offset: CGPoint, size: CGSize) -> CGRect {
            CGRect(
                x: p.x + offset.x - size.width / 2,
                y: p.y + offset.y - size.height / 2,
                width: size.width,
                height: size.height)
        }

        let cp = layout.carparkPresentation(id: "cp-multi-y")
        let evAbove = layout.evPresentation(id: 201)
        let evBelow = layout.evPresentation(id: 202)
        XCTAssertEqual(cp.displayPriority, .required)
        XCTAssertEqual(evAbove.displayPriority, .required)
        XCTAssertEqual(evBelow.displayPriority, .required)

        let cpRect = frame(at: carparkPoint, offset: cp.centerOffset, size: CombinedPinLayout.carparkPinSize)
        let evAboveRect = frame(at: evAbovePoint, offset: evAbove.centerOffset, size: CombinedPinLayout.evPinSize)
        let evBelowRect = frame(at: evBelowPoint, offset: evBelow.centerOffset, size: CombinedPinLayout.evPinSize)

        XCTAssertFalse(cpRect.intersects(evAboveRect))
        XCTAssertFalse(cpRect.intersects(evBelowRect))
        XCTAssertGreaterThanOrEqual(evAboveRect.minY - cpRect.maxY, CombinedPinLayout.minGapPt)
        XCTAssertGreaterThanOrEqual(evBelowRect.minY - cpRect.maxY, CombinedPinLayout.minGapPt)
    }

    @MainActor
    func testPinViewsResetCombinedOffsetAndPriorityOnReuse() {
        let info = CarparkService.Info(
            id: "cp1", name: "海港城", totalSpaces: 100, lat: 22.295, lon: 114.168, hourlyRate: 30)
        let charger = EVChargerService.Charger(
            id: 1, nameTc: "充電站", nameEn: "EV", addressTc: "廣東道",
            lat: 22.295, lng: 114.168, total: 4, available: 2,
            openingHoursCh: "24小時", typesTc: "中速×4")

        let cpView = CarparkPinView(annotation: nil, reuseIdentifier: CarparkPinView.reuseID)
        cpView.apply(
            CarparkAnnotation(info: info),
            presentation: .init(centerOffset: CGPoint(x: -16, y: 0), displayPriority: .required))
        XCTAssertEqual(cpView.centerOffset, CGPoint(x: -16, y: 0))
        XCTAssertEqual(cpView.displayPriority, .required)
        cpView.prepareForReuse()
        XCTAssertEqual(cpView.centerOffset, .zero)
        XCTAssertEqual(cpView.displayPriority, .defaultHigh)

        let evView = EVPinView(annotation: nil, reuseIdentifier: EVPinView.reuseID)
        evView.apply(
            EVAnnotation(charger: charger),
            presentation: .init(centerOffset: CGPoint(x: 18, y: 0), displayPriority: .required))
        XCTAssertEqual(evView.centerOffset, CGPoint(x: 18, y: 0))
        XCTAssertEqual(evView.displayPriority, .required)
        evView.prepareForReuse()
        XCTAssertEqual(evView.centerOffset, .zero)
        XCTAssertEqual(evView.displayPriority, .defaultHigh)
    }
}
