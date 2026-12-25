// Manual-scan JTI parser fixture lock (replaced NSXMLParser — iOS 27 bridging
// SIGSEGV; see JourneyTimeService.swift header).
import XCTest
@testable import HKCarDash

final class JourneyScanTests: XCTestCase {
    func testScanRecords() {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <jtis_journey_list xmlns="http://data.one.gov.hk/td">
          <jtis_journey_time>
            <LOCATION_ID>H2</LOCATION_ID>
            <DESTINATION_ID>CH</DESTINATION_ID>
            <CAPTURE_DATE>2026-07-18T00:30:00</CAPTURE_DATE>
            <JOURNEY_TYPE>1</JOURNEY_TYPE>
            <JOURNEY_DATA>5</JOURNEY_DATA>
            <COLOUR_ID>3</COLOUR_ID>
          </jtis_journey_time>
          <jtis_journey_time>
            <LOCATION_ID>SJ1</LOCATION_ID>
            <DESTINATION_ID>LRT</DESTINATION_ID>
            <JOURNEY_TYPE>2</JOURNEY_TYPE>
            <JOURNEY_DATA>1</JOURNEY_DATA>
            <COLOUR_ID>1</COLOUR_ID>
          </jtis_journey_time>
        </jtis_journey_list>
        """
        let recs = JourneyTimeService.scanRecords(xml)
        XCTAssertEqual(recs.count, 2)
        XCTAssertEqual(recs[0].location, "H2")
        XCTAssertEqual(recs[0].destination, "CH")
        XCTAssertEqual(recs[0].journeyData, "5")
        XCTAssertEqual(recs[0].colourID, "3")
        XCTAssertEqual(recs[0].captureDate, "2026-07-18T00:30:00")
        XCTAssertEqual(recs[1].journeyType, "2")
    }

    func testScanTolerantOfGarbage() {
        XCTAssertTrue(JourneyTimeService.scanRecords("").isEmpty)
        XCTAssertTrue(JourneyTimeService.scanRecords("<html>error page</html>").isEmpty)
        // unterminated block dropped, no crash/hang
        XCTAssertTrue(JourneyTimeService.scanRecords("<jtis_journey_time><LOCATION_ID>X").isEmpty)
    }
}
