import XCTest
@testable import HKCarDash

final class OperatorBusDirectoryTests: XCTestCase {
    private let directory = OperatorBusDirectory()

    func testLongWinDuplicateCatalogueAliasesShowOneCardPerVisit() async throws {
        let visits = ["alias-a", "alias-b"].map { id in
            OperatorBusVisit(id: id, route: "A41", direction: "O", serviceType: "1", sequence: 4,
                             destination: "機場", routeID: nil)
        } + ["3", "4"].map { service in
            OperatorBusVisit(id: "variant-\(service)", route: "A41", direction: "O", serviceType: service, sequence: 4,
                             destination: "機場", routeID: nil)
        } + [OperatorBusVisit(id: "return", route: "A41", direction: "I", serviceType: "1", sequence: 4,
                              destination: "石門", routeID: nil)]
        let stop = OperatorBusStop(providerID: "pole", nameZh: "青沙公路轉車站", nameEn: "",
                                   latitude: 22.3, longitude: 114.1, op: .lwb, visits: visits)
        let event = """
        {"co":"KMB","route":"A41","dir":"O","service_type":1,"seq":4,
         "eta":"2026-12-09T17:30:00+08:00","rmk_tc":"原定班次"}
        """
        let sameSchedule = event.replacingOccurrences(of: "\"service_type\":1", with: "\"service_type\":3")
        let laterSchedule = event.replacingOccurrences(of: "\"service_type\":1", with: "\"service_type\":4")
            .replacingOccurrences(of: "17:30:00", with: "17:40:00")
        let data = Data("{\"data\":[\(event),\(event),\(sameSchedule),\(laterSchedule)]}".utf8)
        let now = ISO8601DateFormatter().date(from: "2026-12-09T17:00:00+08:00")!
        let cards = try await directory.arrivals(fromKMB: data, stop: stop, now: now)
        XCTAssertEqual(cards.map(\.destination), ["機場", "機場", "石門"])
        XCTAssertEqual(cards.map { $0.eta.count }, [1, 1, 0])
        XCTAssertNotEqual(cards[0].eta, cards[1].eta)
    }

    func testVisitIDsUseCatalogueKey() async throws {
        let data = """
        {"routeList":{
          "a":{"bound":{"nlb":"O"},"co":["nlb"],"dest":{"en":"","zh":"大澳"},"route":"1","serviceType":"1","stops":{"nlb":["1"]}},
          "b":{"bound":{"nlb":"O"},"co":["nlb"],"dest":{"en":"","zh":"大澳"},"route":"1","serviceType":"1","stops":{"nlb":["1"]}}
        },"stopList":{"1":{"location":{"lat":22.2,"lng":113.9},"name":{"en":"Mui Wo","zh":"梅窩"}}}}
        """.data(using: .utf8)!
        let stops = try await directory.stops(fromCatalog: data)
        let ids = stops.first?.visits.map(\.id) ?? []
        XCTAssertEqual(Set(ids).count, 2)
    }

    func testNLBOneRowForDuplicateCatalogueVisits() async throws {
        let stop = OperatorBusStop(
            providerID: "1", nameZh: "梅窩", nameEn: "Mui Wo",
            latitude: 22.2, longitude: 113.9, op: .nlb,
            visits: (1...6).map {
                OperatorBusVisit(id: "v\($0)", route: "1", direction: "O", serviceType: "\($0)", sequence: $0, destination: "大澳", routeID: nil)
            } + [
                OperatorBusVisit(id: "other", route: "9", direction: "O", serviceType: "1", sequence: 1, destination: "梅窩碼頭", routeID: nil)
            ]
        )
        let data = """
        {"data":[
          {"co":"NLB","route":"1","dir":null,"seq":null,"stop":"1","dest":"大澳","eta":"2026-12-09T17:30:00+08:00","rmk":"","departed":0,"noGPS":1},
          {"co":"NLB","route":"1","dir":null,"seq":null,"stop":"1","dest":"大澳","eta":"2026-12-09T18:00:00+08:00","rmk":"","departed":0,"noGPS":1,"routeVariantName":"經: 梅窩舊墟"},
          {"co":"NLB","route":"1","dir":null,"seq":null,"stop":"1","dest":"大澳","eta":"2026-12-09T16:00:00+08:00","rmk":"","departed":1,"noGPS":0},
          {"co":"CTA","route":"1","dir":null,"seq":null,"stop":"1","dest":"大澳","eta":"2026-12-09T17:40:00+08:00","rmk":""},
          {"co":"NLB","route":"4","stop":"1","dest":"塘福","eta":"","rmk":""},
          {"co":"NLB","route":"4","stop":"1","dest":"塘福 (至水口)","eta":"","rmk":""},
          {"co":"NLB","route":"1","stop":"9","dest":"大澳","eta":"2026-12-09T17:10:00+08:00","rmk":""}
        ]}
        """.data(using: .utf8)!
        let now = ISO8601DateFormatter().date(from: "2026-12-09T17:00:00+08:00")!
        let rows = try await directory.arrivals(fromBatch: data, stop: stop, company: "NLB", now: now)
        let taiO = rows.filter { $0.route == "1" && $0.destination == "大澳" }
        XCTAssertEqual(taiO.count, 1)
        XCTAssertEqual(taiO.first?.eta.count, 2)
        XCTAssertTrue(taiO.first?.remark?.contains("預定") == true)
        XCTAssertFalse(taiO.first?.id.hasPrefix("v") == true)
        XCTAssertEqual(rows.filter { $0.route == "4" }.map(\.destination).sorted(), ["塘福", "塘福 (至水口)"])
        XCTAssertEqual(rows.filter { $0.route == "9" }.count, 1)
        XCTAssertEqual(rows.filter { $0.route == "9" }.first?.eta.count, 0)
    }

    func testCTBGroupsByRouteDirectionSequence() async throws {
        let stop = OperatorBusStop(
            providerID: "001027", nameZh: "港澳碼頭", nameEn: "Macau Ferry",
            latitude: 22.2, longitude: 114.1, op: .ctb,
            visits: [
                OperatorBusVisit(id: "a", route: "1", direction: "O", serviceType: "1", sequence: 1, destination: "跑馬地", routeID: nil),
                OperatorBusVisit(id: "b", route: "1", direction: "O", serviceType: "2", sequence: 1, destination: "跑馬地", routeID: nil),
                OperatorBusVisit(id: "circular", route: "720", direction: "OI", serviceType: "1", sequence: 1, destination: "循環", routeID: nil),
                OperatorBusVisit(id: "inbound", route: "1", direction: "I", serviceType: "1", sequence: 18, destination: "中環", routeID: nil)
            ]
        )
        let data = """
        {"data":[
          {"co":"CTB","route":"1","dir":"O","seq":1,"stop":"001027","dest":"跑馬地(上)","eta":"2026-12-09T17:15:00+08:00","rmk":""},
          {"co":"CTB","route":"1","dir":"I","seq":18,"stop":"001027","dest":"中環(港澳碼頭)","eta":"2026-12-09T17:20:00+08:00","rmk":""},
          {"co":"CTB","route":"720","dir":"O","seq":1,"stop":"001027","dest":"筲箕灣","eta":"2026-12-09T17:23:00+08:00","rmk":""},
          {"co":"CTB","route":"720","dir":"I","seq":1,"stop":"001027","dest":"中環","eta":"2026-12-09T17:24:00+08:00","rmk":""},
          {"co":"CTA","route":"1","dir":"O","seq":1,"stop":"001027","dest":"跑馬地(上)","eta":"2026-12-09T17:05:00+08:00","rmk":""},
          {"co":"CTB","route":"9","dir":"O","seq":1,"stop":"999","dest":"其他","eta":"2026-12-09T17:05:00+08:00","rmk":""}
        ]}
        """.data(using: .utf8)!
        let now = ISO8601DateFormatter().date(from: "2026-12-09T17:00:00+08:00")!
        let rows = try await directory.arrivals(fromBatch: data, stop: stop, company: "CTB", now: now)
        let outbound = rows.filter { $0.route == "1" && $0.destination == "跑馬地(上)" }
        XCTAssertEqual(outbound.count, 1)
        XCTAssertEqual(outbound.first?.eta.count, 1)
        XCTAssertTrue(outbound.first?.id.hasPrefix("live:") == true)
        let inbound = rows.first { $0.destination == "中環(港澳碼頭)" }
        XCTAssertEqual(inbound?.eta.count, 1)
        XCTAssertNotEqual(inbound?.eta, outbound.first?.eta)
        XCTAssertEqual(rows.count, 4)
        XCTAssertEqual(Set(rows.map(\.id)).count, rows.count)
        XCTAssertEqual(rows.filter { $0.route == "720" }.map(\.eta.count), [1, 1])
        XCTAssertFalse(rows.contains { $0.destination == "其他" })
    }

    func testMTRTerminalScheduledDepartureIsOneCard() async {
        let stop = OperatorBusStop(
            providerID: "K51-U010", nameZh: "富泰", nameEn: "Fu Tai",
            latitude: 22.4, longitude: 113.9, op: .mtrBus,
            visits: [
                OperatorBusVisit(id: "t1", route: "K51", direction: "O", serviceType: "1", sequence: 1, destination: "屯門站", routeID: nil),
                OperatorBusVisit(id: "t2", route: "K51", direction: "O", serviceType: "2", sequence: 1, destination: "屯門站", routeID: nil)
            ]
        )
        let fetched = Date(timeIntervalSince1970: 1_700_000_000)
        let data = """
        {"status":"0","routeName":"K51","busStop":[
          {"busStopId":"K51-U010","isSuspended":"0","bus":[
            {"arrivalTimeInSecond":"108000","departureTimeInSecond":"500","isScheduled":"1","busRemark":null}
          ]},
          {"busStopId":"K51-D010","isSuspended":"0","bus":[
            {"arrivalTimeInSecond":"108000","departureTimeInSecond":"9000","isScheduled":"1","busRemark":null}
          ]}
        ]}
        """.data(using: .utf8)!
        let card = await directory.arrival(fromMTR: data, route: "K51", stop: stop, now: fetched, fetchedAt: fetched)
        XCTAssertEqual(card.route, "K51")
        XCTAssertEqual(card.eta, [fetched.addingTimeInterval(500)])
        XCTAssertEqual(card.remark, "預定開出")
        XCTAssertTrue(card.id.hasPrefix("live:"))
    }

    func testMTRSuppressesFailedOrSuspendedEstimates() async {
        let stop = OperatorBusStop(
            providerID: "K51-U020", nameZh: "站", nameEn: "Stop",
            latitude: 22.4, longitude: 113.9, op: .mtrBus,
            visits: [OperatorBusVisit(id: "only", route: "K51", direction: "I", serviceType: "1", sequence: 2, destination: "屯門站", routeID: nil)]
        )
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let suspended = """
        {"status":"0","routeName":"K51","busStop":[{"busStopId":"K51-U020","isSuspended":"1","bus":[
          {"arrivalTimeInSecond":"120","departureTimeInSecond":"140","isScheduled":"0"}
        ]}]}
        """.data(using: .utf8)!
        let failed = """
        {"status":"1","routeName":"K51","busStop":[{"busStopId":"K51-U020","isSuspended":"0","bus":[
          {"arrivalTimeInSecond":"120","departureTimeInSecond":"140","isScheduled":"0"}
        ]}]}
        """.data(using: .utf8)!
        let hidden = await directory.arrival(fromMTR: suspended, route: "K51", stop: stop, now: now, fetchedAt: now)
        let stale = await directory.arrival(fromMTR: failed, route: "K51", stop: stop, now: now, fetchedAt: now)
        XCTAssertTrue(hidden.eta.isEmpty)
        XCTAssertTrue(stale.eta.isEmpty)
        XCTAssertEqual(hidden.id, "only")
    }

    func testCacheTTLSkipsFutureStamp() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertFalse(OperatorBusDirectory.cacheIsFresh(now.addingTimeInterval(60), now: now))
        XCTAssertTrue(OperatorBusDirectory.cacheIsFresh(now.addingTimeInterval(-60), now: now))
        XCTAssertFalse(OperatorBusDirectory.cacheIsFresh(now.addingTimeInterval(-(24 * 60 * 60 + 1)), now: now))
    }
}
