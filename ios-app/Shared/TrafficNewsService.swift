// TD Special Traffic News — 運輸署特別交通消息 (XML feed).
// Parses the government CDN XML into short-form incidents; CurrentStatus == 2
// means resolved/re-opened, so active incidents are the ones with status != 2.
import Foundation

final class TrafficNewsService {
    static let url = URL(
        string: "https://resource.data.one.gov.hk/td/tc/specialtrafficnews.xml")!
    private static let cacheKey = "trafficNewsSnapshot"
    private static let fetchedAtKey = "trafficNewsFetchedAt"

    struct Incident: Codable, Equatable {
        var msgID: String
        var status: Int
        var textCht: String
        var textEng: String
        var refDate: String
    }

    private(set) var incidents: [Incident] = []
    private(set) var fetchedAt: Date?

    init() {
        if let data = AppGroup.defaults.data(forKey: Self.cacheKey),
           let list = try? JSONDecoder().decode([Incident].self, from: data) {
            incidents = list
        }
        let t = AppGroup.defaults.double(forKey: Self.fetchedAtKey)
        if t > 0 { fetchedAt = Date(timeIntervalSince1970: t) }
    }

    var ageMinutes: Double { fetchedAt.map { -$0.timeIntervalSinceNow / 60 } ?? .infinity }

    /// Ongoing incidents (CurrentStatus != 2, i.e. not resolved/re-opened).
    var activeCount: Int { incidents.filter { $0.status != 2 }.count }

    @discardableResult
    func refreshIfStale() async -> Bool {
        guard ageMinutes > 3 || incidents.isEmpty else { return true }
        var req = URLRequest(url: Self.url)
        req.timeoutInterval = 15
        req.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let list = Self.parse(data) else { return !incidents.isEmpty }
        incidents = list
        fetchedAt = Date()
        if let encoded = try? JSONEncoder().encode(list) {
            AppGroup.defaults.set(encoded, forKey: Self.cacheKey)
        }
        AppGroup.defaults.set(fetchedAt!.timeIntervalSince1970, forKey: Self.fetchedAtKey)
        return true
    }

    /// <body><message><msgID/><CurrentStatus/><ChinShort/><EngShort/>
    /// <ReferenceDate/>…</message>…</body>. Default namespace is delivered as
    /// plain element names by XMLParser.
    static func parse(_ data: Data) -> [Incident]? {
        let parser = XMLParser(data: data)
        let delegate = TrafficNewsParserDelegate()
        parser.delegate = delegate
        guard parser.parse() else { return nil }
        return delegate.incidents
    }
}

private final class TrafficNewsParserDelegate: NSObject, XMLParserDelegate {
    private(set) var incidents: [Incident] = []

    private var current: TrafficNewsService.Incident?
    private var buffer = ""

    typealias Incident = TrafficNewsService.Incident

    func parser(_ parser: XMLParser, didStartElement elementName: String,
                namespaceURI: String?, qualifiedName qName: String?,
                attributes attributeDict: [String: String]) {
        if elementName == "message" {
            current = Incident(msgID: "", status: 0, textCht: "", textEng: "", refDate: "")
        }
        buffer = ""
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        buffer += string
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String,
                namespaceURI: String?, qualifiedName qName: String?) {
        let text = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
        switch elementName {
        case "msgID":
            current?.msgID = text
        case "CurrentStatus":
            current?.status = Int(text) ?? 0
        case "ChinShort":
            current?.textCht = text
        case "EngShort":
            current?.textEng = text
        case "ReferenceDate":
            current?.refDate = text
        case "message":
            if let incident = current { incidents.append(incident) }
            current = nil
        default:
            break
        }
        buffer = ""
    }
}
