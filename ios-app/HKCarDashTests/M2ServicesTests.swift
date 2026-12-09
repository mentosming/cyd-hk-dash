// M2 data services — parse() fixture locks. Fixtures mirror the live feed
// shapes verified against the real endpoints on 2026-07-17.
import XCTest
@testable import HKCarDash

final class M2ServicesTests: XCTestCase {

    // MARK: Hospital (aedwtdata2)

    func testHospitalBandMapping() {
        XCTAssertEqual(HospitalService.bandFor("35 分鐘"), 1)
        XCTAssertEqual(HospitalService.bandFor("1 小時"), 1)
        XCTAssertEqual(HospitalService.bandFor("2 小時"), 2)
        XCTAssertEqual(HospitalService.bandFor("2.5 小時"), 3)
        XCTAssertEqual(HospitalService.bandFor("3.5 小時"), 4)
        XCTAssertEqual(HospitalService.bandFor("5 小時"), 5)
        XCTAssertEqual(HospitalService.bandFor("7 小時"), 6)
        XCTAssertEqual(HospitalService.bandFor("9 小時"), 7)
        XCTAssertEqual(HospitalService.bandFor("不適用"), 0)
    }

    func testHospitalParse() {
        let json = """
        {"waitTime":[
          {"hospName":"明愛醫院","t1wt":"0 分鐘","t45p50":"2 小時","t45p95":"4 小時"},
          {"hospName":"廣華醫院","t45p50":"35 分鐘"},
          {"hospName":"屯門醫院","t45p50":"多名病人正在搶救中"}
        ],"updateTime":"..."}
        """.data(using: .utf8)!
        let bands = HospitalService.parse(json)
        XCTAssertEqual(bands?["明愛醫院"], 2)
        XCTAssertEqual(bands?["廣華醫院"], 1)
        XCTAssertNil(bands?["屯門醫院"])  // unparseable → omitted, card shows --
    }

    // MARK: AQHI (dashboard API; aqhi arrives as Int, "10+" as String)

    func testAQHIParse() {
        let json = """
        [{"station":"Central/Western","aqhi":2,"health_risk":"Low"},
         {"station":"Causeway Bay","aqhi":7,"health_risk":"High"},
         {"station":"Tap Mun","aqhi":"10+","health_risk":"Serious"}]
        """.data(using: .utf8)!
        let s = AQHIService.parse(json)
        XCTAssertEqual(s?.generalBand, 11)   // 10+ at a general station
        XCTAssertEqual(s?.roadsideBand, 7)   // Causeway Bay is roadside
        XCTAssertEqual(s?.risk, 5)           // Serious
    }

    // MARK: Weather (rhrread / warnsum / fnd)

    func testWeatherParseCurrent() {
        let json = """
        {"temperature":{"data":[{"place":"京士柏","value":30,"unit":"C"},
                                {"place":"香港天文台","value":31,"unit":"C"}]},
         "humidity":{"data":[{"place":"香港天文台","value":78}]},
         "icon":[63],
         "uvindex":{"data":[{"place":"京士柏","value":5.5}]}}
        """.data(using: .utf8)!
        let s = WeatherService.parseCurrent(json)
        XCTAssertEqual(s?.tempC, 31)      // prefers 香港天文台
        XCTAssertEqual(s?.rhPct, 78)
        XCTAssertEqual(s?.icon, 63)
        XCTAssertEqual(s?.uvX10, 55)
    }

    func testWeatherParseWarnings() {
        let json = """
        {"WTCSGNL":{"code":"TC8NE","actionCode":"ISSUE"},
         "WRAIN":{"code":"WRAINA","actionCode":"ISSUE"},
         "WHOT":{"code":"WHOT","actionCode":"CANCEL"}}
        """.data(using: .utf8)!
        let mask = WeatherService.parseWarnings(json)
        XCTAssertNotEqual(mask & (1 << 2), 0)  // T8
        XCTAssertNotEqual(mask & (1 << 5), 0)  // amber rain
        XCTAssertEqual(mask & (1 << 11), 0)    // cancelled WHOT excluded
    }

    func testWeatherParseForecast() {
        let json = """
        {"weatherForecast":[{"forecastMaxtemp":{"value":33,"unit":"C"},
                             "forecastMintemp":{"value":27,"unit":"C"}}]}
        """.data(using: .utf8)!
        let r = WeatherService.parseForecast(json)
        XCTAssertEqual(r?.tmax, 33)
        XCTAssertEqual(r?.tmin, 27)
    }

    // MARK: Finance (Yahoo HSI / frankfurter FX)

    func testHSIParse() {
        let json = """
        {"chart":{"result":[{"meta":{"regularMarketPrice":24500.5,
                                     "chartPreviousClose":24000.0}}]}}
        """.data(using: .utf8)!
        let s = FinanceService.parseHSI(json)
        XCTAssertEqual(s?.levelX100, 2_450_050)
        XCTAssertEqual(s?.changeBp, 209)  // +2.085% → 209 bp (rounded)
    }

    func testFXParse() {
        // Live shape verified 2026-07-17: base=HKD, rates are per-HKD
        let json = """
        {"amount":1.0,"base":"HKD","date":"2026-07-16",
         "rates":{"CNY":0.86316,"EUR":0.11124,"GBP":0.09441,"JPY":20.689,"USD":0.12756}}
        """.data(using: .utf8)!
        let rates = FinanceService.parseFX(json)
        XCTAssertEqual(rates?[1], 78394)   // USD: 1/0.12756 ≈ 7.8394 HKD
        XCTAssertEqual(rates?[5], 48335)   // JPY per 100: 100/20.689 ≈ 4.8335
    }

    // MARK: Tide (HHOT hourly → extrema)

    func testTideHourlyParse() {
        let json = """
        {"fields":["MM","DD","01","02","03","04","05","06","07","08","09","10","11","12",
                   "13","14","15","16","17","18","19","20","21","22","23","24"],
         "data":[["07","17","1.0","1.2","1.5","1.8","2.0","1.9","1.6","1.2","0.9","0.7",
                  "0.6","0.7","0.9","1.2","1.5","1.7","1.8","1.7","1.5","1.2","1.0","0.9",
                  "0.9","1.0"]]}
        """.data(using: .utf8)!
        let hours = TideService.hourly(json, day: 17)
        XCTAssertEqual(hours.count, 24)
        XCTAssertEqual(hours[4], 2.0)
        XCTAssertTrue(TideService.hourly(json, day: 18).isEmpty)
    }

    func testTideExtrema() {
        let hours = [1.0, 1.2, 1.5, 1.8, 2.0, 1.9, 1.6, 1.2, 0.9, 0.7,
                     0.6, 0.7, 0.9, 1.2, 1.5, 1.7, 1.8, 1.7, 1.5, 1.2,
                     1.0, 0.9, 0.9, 1.0]
        let events = TideService.extrema(hours)
        // High 05:00 (2.0m), low 11:00 (0.6m), high 17:00 (1.8m), plus the
        // plateau-then-rise low at 23:00 (0.9m)
        XCTAssertEqual(events.count, 4)
        XCTAssertEqual(events[0].kind, 0)
        XCTAssertEqual(events[0].minOfDay, 300)
        XCTAssertEqual(events[0].heightDm, 20)
        XCTAssertEqual(events[1].kind, 1)
        XCTAssertEqual(events[1].minOfDay, 660)
        XCTAssertEqual(events[1].heightDm, 6)
        XCTAssertEqual(events[2].kind, 0)
        XCTAssertEqual(events[2].minOfDay, 1020)
    }

    // MARK: Carpark

    func testCarparkParse() {
        let info = """
        {"results":[{"park_Id":"12","name":"淘大商場","privateCar":{"space":389}}]}
        """.data(using: .utf8)!
        let infos = CarparkService.parseInfo(info)
        XCTAssertEqual(infos?.first?.name, "淘大商場")
        XCTAssertEqual(infos?.first?.totalSpaces, 389)

        let vacancy = """
        {"results":[{"park_Id":"12","privateCar":[{"vacancy_type":"A","vacancy":139}]},
                    {"park_Id":"13","privateCar":[{"vacancy_type":"A","vacancy":-1}]},
                    {"park_Id":"14","privateCar":[{"vacancy_type":"C","vacancy":0}]}]}
        """.data(using: .utf8)!
        let v = CarparkService.parseVacancy(vacancy)
        XCTAssertEqual(v?["12"]?.vacant, 139)
        XCTAssertEqual(v?["13"]?.vacant, 0xFFFF)  // -1 → N/A
        XCTAssertEqual(v?["14"]?.closed, true)
    }

    // MARK: Transit

    func testBusETAParse() {
        let now = ISO8601DateFormatter().date(from: "2026-07-17T13:00:00+08:00")!
        let json = """
        {"data":[
          {"dir":"O","eta":"2026-07-17T13:03:30+08:00"},
          {"dir":"I","eta":"2026-07-17T13:02:00+08:00"},
          {"dir":"O","eta":"2026-07-17T13:12:00+08:00"},
          {"dir":"O","eta":null}]}
        """.data(using: .utf8)!
        let etas = TransitService.parseBusETA(json, dir: "O", now: now)
        XCTAssertEqual(etas?.minutes[0], 4)   // 3.5 min rounds up
        XCTAssertEqual(etas?.minutes[1], 12)
        XCTAssertEqual(etas?.minutes[2], DashProtocol.etaNA)  // null skipped
    }

    func testMTRParse() {
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd HH:mm:ss"
        df.timeZone = TimeZone(identifier: "Asia/Hong_Kong")
        let now = df.date(from: "2026-07-17 13:00:00")!
        let json = """
        {"status":1,"isdelay":"N","data":{"TKL-TKO":{
          "UP":[{"time":"2026-07-17 13:00:30","dest":"POA"},
                {"time":"2026-07-17 13:06:00","dest":"LHP"}],
          "DOWN":[{"time":"2026-07-17 13:02:00","dest":"NOP"}]}}}
        """.data(using: .utf8)!
        let etas = TransitService.parseMTR(json, line: "TKL", sta: "TKO", dir: "UP", now: now)
        XCTAssertEqual(etas?.minutes[0], 1)
        XCTAssertEqual(etas?.minutes[1], 6)
        XCTAssertEqual(etas?.minutes[2], DashProtocol.etaNA)
        XCTAssertEqual(etas?.flags, 0)
    }

    func testCachedETAsRejectsMissingOrInvalidTimestamp() throws {
        let suiteName = "TransitServiceCacheTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let params = ["op": "kmb", "stop": "STOP1", "route": "1A", "dir": "O"]
        let key = "transitEta_\(TransitService.key(for: params))"
        let sample = TransitService.ETAs(minutes: [3, 9, DashProtocol.etaNA], flags: 0)
        let encoded = try JSONEncoder().encode(sample)

        // Missing _at must be treated as a cache miss rather than fabricating Date().
        defaults.set(encoded, forKey: key)
        XCTAssertNil(TransitService.cachedETAs(params: params, defaults: defaults))

        // Zero, negative, non-numeric, and boolean timestamps must also be rejected.
        let invalidValues: [Any] = [0.0, -42.0, "not-a-timestamp", true]
        for invalid in invalidValues {
            defaults.set(invalid, forKey: "\(key)_at")
            XCTAssertNil(TransitService.cachedETAs(params: params, defaults: defaults))
        }

        // Valid persisted timestamp is returned verbatim with existing AppGroup keys.
        let recordedAt = Date(timeIntervalSince1970: 1_784_264_400)
        defaults.set(recordedAt.timeIntervalSince1970, forKey: "\(key)_at")
        let cached = try XCTUnwrap(TransitService.cachedETAs(params: params, defaults: defaults))
        XCTAssertEqual(cached.etas, sample)
        XCTAssertEqual(cached.at.timeIntervalSince1970, recordedAt.timeIntervalSince1970, accuracy: 0.001)

        // writeCache populates both keys and round-trips cleanly.
        let roundTripParams = ["op": "mtr", "line": "TKL", "sta": "TKO", "dir": "UP"]
        let roundTripAt = Date(timeIntervalSince1970: 1_784_265_000)
        TransitService.writeCache(sample, params: roundTripParams, at: roundTripAt, defaults: defaults)
        let roundTrip = try XCTUnwrap(TransitService.cachedETAs(params: roundTripParams, defaults: defaults))
        XCTAssertEqual(roundTrip.etas, sample)
        XCTAssertEqual(roundTrip.at.timeIntervalSince1970, roundTripAt.timeIntervalSince1970, accuracy: 0.001)
    }

    @MainActor
    func testKMBStopParsePreservesSameNamePairsAndStringCoords() throws {
        let json = """
        {"type":"StopList","version":"1.0","data":[
          {"stop":"STOP000000000001","name_tc":"旺角奶路臣街","name_en":"NELSON STREET MONG KOK","name_sc":"旺角奶路臣街","lat":"22.318611","long":"114.169444"},
          {"stop":"STOP000000000002","name_tc":"旺角奶路臣街","name_en":"NELSON STREET MONG KOK","name_sc":"旺角奶路臣街","lat":"22.318950","long":"114.169120"},
          {"stop":"BAD_COORD_STOP","name_tc":"無效座標站","name_en":"BAD","name_sc":"无效","lat":"not-a-num","long":"114.17"}
        ]}
        """.data(using: .utf8)!

        let parsed = TransitCatalog.parseKMBStops(json)
        XCTAssertEqual(parsed.count, 2)
        XCTAssertEqual(Set(parsed.map(\.id)), ["STOP000000000001", "STOP000000000002"])
        XCTAssertEqual(parsed[0].lat, 22.318611, accuracy: 0.000001)
        XCTAssertEqual(parsed[0].long, 114.169444, accuracy: 0.000001)

        let store = KMBStopStore()
        store.apply(parsed)
        XCTAssertEqual(store.sameNameCount(for: "旺角奶路臣街"), 2)
        let hits = store.searchStops(query: "奶路臣街")
        XCTAssertEqual(hits.count, 2)
        XCTAssertNotEqual(hits[0].id, hits[1].id)
    }

    func testKMBStopBoardGroupsByBranchKeyWithoutInferringDirectionFromName() throws {
        let now = ISO8601DateFormatter().date(from: "2026-07-17T13:00:00+08:00")!
        let json = """
        {"type":"StopETA","generated_timestamp":"2026-07-17T13:00:00+08:00","data":[
          {"route":"1A","dir":"O","service_type":1,"seq":12,"dest_tc":"中秀茂坪","eta_seq":1,"eta":"2026-07-17T13:03:00+08:00","rmk_tc":"","data_timestamp":"2026-07-17T12:59:50+08:00"},
          {"route":"1A","dir":"I","service_type":1,"seq":8,"dest_tc":"尖沙咀碼頭","eta_seq":1,"eta":"2026-07-17T13:05:00+08:00","rmk_tc":"","data_timestamp":"2026-07-17T12:59:50+08:00"},
          {"route":"1A","dir":"O","service_type":2,"seq":12,"dest_tc":"秀茂坪(特別班)","eta_seq":1,"eta":"2026-07-17T13:09:00+08:00","rmk_tc":"","data_timestamp":"2026-07-17T12:59:50+08:00"},
          {"route":"2A","dir":"O","service_type":1,"seq":3,"dest_tc":"美孚","eta_seq":1,"eta":"2026-07-17T13:04:00+08:00","rmk_tc":"","data_timestamp":"2026-07-17T12:59:50+08:00"},
          {"route":"2A","dir":"O","service_type":1,"seq":24,"dest_tc":"樂華","eta_seq":1,"eta":"2026-07-17T13:11:00+08:00","rmk_tc":"","data_timestamp":"2026-07-17T12:59:50+08:00"}
        ]}
        """.data(using: .utf8)!

        let board = try XCTUnwrap(TransitService.parseKMBStopBoard(json, stopId: "STOP_BI", now: now))
        XCTAssertEqual(board.routes.count, 5)
        let keys = Set(board.routes.map(\.branch))
        XCTAssertTrue(keys.contains(KMBBranchKey(stopId: "STOP_BI", route: "1A", dir: "O", serviceType: "1", seq: 12)))
        XCTAssertTrue(keys.contains(KMBBranchKey(stopId: "STOP_BI", route: "1A", dir: "I", serviceType: "1", seq: 8)))
        XCTAssertTrue(keys.contains(KMBBranchKey(stopId: "STOP_BI", route: "1A", dir: "O", serviceType: "2", seq: 12)))
        XCTAssertTrue(keys.contains(KMBBranchKey(stopId: "STOP_BI", route: "2A", dir: "O", serviceType: "1", seq: 3)))
        XCTAssertTrue(keys.contains(KMBBranchKey(stopId: "STOP_BI", route: "2A", dir: "O", serviceType: "1", seq: 24)))
    }

    func testKMBStopBoardRejectsExpiredAndDistinguishesScheduledAndStale() throws {
        let now = ISO8601DateFormatter().date(from: "2026-07-17T13:10:00+08:00")!
        let staleSourceTs = "2026-07-17T13:02:00+08:00"  // 8 minutes old -> stale
        let json = """
        {"type":"StopETA","generated_timestamp":"\(staleSourceTs)","data":[
          {"route":"1A","dir":"O","service_type":1,"seq":5,"dest_tc":"中秀茂坪","eta_seq":1,"eta":"2026-07-17T13:07:00+08:00","rmk_tc":"","data_timestamp":"\(staleSourceTs)"},
          {"route":"1A","dir":"O","service_type":1,"seq":5,"dest_tc":"中秀茂坪","eta_seq":2,"eta":"2026-07-17T13:09:40+08:00","rmk_tc":"","data_timestamp":"\(staleSourceTs)"},
          {"route":"1A","dir":"O","service_type":1,"seq":5,"dest_tc":"中秀茂坪","eta_seq":3,"eta":"2026-07-17T13:22:00+08:00","rmk_tc":"原定班次","rmk_en":"Scheduled Bus","data_timestamp":"\(staleSourceTs)"},
          {"route":"6C","dir":"O","service_type":1,"seq":9,"dest_tc":"九龍城","eta_seq":1,"eta":"2026-07-17T13:05:00+08:00","rmk_tc":"","data_timestamp":"\(staleSourceTs)"},
          {"route":"9","dir":"I","service_type":1,"seq":4,"dest_tc":"尖沙咀碼頭","eta_seq":1,"eta":null,"rmk_tc":"尾班車已過","data_timestamp":"\(staleSourceTs)"}
        ]}
        """.data(using: .utf8)!

        let board = try XCTUnwrap(TransitService.parseKMBStopBoard(json, stopId: "STOP_X", now: now))
        let r1A = try XCTUnwrap(board.routes.first { $0.branch.route == "1A" })
        // Expired 13:07 (-180s) must be rejected; -20s is arriving; 13:22 is scheduled.
        XCTAssertEqual(r1A.etas.count, 2)
        XCTAssertEqual(r1A.etas[0].minutes, DashProtocol.etaArriving)
        XCTAssertFalse(r1A.etas[0].isScheduled)
        XCTAssertEqual(r1A.etas[1].minutes, 12)
        XCTAssertTrue(r1A.etas[1].isScheduled)
        XCTAssertNotNil(r1A.etas[1].etaDate)

        // Route 6C had only an expired sample -> empty ETAs + hadExpiredOnly flag.
        let r6C = try XCTUnwrap(board.routes.first { $0.branch.route == "6C" })
        XCTAssertTrue(r6C.etas.isEmpty)
        XCTAssertTrue(r6C.hadExpiredOnly)

        // Route 9 last-bus remark -> etaNoService.
        let r9 = try XCTUnwrap(board.routes.first { $0.branch.route == "9" })
        XCTAssertEqual(r9.etas.first?.minutes, DashProtocol.etaNoService)
        XCTAssertTrue(r9.hasNoServiceOnly)

        // Upstream data_timestamp is retained and flagged stale after 5 minutes.
        let freshness = TransitFreshness(fetchedAt: board.sourceTimestamp, isFallbackCache: false, loadAttempted: true)
        XCTAssertTrue(freshness.isStale(now: now))
        XCTAssertEqual(freshness.appStatusText(now: now), "舊資料 · 13:02")
    }

    func testParseBusETARecoversUniqueRenumberedSequence() throws {
        let now = ISO8601DateFormatter().date(from: "2026-07-17T13:00:00+08:00")!
        let json = """
        {"generated_timestamp":"2026-07-17T13:00:00+08:00","data":[
          {"dir":"I","service_type":1,"seq":8,"eta":"2026-07-17T13:02:00+08:00","data_timestamp":"2026-07-17T12:59:50+08:00"},
          {"dir":"O","service_type":2,"seq":20,"eta":"2026-07-17T13:04:00+08:00","data_timestamp":"2026-07-17T12:59:50+08:00"},
          {"dir":"O","service_type":1,"seq":13,"eta":"2026-07-17T13:06:00+08:00","data_timestamp":"2026-07-17T12:59:50+08:00"},
          {"dir":"O","service_type":1,"seq":13,"eta":"2026-07-17T13:16:00+08:00","data_timestamp":"2026-07-17T12:59:50+08:00"}
        ]}
        """.data(using: .utf8)!

        // A single ETA seq alone MUST NEVER infer uniqueness when directory membership is unknown.
        XCTAssertNil(
            TransitService.parseBusETAResult(json, dir: "O", serviceType: "1", seq: 12, now: now)
        )

        // Official /route-stop/ proves STOP_UNIQ appears exactly once on 1A/O/1 at seq 13.
        let routeStopJSON = """
        {"data":[
          {"route":"1A","bound":"O","service_type":"1","seq":"12","stop":"STOP_PREV"},
          {"route":"1A","bound":"O","service_type":"1","seq":"13","stop":"STOP_UNIQ"},
          {"route":"1A","bound":"O","service_type":"1","seq":"14","stop":"STOP_NEXT"}
        ]}
        """.data(using: .utf8)!
        let pairs = TransitService.parseKMBRouteStopPairs(routeStopJSON)
        let membership = TransitService.classifyKMBStopMembership(stopId: "STOP_UNIQ", routeStopPairs: pairs)
        XCTAssertEqual(membership, .unique(seq: 13))

        // With authoritative unique membership (12 -> 13), parseBusETAResult recovers seq 13
        // without mixing dir=I or service_type=2, and permits generic alias for legacy callers.
        let result = try XCTUnwrap(
            TransitService.parseBusETAResult(
                json, dir: "O", serviceType: "1", seq: 12, stopMembership: membership, now: now)
        )
        XCTAssertFalse(result.hasRepeatedSeq)
        XCTAssertTrue(result.allowGenericAlias)
        XCTAssertEqual(result.etas.minutes[0], 6)
        XCTAssertEqual(result.etas.minutes[1], 16)
        XCTAssertEqual(result.etas.minutes[2], DashProtocol.etaNA)
    }

    func testParseBusETAMatchesExactCircularVisitsAndRejectsAmbiguousOrEmptyMismatch() throws {
        let now = ISO8601DateFormatter().date(from: "2026-07-17T13:00:00+08:00")!
        let circularJSON = """
        {"generated_timestamp":"2026-07-17T13:00:00+08:00","data":[
          {"dir":"O","service_type":1,"seq":3,"eta":"2026-07-17T13:04:00+08:00","data_timestamp":"2026-07-17T12:59:50+08:00"},
          {"dir":"O","service_type":1,"seq":24,"eta":"2026-07-17T13:11:00+08:00","data_timestamp":"2026-07-17T12:59:50+08:00"}
        ]}
        """.data(using: .utf8)!

        // Exact matching keeps circular visits completely separate and flags hasRepeatedSeq.
        let visit1 = try XCTUnwrap(
            TransitService.parseBusETAResult(circularJSON, dir: "O", serviceType: "1", seq: 3, now: now)
        )
        XCTAssertTrue(visit1.hasRepeatedSeq)
        XCTAssertEqual(visit1.etas.minutes[0], 4)
        XCTAssertEqual(visit1.etas.minutes[1], DashProtocol.etaNA)

        let visit2 = try XCTUnwrap(
            TransitService.parseBusETAResult(circularJSON, dir: "O", serviceType: "1", seq: 24, now: now)
        )
        XCTAssertTrue(visit2.hasRepeatedSeq)
        XCTAssertEqual(visit2.etas.minutes[0], 11)
        XCTAssertEqual(visit2.etas.minutes[1], DashProtocol.etaNA)

        // Ambiguous renumbered circular visits (old seq 12 vs actual {3, 24}) MUST return nil
        // instead of mixing visits or returning a successful-empty ETAs.
        XCTAssertNil(
            TransitService.parseBusETA(circularJSON, dir: "O", serviceType: "1", seq: 12, now: now)
        )

        // No rows for requested direction+service with an explicit seq MUST also return nil
        // so last-good cache is never overwritten with blank ETAs.
        let wrongDirOnly = """
        {"generated_timestamp":"2026-07-17T13:00:00+08:00","data":[
          {"dir":"I","service_type":1,"seq":8,"eta":"2026-07-17T13:05:00+08:00"}
        ]}
        """.data(using: .utf8)!
        XCTAssertNil(
            TransitService.parseBusETA(wrongDirOnly, dir: "O", serviceType: "1", seq: 12, now: now)
        )
    }

    func testCachedETAsIsolatesRepeatedVisitsAndPreservesGenericFallbackForUnique() throws {
        let suiteName = "TransitServiceSeqCacheTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let params = ["op": "kmb", "stop": "STOP_CIRC", "route": "2A", "dir": "O", "serviceType": "1"]
        let t1 = Date(timeIntervalSince1970: 1_784_264_400)
        let t2 = Date(timeIntervalSince1970: 1_784_264_500)
        let legacySample = TransitService.ETAs(minutes: [7, 15, DashProtocol.etaNA], flags: 0)
        let visit3Sample = TransitService.ETAs(minutes: [4, DashProtocol.etaNA, DashProtocol.etaNA], flags: 0)
        let visit24Sample = TransitService.ETAs(minutes: [11, DashProtocol.etaNA, DashProtocol.etaNA], flags: 0)

        // Seq-bearing lookups do NOT fall back to generic cache by default (protects unknown/repeated lines);
        // true sequence-less legacy callers read the generic key directly, and callers with proven
        // unique membership can explicitly opt into allowGenericFallback: true.
        TransitService.writeCache(legacySample, params: params, stopSeq: nil, at: t1, defaults: defaults)
        XCTAssertNil(TransitService.cachedETAs(params: params, stopSeq: 12, defaults: defaults))
        let legacyDirect = try XCTUnwrap(
            TransitService.cachedETAs(params: params, stopSeq: nil, defaults: defaults)
        )
        XCTAssertEqual(legacyDirect.etas, legacySample)
        let explicitFallback = try XCTUnwrap(
            TransitService.cachedETAs(params: params, stopSeq: 12, allowGenericFallback: true, defaults: defaults)
        )
        XCTAssertEqual(explicitFallback.etas, legacySample)

        // Writing a repeated circular visit (writeGenericAlias: false) isolates by stopSeq
        // and clears any stale generic key so visits never cross-contaminate.
        TransitService.writeCache(
            visit3Sample, params: params, stopSeq: 3, writeGenericAlias: false, at: t2, defaults: defaults
        )
        XCTAssertNil(TransitService.cachedETAs(params: params, stopSeq: nil, defaults: defaults))
        XCTAssertNil(TransitService.cachedETAs(params: params, stopSeq: 24, defaults: defaults))
        XCTAssertEqual(
            TransitService.cachedETAs(params: params, stopSeq: 3, defaults: defaults)?.etas,
            visit3Sample
        )

        TransitService.writeCache(
            visit24Sample, params: params, stopSeq: 24, writeGenericAlias: false, at: t2, defaults: defaults
        )
        XCTAssertEqual(
            TransitService.cachedETAs(params: params, stopSeq: 3, defaults: defaults)?.etas,
            visit3Sample
        )
        XCTAssertEqual(
            TransitService.cachedETAs(params: params, stopSeq: 24, defaults: defaults)?.etas,
            visit24Sample
        )

        // Writing a uniquely-proved stop with writeGenericAlias: true keeps both seq-specific
        // and generic keys so true sequence-less legacy callers remain readable while seq-bearing
        // lookups still stay isolated unless allowGenericFallback is explicitly opted in.
        let uniqueParams = ["op": "kmb", "stop": "STOP_UNIQ", "route": "1A", "dir": "O", "serviceType": "1"]
        let uniqueSample = TransitService.ETAs(minutes: [5, 14, DashProtocol.etaNA], flags: 0)
        TransitService.writeCache(
            uniqueSample, params: uniqueParams, stopSeq: 12, writeGenericAlias: true, at: t2, defaults: defaults
        )
        XCTAssertEqual(
            TransitService.cachedETAs(params: uniqueParams, stopSeq: 12, defaults: defaults)?.etas,
            uniqueSample
        )
        XCTAssertEqual(
            TransitService.cachedETAs(params: uniqueParams, stopSeq: nil, defaults: defaults)?.etas,
            uniqueSample
        )
        XCTAssertNil(
            TransitService.cachedETAs(params: uniqueParams, stopSeq: 13, defaults: defaults)
        )
        XCTAssertEqual(
            TransitService.cachedETAs(params: uniqueParams, stopSeq: 13, allowGenericFallback: true, defaults: defaults)?.etas,
            uniqueSample
        )
    }

    func testTwoVisitOfficialRouteReturningOnlyOtherVisitPreservesExactCache() async throws {
        let suiteName = "TransitServiceTwoVisitRegression.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let now = ISO8601DateFormatter().date(from: "2026-07-17T13:00:00+08:00")!
        let params = ["op": "kmb", "stop": "STOP_CIRC", "route": "2A", "dir": "O", "serviceType": "1"]

        // Official /route-stop/ proves STOP_CIRC is visited TWICE on 2A/O/1 (seq 3 and seq 24).
        let officialRouteStopJSON = """
        {"data":[
          {"route":"2A","bound":"O","service_type":"1","seq":"3","stop":"STOP_CIRC"},
          {"route":"2A","bound":"O","service_type":"1","seq":"12","stop":"STOP_MID"},
          {"route":"2A","bound":"O","service_type":"1","seq":"24","stop":"STOP_CIRC"}
        ]}
        """.data(using: .utf8)!
        let officialMembership = TransitService.classifyKMBStopMembership(
            stopId: "STOP_CIRC",
            routeStopPairs: TransitService.parseKMBRouteStopPairs(officialRouteStopJSON))
        XCTAssertEqual(officialMembership, .repeated(seqs: [3, 24]))

        // Tick 1: ETA feed has visit 3 (4 min).
        let visit3OnlyJSON = """
        {"generated_timestamp":"2026-07-17T13:00:00+08:00","data":[
          {"dir":"O","service_type":1,"seq":3,"eta":"2026-07-17T13:04:00+08:00","data_timestamp":"2026-07-17T12:59:50+08:00"}
        ]}
        """.data(using: .utf8)!
        // Tick 2: ETA feed returns ONLY the OTHER visit (seq 24, 11 min); visit 3 is absent.
        let visit24OnlyJSON = """
        {"generated_timestamp":"2026-07-17T13:01:00+08:00","data":[
          {"dir":"O","service_type":1,"seq":24,"eta":"2026-07-17T13:11:00+08:00","data_timestamp":"2026-07-17T13:00:50+08:00"}
        ]}
        """.data(using: .utf8)!

        var payload = visit3OnlyJSON
        let svc = TransitService(
            dataLoader: { _ in payload },
            membershipResolver: { _, _, _, _ in officialMembership },
            cacheDefaults: defaults)

        let firstResult = await svc.fetchAndCache(params: params, stopSeq: 3, now: now)
        let first = try XCTUnwrap(firstResult)
        XCTAssertEqual(first.minutes[0], 4)
        // Must NOT write a generic alias for a repeated stop.
        XCTAssertNil(TransitService.cachedETAs(params: params, stopSeq: nil, defaults: defaults))
        XCTAssertNil(TransitService.cachedETAs(params: params, stopSeq: 24, defaults: defaults))

        // Tick 2 returns only seq 24 -> fetchAndCache for seq 3 MUST return nil and keep seq 3's
        // last-good cache intact without overwriting from visit 24.
        payload = visit24OnlyJSON
        let second = await svc.fetchAndCache(params: params, stopSeq: 3, now: now.addingTimeInterval(60))
        XCTAssertNil(second)
        let preserved = try XCTUnwrap(TransitService.cachedETAs(params: params, stopSeq: 3, defaults: defaults))
        XCTAssertEqual(preserved.etas.minutes[0], 4)
        XCTAssertNil(TransitService.cachedETAs(params: params, stopSeq: 24, defaults: defaults))
    }

    func testUniqueRenumberedRecoveryAfterDirectoryRetryAndSafeEmptyStatus() async throws {
        let suiteName = "TransitServiceRetryTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let now = ISO8601DateFormatter().date(from: "2026-07-17T13:00:00+08:00")!
        let params = ["op": "kmb", "stop": "STOP_UNIQ", "route": "1A", "dir": "O", "serviceType": "1"]

        // Seed last-good cache for old seq 12.
        let oldCache = TransitService.ETAs(minutes: [8, DashProtocol.etaNA, DashProtocol.etaNA], flags: 0)
        TransitService.writeCache(oldCache, params: params, stopSeq: 12, writeGenericAlias: false, at: now.addingTimeInterval(-120), defaults: defaults)

        let renumberedETAJSON = """
        {"generated_timestamp":"2026-07-17T13:00:00+08:00","data":[
          {"dir":"O","service_type":1,"seq":13,"eta":"2026-07-17T13:06:00+08:00","data_timestamp":"2026-07-17T12:59:50+08:00"}
        ]}
        """.data(using: .utf8)!
        let emptyETAJSON = """
        {"generated_timestamp":"2026-07-17T13:05:00+08:00","data":[]}
        """.data(using: .utf8)!

        var currentMembership: KMBStopVisitMembership = .unknown
        var currentPayload = renumberedETAJSON
        var lookupCount = 0
        let svc = TransitService(
            dataLoader: { _ in currentPayload },
            membershipResolver: { _, _, _, _ in
                lookupCount += 1
                return currentMembership
            },
            cacheDefaults: defaults)

        // Attempt 1: directory lookup unavailable (.unknown) -> MUST NOT infer uniqueness from
        // single ETA seq 13; returns nil and keeps last-good seq 12 cache.
        let attempt1 = await svc.fetchAndCache(params: params, stopSeq: 12, now: now)
        XCTAssertNil(attempt1)
        XCTAssertEqual(lookupCount, 1)
        XCTAssertEqual(TransitService.cachedETAs(params: params, stopSeq: 12, defaults: defaults)?.etas.minutes[0], 8)

        // Attempt 2 (retry): directory lookup succeeds and proves .unique(seq: 13) -> recovers
        // renumbered ETA and writes both seq 12 cache and generic alias for legacy callers.
        currentMembership = .unique(seq: 13)
        let attempt2Result = await svc.fetchAndCache(params: params, stopSeq: 12, now: now)
        let attempt2 = try XCTUnwrap(attempt2Result)
        XCTAssertEqual(lookupCount, 2)
        XCTAssertEqual(attempt2.minutes[0], 6)
        XCTAssertEqual(TransitService.cachedETAs(params: params, stopSeq: 12, defaults: defaults)?.etas.minutes[0], 6)
        XCTAssertEqual(TransitService.cachedETAs(params: params, stopSeq: nil, defaults: defaults)?.etas.minutes[0], 6)

        // Genuine empty status: safe when proven .unique, rejected when .unknown or .repeated.
        currentPayload = emptyETAJSON
        let safeEmptyResult = await svc.fetchAndCache(params: params, stopSeq: 12, now: now.addingTimeInterval(300))
        let safeEmpty = try XCTUnwrap(safeEmptyResult)
        XCTAssertEqual(safeEmpty.minutes[0], DashProtocol.etaNA)
        XCTAssertNil(
            TransitService.parseBusETA(emptyETAJSON, dir: "O", serviceType: "1", seq: 12, stopMembership: .unknown, now: now)
        )
        XCTAssertNil(
            TransitService.parseBusETA(emptyETAJSON, dir: "O", serviceType: "1", seq: 3, stopMembership: .repeated(seqs: [3, 24]), now: now)
        )
    }

    // MARK: Sushiro

    func testSushiroParseWaitAndStatusEdgeCases() throws {
        let json = """
        [
          {"id":1,"name":"旺角店","area":"油尖旺","storeStatus":"OPEN","wait":0,"latitude":22.31,"longitude":114.17},
          {"id":2,"name":"佐敦店","area":"油尖旺","storeStatus":" open ","wait":" 25 ","latitude":22.30,"longitude":114.17},
          {"id":3,"name":"缺等候店","area":"南區","storeStatus":"OPEN"},
          {"id":4,"name":"空等候店","area":"南區","storeStatus":"OPEN","wait":null},
          {"id":5,"name":"布林真店","area":"南區","storeStatus":"OPEN","wait":true},
          {"id":6,"name":"布林假店","area":"南區","storeStatus":"OPEN","wait":false},
          {"id":7,"name":"負數店","area":"南區","storeStatus":"OPEN","wait":-5},
          {"id":8,"name":"負字串店","area":"南區","storeStatus":"OPEN","wait":"-10"},
          {"id":9,"name":"壞字串店","area":"南區","storeStatus":"OPEN","wait":"N/A"},
          {"id":10,"name":"小數店","area":"南區","storeStatus":"OPEN","wait":12.5},
          {"id":11,"name":"休息零分店","area":"沙田","storeStatus":"CLOSED","wait":0},
          {"id":12,"name":"空白狀態店","area":"沙田","storeStatus":"","wait":0},
          {"id":13,"name":"陌生狀態店","area":"沙田","storeStatus":"MAINTENANCE","wait":10},
          {"id":14,"name":"缺狀態店","area":"沙田","wait":0},
          {"id":true,"name":"無效ID真","area":"沙田","storeStatus":"OPEN","wait":5},
          {"id":null,"name":"無效ID空","area":"沙田","storeStatus":"OPEN","wait":5}
        ]
        """.data(using: .utf8)!

        let parsed = try XCTUnwrap(SushiroService.parse(json))
        XCTAssertEqual(parsed.count, 14)
        let byID = Dictionary(uniqueKeysWithValues: parsed.map { ($0.id, $0) })

        // OPEN + 0 -> immediate (即座)
        let s1 = try XCTUnwrap(byID[1])
        XCTAssertEqual(s1.operatingStatus, .open)
        XCTAssertTrue(s1.isOpen)
        XCTAssertEqual(s1.waitMinutes, 0)
        XCTAssertEqual(s1.waitDisplay, .immediate)
        XCTAssertEqual(s1.shortWaitText, "即座")

        // Trimmed lowercase OPEN + valid numeric string -> minutes(25)
        let s2 = try XCTUnwrap(byID[2])
        XCTAssertEqual(s2.operatingStatus, .open)
        XCTAssertEqual(s2.waitMinutes, 25)
        XCTAssertEqual(s2.waitDisplay, .minutes(25))
        XCTAssertEqual(s2.shortWaitText, "25分")

        // Missing / null / bool / negative / invalid wait on OPEN -> nil & .unknown (never 即座)
        for id in 3...10 {
            let store = try XCTUnwrap(byID[id])
            XCTAssertEqual(store.operatingStatus, .open, "id \(id)")
            XCTAssertNil(store.waitMinutes, "id \(id) wait should be nil")
            XCTAssertEqual(store.waitDisplay, .unknown, "id \(id) should not display 即座")
            XCTAssertEqual(store.shortWaitText, "未知", "id \(id)")
        }

        // CLOSED + 0 -> .closed (never 即座)
        let s11 = try XCTUnwrap(byID[11])
        XCTAssertEqual(s11.operatingStatus, .closed)
        XCTAssertFalse(s11.isOpen)
        XCTAssertTrue(s11.isClosed)
        XCTAssertNil(s11.openWaitMinutes)
        XCTAssertEqual(s11.waitDisplay, .closed)
        XCTAssertEqual(s11.shortWaitText, "休息")

        // Empty / unfamiliar / missing status -> .unknown (never open or 即座)
        for id in [12, 13, 14] {
            let store = try XCTUnwrap(byID[id])
            XCTAssertEqual(store.operatingStatus, .unknown, "id \(id)")
            XCTAssertFalse(store.isOpen, "id \(id)")
            XCTAssertFalse(store.isClosed, "id \(id)")
            XCTAssertNil(store.openWaitMinutes, "id \(id)")
            XCTAssertEqual(store.waitDisplay, .unknown, "id \(id)")
        }
    }

    func testSushiroSortingAndListSummary() {
        let stores: [SushiroService.Store] = [
            .init(id: 1, name: "甲未知等候", area: "港島", status: "OPEN", waitMinutes: nil, lat: 0, lng: 0),
            .init(id: 2, name: "乙三十分", area: "九龍", status: "OPEN", waitMinutes: 30, lat: 0, lng: 0),
            .init(id: 3, name: "丙即座", area: "新界", status: "OPEN", waitMinutes: 0, lat: 0, lng: 0),
            .init(id: 4, name: "丁十分", area: "九龍", status: "OPEN", waitMinutes: 10, lat: 0, lng: 0),
            .init(id: 5, name: "戊休息", area: "新界", status: "CLOSED", waitMinutes: 0, lat: 0, lng: 0),
            .init(id: 6, name: "己狀態未知", area: "港島", status: "PAUSED", waitMinutes: 5, lat: 0, lng: 0),
        ]

        // Known waits first (0, 10, 30), then OPEN with unknown wait; closed/unknown excluded.
        let openOrdered = SushiroService.openStoresByWait(stores)
        XCTAssertEqual(openOrdered.map(\.id), [3, 4, 2, 1])

        // Picker order: OPEN (known waits -> unknown wait) -> unknown status -> CLOSED.
        let pickerOrdered = SushiroService.pickerSortedStores(stores)
        XCTAssertEqual(pickerOrdered.map(\.id), [3, 4, 2, 1, 6, 5])

        // List summary states
        XCTAssertEqual(SushiroService.listSummary(for: []), .noData)
        XCTAssertEqual(SushiroService.listSummary(for: [stores[4]]), .allClosed)
        XCTAssertEqual(SushiroService.listSummary(for: [stores[4], stores[5]]), .statusUnavailable)
        XCTAssertEqual(SushiroService.listSummary(for: stores), .open(openOrdered))
    }

    func testSushiroLegacyCacheDecodingAndTimestamp() throws {
        let suiteName = "SushiroLegacyCacheTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // Legacy cache shape with non-optional waitMinutes (including historical 0 and negative).
        let legacyJSON = """
        [
          {"id":1,"name":"舊快取即座","area":"九龍","status":"OPEN","waitMinutes":0,"lat":22.3,"lng":114.1},
          {"id":2,"name":"舊快取正常","area":"九龍","status":"OPEN","waitMinutes":15,"lat":22.3,"lng":114.1},
          {"id":3,"name":"舊快取負數","area":"九龍","status":"OPEN","waitMinutes":-3,"lat":22.3,"lng":114.1},
          {"id":4,"name":"舊快取休息","area":"新界","status":"CLOSED","waitMinutes":0,"lat":22.3,"lng":114.1},
          {"id":5,"name":"舊快取空狀態","area":"港島","status":"","waitMinutes":0,"lat":22.3,"lng":114.1}
        ]
        """.data(using: .utf8)!
        let recordedAt = Date(timeIntervalSince1970: 1_784_264_400)
        defaults.set(legacyJSON, forKey: "sushiroStores")
        defaults.set(recordedAt.timeIntervalSince1970, forKey: "sushiroFetchedAt")

        let svc = SushiroService(defaults: defaults)
        XCTAssertEqual(svc.stores.count, 5)
        XCTAssertEqual(try XCTUnwrap(svc.fetchedAt).timeIntervalSince1970,
                       recordedAt.timeIntervalSince1970, accuracy: 0.001)

        // Historical 0 on OPEN remains readable until next successful refresh.
        XCTAssertEqual(svc.store(id: 1)?.waitMinutes, 0)
        XCTAssertEqual(svc.store(id: 1)?.waitDisplay, .immediate)
        XCTAssertEqual(svc.store(id: 2)?.waitMinutes, 15)
        // Legacy negative wait is sanitized to nil.
        XCTAssertNil(svc.store(id: 3)?.waitMinutes)
        XCTAssertEqual(svc.store(id: 3)?.waitDisplay, .unknown)
        // Legacy CLOSED / empty status with wait 0 never show 即座.
        XCTAssertEqual(svc.store(id: 4)?.waitDisplay, .closed)
        XCTAssertEqual(svc.store(id: 5)?.waitDisplay, .unknown)

        // Invalid or missing fetchedAt must stay nil.
        for badTs in [0.0, -10.0, true, "bad"] as [Any] {
            defaults.set(badTs, forKey: "sushiroFetchedAt")
            XCTAssertNil(SushiroService(defaults: defaults).fetchedAt)
        }
        XCTAssertEqual(SushiroService.updatedLabel(fetchedAt: nil), "暫未更新")
    }
}
