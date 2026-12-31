// Protocol v3 byte-layout locks. The hex vectors here are duplicated verbatim
// in firmware/test/test_protocol/test_main.cpp — change together.
import XCTest
@testable import HKCarDash

final class ProtocolV3Tests: XCTestCase {

    // Mirrors firmware test_screencfg_decode_valid / kScreenCfgVec.
    func testScreenConfigLayout() {
        let payload = DashProtocol.encodeScreenConfig([
            .init(large: false, types: [0x01, 0x01, 0x01], insts: [0, 1, 2]),
            .init(large: true, types: [0x03, 0x00, 0x00], insts: [0, 0, 0]),
        ])
        XCTAssertEqual([UInt8](payload), [
            0x03, 0x02,
            0x00, 0x01, 0x00, 0x01, 0x01, 0x01, 0x02,
            0x01, 0x03, 0x00, 0x00, 0x00, 0x00, 0x00,
        ])
    }

    func testScreenConfigRoundtrip() {
        let pages: [DashProtocol.ScreenPagePayload] = [
            .init(large: false, types: [0x01, 0x02, 0x19], insts: [2, 7, 0]),
            .init(large: true, types: [0x04, 0x00, 0x00], insts: [0, 0, 0]),
        ]
        let decoded = DashProtocol.decodeScreenConfig(DashProtocol.encodeScreenConfig(pages))
        XCTAssertEqual(decoded, pages)
    }

    func testScreenConfigDecodeRejects() {
        XCTAssertNil(DashProtocol.decodeScreenConfig(Data([0x02, 0x01])))  // legacy ver
        XCTAssertNil(DashProtocol.decodeScreenConfig(Data([0x03, 0x00])))  // zero pages
        // truncated: says 1 page, carries none
        XCTAssertNil(DashProtocol.decodeScreenConfig(Data([0x03, 0x01, 0x00])))
    }

    // Mirrors firmware test_widgetbatch_decode / kBatchVec: holiday(元旦) + AQHI.
    func testWidgetBatchLayout() {
        let writes = DashProtocol.encodeWidgetBatch([
            .init(type: 0x19, inst: 0,
                  payload: DashProtocol.holidayPayload(daysUntil: 3, month: 1, day: 1,
                                                       name: "元旦")),
            .init(type: 0x11, inst: 0,
                  payload: DashProtocol.aqhiPayload(generalBand: 5, roadsideBand: 6, risk: 3)),
        ])
        XCTAssertEqual(writes.count, 1)
        XCTAssertEqual([UInt8](writes[0]), [
            0x03, 0x02,
            0x19, 0x00, 0x0A, 0x03, 0x01, 0x01, 0x06, 0xE5, 0x85, 0x83, 0xE6, 0x97, 0xA6,
            0x11, 0x00, 0x04, 0x05, 0x06, 0x03, 0x00,
        ])
    }

    func testWidgetBatchSplitsAt180() {
        // 18 max-size records (3+20B each) can't fit one 180B write → 2 writes,
        // every write self-contained (ver + count prefix).
        let records = (0..<18).map { i in
            DashProtocol.WidgetRecord(type: 0x14, inst: UInt8(i),
                                      payload: Data(repeating: 0xAB, count: 20))
        }
        let writes = DashProtocol.encodeWidgetBatch(records)
        XCTAssertGreaterThan(writes.count, 1)
        var total = 0
        for w in writes {
            XCTAssertLessThanOrEqual(w.count, 180)
            XCTAssertEqual(w[0], 0x03)
            total += Int(w[1])
        }
        XCTAssertEqual(total, 18)
    }

    // Mirrors firmware test_cardlabels_decode / kLabelsVec.
    func testCardLabelsLayout() {
        let writes = DashProtocol.encodeCardLabels([(type: 0x02, inst: 7, label: "獅隧")])
        XCTAssertEqual(writes.count, 1)
        XCTAssertEqual([UInt8](writes[0]),
                       [0x03, 0x01, 0x02, 0x07, 0x06, 0xE7, 0x8D, 0x85, 0xE9, 0x9A, 0xA7])
    }

    func testCardLabelsChunking() {
        // 19 8-char CJK labels (27B/entry) overflow one write → chunked, all
        // ≤180B, counts consistent.
        let labels = (0..<19).map { i in
            (type: UInt8(0x14), inst: UInt8(i), label: "香港仔隧道測試一")
        }
        let writes = DashProtocol.encodeCardLabels(labels)
        XCTAssertGreaterThan(writes.count, 1)
        var total = 0
        for w in writes {
            XCTAssertLessThanOrEqual(w.count, 180)
            XCTAssertEqual(w[0], 0x03)
            total += Int(w[1])
        }
        XCTAssertEqual(total, 19)
    }

    func testHolidayPayloadTruncatesLongNames() {
        // >5-char names must be cut at a character boundary (≤15 bytes + hdr).
        let p = DashProtocol.holidayPayload(daysUntil: 1, month: 4, day: 18,
                                            name: "耶穌受難節翌日")
        XCTAssertEqual(p[3], 15)          // 5 chars × 3 bytes
        XCTAssertEqual(p.count, 4 + 15)
        XCTAssertLessThanOrEqual(p.count, DashProtocol.widgetPayloadMaxBytes)
    }

    func testTypedPayloadSizes() {
        XCTAssertEqual(DashProtocol.weatherPayload(tempC: 31, rhPct: 78, icon: 63,
                                                   warnMask: 0x0021, uvX10: 55,
                                                   tmax: 33, tmin: 27).count, 8)
        XCTAssertEqual(DashProtocol.aqhiPayload(generalBand: 4, roadsideBand: 7,
                                                risk: 2).count, 4)
        XCTAssertEqual(DashProtocol.tidePayload([(0, 432, 21), (1, 812, 8)]).count, 8)
        XCTAssertEqual(DashProtocol.hospitalPayload(waitBand: 3).count, 2)
        XCTAssertEqual(DashProtocol.transitPayload(eta1: 3, eta2: 11, eta3: 23,
                                                   flags: 0).count, 4)
        XCTAssertEqual(DashProtocol.carparkPayload(vacant: 42, total: 300,
                                                   flags: 0).count, 5)
        XCTAssertEqual(DashProtocol.beachPayload(grade: 2).count, 2)
        XCTAssertEqual(DashProtocol.hsiPayload(levelX100: 2_450_000, changeBp: -123,
                                               flags: 1).count, 7)
        XCTAssertEqual(DashProtocol.fxPayload([(1, 78500), (2, 10900)]).count, 11)
        // Every payload fits the TLV cap.
        XCTAssertLessThanOrEqual(DashProtocol.fxPayload([(1, 1), (2, 2), (3, 3)]).count,
                                 DashProtocol.widgetPayloadMaxBytes)
    }

    func testScreenLayoutWirePayload() {
        // Default layout must byte-match the firmware's baked default config.
        let payload = ScreenLayout.defaultLayout().screenConfigPayload()
        XCTAssertEqual([UInt8](payload), [
            0x03, 0x04,
            0x00, 0x01, 0x00, 0x01, 0x01, 0x01, 0x02,  // tunnels 0/1/2
            0x00, 0x02, 0x07, 0x02, 0x08, 0x02, 0x09,  // routes 7/8/9
            0x01, 0x03, 0x00, 0x00, 0x00, 0x00, 0x00,  // meters large
            0x01, 0x04, 0x00, 0x00, 0x00, 0x00, 0x00,  // fuel large
        ])
    }

    func testWifiConfigLayout() {
        let d = DashProtocol.encodeWifiConfig(action: .storeJoinNtp, ssid: "MyAP",
                                              pass: "secret12")
        XCTAssertEqual([UInt8](d.prefix(4)), [0x03, 0x01, 0x04, 0x08])
        XCTAssertEqual(d.count, 4 + 4 + 8)
        XCTAssertEqual(String(data: d[4..<8], encoding: .utf8), "MyAP")
        // action-only forms carry zero-length credentials
        let ota = DashProtocol.encodeWifiConfig(action: .ota)
        XCTAssertEqual([UInt8](ota), [0x03, 0x02, 0x00, 0x00])
    }

    func testWifiStatusDecode() {
        let payload = Data([0x03, 7, UInt8(bitPattern: -55), 0,
                            192, 168, 1, 20, 100, 0, 3, 0x03])
        let s = DashProtocol.decodeWifiStatus(payload)
        XCTAssertEqual(s?.state, 7)
        XCTAssertEqual(s?.rssi, -55)
        XCTAssertEqual(s?.otaProgress, 100)
        XCTAssertEqual(s?.availMajor, 0)
        XCTAssertEqual(s?.availMinor, 3)
        XCTAssertEqual(s?.hasCredentials, true)
        XCTAssertEqual(s?.ntpThisBoot, true)
        XCTAssertNil(DashProtocol.decodeWifiStatus(Data([0x02, 0, 0])))  // short/legacy
    }

    func testHolidayShortNames() {
        XCTAssertEqual(HolidayService.shortName("耶穌受難節翌日"), "受難節翌日")
        XCTAssertEqual(HolidayService.shortName("香港特別行政區成立紀念日"), "回歸日")
        XCTAssertEqual(HolidayService.shortName("聖誕節後第一個周日"), "拆禮物日")
        XCTAssertEqual(HolidayService.shortName("農曆年初一"), "農曆年初一")
        XCTAssertEqual(HolidayService.shortName("元旦"), "元旦")
        // Unknown long names fall back to a 5-char prefix.
        XCTAssertEqual(HolidayService.shortName("某個未知嘅超長假期名"), "某個未知嘅")
    }
}
