// Fetches TD Journey Time Indicators v2 XML and maps the configured
// slot pairs into protocol entries.
//
// Parsing is a manual string scan, NOT NSXMLParser: on iOS 27 the
// Foundation/libxml2 delegate bridging over-releases the attributes
// dictionary when driven from a Swift Concurrency thread (SIGSEGV in
// objc_release under parser(_:didStartElement:...), seen in the field).
// The feed is flat <jtis_journey_time> blocks, so scanning is simpler AND
// immune. (The feed's default XML namespace is also a non-issue this way.)
import Foundation

final class JourneyTimeService {
    static let url = URL(string: "https://resource.data.one.gov.hk/td/jss/Journeytimev2.xml")!

    struct Record {
        var location = ""
        var destination = ""
        var journeyType = ""
        var journeyData = ""
        var colourID = ""
        var captureDate = ""
    }

    func fetch() async throws -> (captureEpoch: UInt32, entries: [DashProtocol.JourneyEntry]) {
        var req = URLRequest(url: Self.url)
        req.timeoutInterval = 15
        let (data, _) = try await URLSession.shared.data(for: req)
        return parse(data)
    }

    func parse(_ data: Data) -> (captureEpoch: UInt32, entries: [DashProtocol.JourneyEntry]) {
        let records = Self.scanRecords(String(decoding: data, as: UTF8.self))

        var byPair: [String: Record] = [:]
        var captureEpoch = UInt32(Date().timeIntervalSince1970)
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        df.timeZone = TimeZone(identifier: "Asia/Hong_Kong")
        for r in records {
            byPair["\(r.location)|\(r.destination)"] = r
            if let d = df.date(from: r.captureDate) {
                captureEpoch = UInt32(d.timeIntervalSince1970)
            }
        }

        let entries = SlotConfig.journeySlots().map { slot -> DashProtocol.JourneyEntry in
            guard let r = byPair["\(slot.location)|\(slot.destination)"] else {
                return .init(slot: slot.slot, minutes: DashProtocol.minutesNA, colour: 0)
            }
            let colour = UInt8(r.colourID).flatMap { (1...3).contains($0) ? $0 : nil } ?? 0
            if r.journeyType == "1", let mins = Int(r.journeyData), mins >= 0 {
                return .init(slot: slot.slot, minutes: UInt8(min(mins, 250)), colour: colour)
            }
            if r.journeyType == "2", r.journeyData == "1" {
                return .init(slot: slot.slot, minutes: DashProtocol.minutesCongestion, colour: colour)
            }
            if r.journeyType == "2", r.journeyData == "3" {
                return .init(slot: slot.slot, minutes: DashProtocol.minutesClosed, colour: colour)
            }
            return .init(slot: slot.slot, minutes: DashProtocol.minutesNA, colour: 0)
        }
        return (captureEpoch, entries)
    }

    // MARK: manual scan

    /// All <jtis_journey_time> blocks → Records. Tag names are literal —
    /// the feed declares a default namespace, so elements carry no prefix.
    static func scanRecords(_ xml: String) -> [Record] {
        var records: [Record] = []
        var cursor = xml.startIndex
        while let open = xml.range(of: "<jtis_journey_time>", range: cursor..<xml.endIndex),
              let close = xml.range(of: "</jtis_journey_time>",
                                    range: open.upperBound..<xml.endIndex) {
            let block = xml[open.upperBound..<close.lowerBound]
            var r = Record()
            r.location = tagText("LOCATION_ID", in: block)
            r.destination = tagText("DESTINATION_ID", in: block)
            r.journeyType = tagText("JOURNEY_TYPE", in: block)
            r.journeyData = tagText("JOURNEY_DATA", in: block)
            r.colourID = tagText("COLOUR_ID", in: block)
            r.captureDate = tagText("CAPTURE_DATE", in: block)
            records.append(r)
            cursor = close.upperBound
        }
        return records
    }

    private static func tagText(_ name: String, in block: Substring) -> String {
        guard let o = block.range(of: "<\(name)>"),
              let c = block.range(of: "</\(name)>", range: o.upperBound..<block.endIndex)
        else { return "" }
        return block[o.upperBound..<c.lowerBound]
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
