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
}
