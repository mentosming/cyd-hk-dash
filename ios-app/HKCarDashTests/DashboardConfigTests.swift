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
}
