import Foundation

private let operatorBusCatalogTTL: TimeInterval = 24 * 60 * 60

// Long Win route codes are the verified TD routes-and-fares set
// (data.gov.hk resource f55ff629-70fd-4406-aa4e-5e0e0574f50b, COMPANY_CODE LWB / LWB+CTB).
// Live KMB stop-ETA still reports these rows with co=KMB (checked on A31).
enum BusOperator: String, CaseIterable, Hashable, Sendable {
    case kmb
    case ctb
    case lwb
    case nlb
    case mtrBus
    case gmb

    var title: String {
        switch self {
        case .kmb: return "九巴"
        case .ctb: return "城巴"
        case .lwb: return "龍運"
        case .nlb: return "嶼巴"
        case .mtrBus: return "港鐵巴士"
        case .gmb: return "專線小巴"
        }
    }

    /// Official current route names operated by Long Win. Match is exact, not a prefix rule.
    static func isLongWinRoute(_ route: String) -> Bool {
        longWinRouteCodes.contains(route)
    }

    private static let longWinRouteCodes: Set<String> = [
        "A30", "A31", "A32", "A33", "A33X", "A34", "A36", "A37", "A38",
        "A41", "A41P", "A42", "A43", "A43P", "A46", "A47X",
        "E31", "E32", "E32A", "E33", "E33P", "E36", "E36A", "E36C", "E36P", "E36S", "E37", "E37C",
        "E41", "E42", "E42C", "E42P", "E43",
        "N30", "N31", "N42", "N42A", "N64",
        "NA30", "NA31", "NA32", "NA33", "NA36", "NA37", "NA40", "NA41", "NA43", "NA47", "NA52",
        "R33", "R42", "R8",
        "S1", "S64", "S64C", "S64P", "S64X",
    ]
}

struct OperatorBusVisit: Identifiable, Hashable, Sendable {
    let id: String
    let route: String
    let direction: String
    let serviceType: String
    let sequence: Int
    let destination: String
    let routeID: String?
}

struct OperatorBusStop: Identifiable, Hashable, Sendable {
    var id: String { "\(op.rawValue):\(providerID)" }
    let providerID: String
    let nameZh: String
    let nameEn: String
    let latitude: Double
    let longitude: Double
    let op: BusOperator
    let visits: [OperatorBusVisit]
}

struct OperatorBusArrival: Identifiable, Sendable {
    let id: String
    let route: String
    let destination: String
    let eta: [Date]
    let remark: String?
}

actor OperatorBusDirectory {
    static let shared = OperatorBusDirectory()

    func load(force: Bool = false) async throws -> [OperatorBusStop] {
        if !force, let cached = memory, Self.cacheIsFresh(cached.at) {
            return cached.stops
        }
        if !force, let disk = readDiskCache(), Self.cacheIsFresh(disk.at),
           let stops = try? parseCatalog(disk.data) {
            memory = (disk.at, stops)
            return stops
        }

        do {
            let data = try await fetchData(from: Self.catalogURL)
            let stops = try parseCatalog(data)
            let now = Date()
            writeDiskCache(data, at: now)
            memory = (now, stops)
            return stops
        } catch {
            if let cached = memory { return cached.stops }
            if let disk = readDiskCache(), let stops = try? parseCatalog(disk.data) {
                memory = (disk.at, stops)
                return stops
            }
            throw error
        }
    }

    func fetchArrivals(stop: OperatorBusStop) async throws -> [OperatorBusArrival] {
        let now = Date()
        switch stop.op {
        case .kmb, .lwb:
            let data = try await fetchData(from: Self.kmbStopURL(stop.providerID))
            return try Self.kmbArrivals(data: data, stop: stop, now: now)
        case .ctb:
            let data = try await fetchData(from: Self.batchStopURL(company: "CTB", providerID: stop.providerID))
            return try Self.citybusFamilyArrivals(data: data, stop: stop, company: "CTB", now: now)
        case .nlb:
            let data = try await fetchData(from: Self.batchStopURL(company: "NLB", providerID: stop.providerID))
            return try Self.citybusFamilyArrivals(data: data, stop: stop, company: "NLB", now: now)
        case .gmb:
            let data = try await fetchData(from: Self.gmbStopURL(stop.providerID))
            return try Self.gmbArrivals(data: data, stop: stop, now: now)
        case .mtrBus:
            return try await mtrArrivals(stop: stop, now: now)
        }
    }

    private var memory: (at: Date, stops: [OperatorBusStop])?
    private let session: URLSession

    /// A stamp in the future is not a fresh catalogue; both memory and disk use this check.
    nonisolated static func cacheIsFresh(_ at: Date, now: Date = Date()) -> Bool {
        let age = now.timeIntervalSince(at)
        return age >= 0 && age < operatorBusCatalogTTL
    }
    private static let catalogURL = URL(string: "https://data.hkbus.app/routeFareList.min.json")!
    private static let mtrURL = URL(string: "https://rt.data.gov.hk/v1/transport/mtr/bus/getSchedule")!
    private static let unavailableMTRSeconds = 108_000

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 25
        config.timeoutIntervalForResource = 25
        config.waitsForConnectivity = false
        session = URLSession(configuration: config)
    }

    private func fetchData(from url: URL) async throws -> Data {
        let (data, response) = try await session.data(from: url)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        return data
    }

    private func postJSON(_ body: Data, to url: URL) async throws -> Data {
        var request = URLRequest(url: url, timeoutInterval: 25)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        return data
    }

    private static func kmbStopURL(_ providerID: String) -> URL {
        let encoded = pathEscape(providerID)
        return URL(string: "https://data.etabus.gov.hk/v1/transport/kmb/stop-eta/\(encoded)")!
    }

    private static func batchStopURL(company: String, providerID: String) -> URL {
        let encoded = pathEscape(providerID)
        return URL(string: "https://rt.data.gov.hk/v1/transport/batch/stop-eta/\(company)/\(encoded)?lang=zh-hant")!
    }

    private static func gmbStopURL(_ providerID: String) -> URL {
        let encoded = pathEscape(providerID)
        return URL(string: "https://data.etagmb.gov.hk/eta/stop/\(encoded)")!
    }

    private static func pathEscape(_ raw: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/")
        return raw.addingPercentEncoding(withAllowedCharacters: allowed) ?? raw
    }

    func stops(fromCatalog data: Data) throws -> [OperatorBusStop] {
        try parseCatalog(data)
    }

    func arrivals(fromBatch data: Data, stop: OperatorBusStop, company: String, now: Date) throws -> [OperatorBusArrival] {
        try Self.citybusFamilyArrivals(data: data, stop: stop, company: company, now: now)
    }

    func arrivals(fromKMB data: Data, stop: OperatorBusStop, now: Date) throws -> [OperatorBusArrival] {
        try Self.kmbArrivals(data: data, stop: stop, now: now)
    }

    func arrival(fromMTR data: Data, route: String, stop: OperatorBusStop, now: Date, fetchedAt: Date) -> OperatorBusArrival {
        Self.mtrRouteCard(data: data, route: route, stop: stop, now: now, fetchedAt: fetchedAt)
    }
}

// MARK: - Catalog

private extension OperatorBusDirectory {
    struct CatalogFile: Decodable {
        let routeList: [String: CatalogRoute]
        let stopList: [String: CatalogStop]
    }

    struct CatalogRoute: Decodable {
        let bound: [String: String]
        let co: [String]
        let dest: CatalogName
        let gtfsId: String?
        let nlbId: String?
        let route: String
        let serviceType: String
        let stops: [String: [String]]

        init(from decoder: Decoder) throws {
            let box = try decoder.container(keyedBy: CodingKeys.self)
            bound = (try? box.decode([String: String].self, forKey: .bound)) ?? [:]
            co = (try? box.decode([String].self, forKey: .co)) ?? []
            dest = (try? box.decode(CatalogName.self, forKey: .dest)) ?? CatalogName(en: "", zh: "")
            gtfsId = try box.decodeIfPresent(LooseString.self, forKey: .gtfsId)?.value
            nlbId = try box.decodeIfPresent(LooseString.self, forKey: .nlbId)?.value
            route = (try? box.decode(LooseString.self, forKey: .route))?.value ?? ""
            serviceType = (try? box.decode(LooseString.self, forKey: .serviceType))?.value ?? ""
            stops = (try? box.decode([String: [String]].self, forKey: .stops)) ?? [:]
        }

        private enum CodingKeys: String, CodingKey {
            case bound, co, dest, gtfsId, nlbId, route, serviceType, stops
        }
    }

    struct CatalogStop: Decodable {
        let location: CatalogLocation
        let name: CatalogName
    }

    struct CatalogLocation: Decodable {
        let lat: Double
        let lng: Double
    }

    struct CatalogName: Decodable {
        let en: String
        let zh: String
    }

    func parseCatalog(_ data: Data) throws -> [OperatorBusStop] {
        let catalog = try JSONDecoder().decode(CatalogFile.self, from: data)
        var buckets: [String: Bucket] = [:]
        buckets.reserveCapacity(catalog.stopList.count)

        for (routeKey, route) in catalog.routeList where !route.route.isEmpty {
            for code in route.co {
                guard let resolved = Self.resolve(catalogCode: code, routeName: route.route) else { continue }
                let stopIDs = route.stops[code] ?? []
                guard !stopIDs.isEmpty else { continue }
                let direction = route.bound[code] ?? ""
                let destination = route.dest.zh.isEmpty ? route.dest.en : route.dest.zh
                let routeID = route.gtfsId ?? route.nlbId
                for (offset, providerID) in stopIDs.enumerated() {
                    guard let place = catalog.stopList[providerID] else { continue }
                    let sequence = offset + 1
                    let visitID = "\(resolved.rawValue):\(providerID):\(routeKey):\(sequence)"
                    let visit = OperatorBusVisit(
                        id: visitID,
                        route: route.route,
                        direction: direction,
                        serviceType: route.serviceType,
                        sequence: sequence,
                        destination: destination,
                        routeID: routeID
                    )
                    let key = "\(resolved.rawValue)\u{1f}\(providerID)"
                    var bucket = buckets[key] ?? Bucket(
                        providerID: providerID,
                        nameZh: place.name.zh,
                        nameEn: place.name.en,
                        latitude: place.location.lat,
                        longitude: place.location.lng,
                        op: resolved,
                        visits: []
                    )
                    if !bucket.visitIDs.contains(visit.id) {
                        bucket.visitIDs.insert(visit.id)
                        bucket.visits.append(visit)
                    }
                    buckets[key] = bucket
                }
            }
        }

        return buckets.values
            .map { bucket in
                OperatorBusStop(
                    providerID: bucket.providerID,
                    nameZh: bucket.nameZh,
                    nameEn: bucket.nameEn,
                    latitude: bucket.latitude,
                    longitude: bucket.longitude,
                    op: bucket.op,
                    visits: bucket.visits
                )
            }
            .sorted { $0.id < $1.id }
    }

    struct Bucket {
        var providerID: String
        var nameZh: String
        var nameEn: String
        var latitude: Double
        var longitude: Double
        var op: BusOperator
        var visits: [OperatorBusVisit]
        var visitIDs: Set<String> = []
    }

    static func resolve(catalogCode: String, routeName: String) -> BusOperator? {
        switch catalogCode {
        case "kmb":
            return BusOperator.isLongWinRoute(routeName) ? .lwb : .kmb
        case "ctb":
            return .ctb
        case "nlb":
            return .nlb
        case "gmb":
            return .gmb
        case "lrtfeeder":
            return .mtrBus
        default:
            return nil
        }
    }

    func readDiskCache() -> (at: Date, data: Data)? {
        guard let file = cacheFileURL(), let stamp = stampFileURL(),
              let rawStamp = try? String(contentsOf: stamp, encoding: .utf8),
              let interval = TimeInterval(rawStamp.trimmingCharacters(in: .whitespacesAndNewlines)),
              let data = try? Data(contentsOf: file), !data.isEmpty else { return nil }
        return (Date(timeIntervalSince1970: interval), data)
    }

    func writeDiskCache(_ data: Data, at date: Date) {
        guard let file = cacheFileURL(), let stamp = stampFileURL() else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
        try? String(date.timeIntervalSince1970).write(to: stamp, atomically: true, encoding: .utf8)
    }

    func cacheFileURL() -> URL? {
        cacheDirectory()?.appendingPathComponent("routeFareList.min.json")
    }

    func stampFileURL() -> URL? {
        cacheDirectory()?.appendingPathComponent("routeFareList.min.json.stamp")
    }

    func cacheDirectory() -> URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("HKCarDash", isDirectory: true)
            .appendingPathComponent("OperatorBus", isDirectory: true)
    }
}

// MARK: - KMB / LWB

private extension OperatorBusDirectory {
    struct KMBEnvelope: Decodable {
        let data: [KMBRow]
    }

    struct KMBRow: Decodable {
        let route: String
        let dir: String
        let serviceType: String
        let seq: Int
        let eta: String
        let remark: String

        init(from decoder: Decoder) throws {
            let box = try decoder.container(keyedBy: CodingKeys.self)
            route = (try? box.decode(LooseString.self, forKey: .route))?.value ?? ""
            dir = (try? box.decode(LooseString.self, forKey: .dir))?.value ?? ""
            serviceType = (try? box.decode(LooseString.self, forKey: .serviceType))?.value ?? ""
            seq = (try? box.decode(LooseInt.self, forKey: .seq))?.int ?? -1
            eta = (try? box.decode(LooseString.self, forKey: .eta))?.value ?? ""
            remark = (try? box.decode(LooseString.self, forKey: .remark))?.value ?? ""
        }

        private enum CodingKeys: String, CodingKey {
            case route, dir, seq, eta
            case serviceType = "service_type"
            case remark = "rmk_tc"
        }
    }

    static func kmbArrivals(data: Data, stop: OperatorBusStop, now: Date) throws -> [OperatorBusArrival] {
        let rows = try JSONDecoder().decode(KMBEnvelope.self, from: data).data
        var dates: [String: [Date]] = [:]
        var remarks: [String: [String]] = [:]
        let visitKeys = Set(stop.visits.map(kmbKey))
        for row in rows {
            let key = "\(row.route)|\(row.dir.uppercased())|\(row.serviceType)|\(row.seq)"
            guard visitKeys.contains(key) else { continue }
            if let date = HongKongClock.date(fromISO8601: row.eta), date >= now {
                dates[key, default: []].append(date)
            }
            let remark = row.remark.trimmingCharacters(in: .whitespacesAndNewlines)
            if !remark.isEmpty { remarks[key, default: []].append(remark) }
        }
        let visitsByID = Dictionary(uniqueKeysWithValues: stop.visits.map { ($0.id, $0) })
        var shownTimetables = Set<KMBTimetable>()
        return cards(for: stop, dates: dates, remarks: remarks, key: kmbKey).filter { card in
            guard !card.eta.isEmpty, let visit = visitsByID[card.id] else { return true }
            // Long Win can publish the same trip under multiple service types at one pole.
            return shownTimetables.insert(KMBTimetable(
                route: card.route, direction: visit.direction.uppercased(), sequence: visit.sequence,
                destination: card.destination, eta: card.eta, remark: card.remark
            )).inserted
        }
    }

    struct KMBTimetable: Hashable {
        let route: String
        let direction: String
        let sequence: Int
        let destination: String
        let eta: [Date]
        let remark: String?
    }

    static func kmbKey(_ visit: OperatorBusVisit) -> String {
        "\(visit.route)|\(visit.direction.uppercased())|\(visit.serviceType)|\(visit.sequence)"
    }
}

// MARK: - CTB / NLB

private extension OperatorBusDirectory {
    struct BatchEnvelope: Decodable {
        let data: [BatchRow]
    }

    struct BatchRow: Decodable {
        let co: String
        let route: String
        let dir: String?
        let seq: Int?
        let stop: String
        let dest: String
        let eta: String
        let remark: String
        let variant: String
        let departed: String
        let noGPS: String

        init(from decoder: Decoder) throws {
            let box = try decoder.container(keyedBy: CodingKeys.self)
            co = (try? box.decode(LooseString.self, forKey: .co))?.value ?? ""
            route = (try? box.decode(LooseString.self, forKey: .route))?.value ?? ""
            dir = try box.decodeIfPresent(LooseString.self, forKey: .dir)?.value
            seq = try box.decodeIfPresent(LooseInt.self, forKey: .seq)?.int
            stop = (try? box.decode(LooseString.self, forKey: .stop))?.value ?? ""
            dest = (try? box.decode(LooseString.self, forKey: .dest))?.value ?? ""
            eta = (try? box.decode(LooseString.self, forKey: .eta))?.value ?? ""
            remark = (try? box.decode(LooseString.self, forKey: .rmk))?.value ?? ""
            variant = (try? box.decode(LooseString.self, forKey: .routeVariantName))?.value ?? ""
            departed = (try? box.decode(LooseString.self, forKey: .departed))?.value ?? ""
            noGPS = (try? box.decode(LooseString.self, forKey: .noGPS))?.value ?? ""
        }

        private enum CodingKeys: String, CodingKey {
            case co, route, dir, seq, stop, dest, eta, rmk, routeVariantName, departed, noGPS
        }
    }

    struct LiveGroup {
        var route: String
        var destination: String
        var dir: String
        var seq: Int
        var dates: [Date] = []
        var remarks: [String] = []
    }

    static func citybusFamilyArrivals(data: Data, stop: OperatorBusStop, company: String, now: Date) throws -> [OperatorBusArrival] {
        let rows = try JSONDecoder().decode(BatchEnvelope.self, from: data).data
        let companyCode = company.uppercased()
        let accepted = rows.filter { $0.co.uppercased() == companyCode && $0.stop == stop.providerID && $0.departed != "1" }
        if companyCode == "NLB" {
            return nlbArrivals(rows: accepted, stop: stop, now: now)
        }
        return ctbArrivals(rows: accepted, stop: stop, now: now)
    }

    static func ctbArrivals(rows: [BatchRow], stop: OperatorBusStop, now: Date) -> [OperatorBusArrival] {
        var groups: [String: LiveGroup] = [:]
        for row in rows {
            guard let dir = row.dir, let seq = row.seq else { continue }
            let key = "\(row.route)|\(dir.uppercased())|\(seq)"
            var group = groups[key] ?? LiveGroup(route: row.route, destination: "", dir: dir.uppercased(), seq: seq)
            if group.destination.isEmpty { group.destination = row.dest }
            if let date = HongKongClock.date(fromISO8601: row.eta), date >= now {
                group.dates.append(date)
            }
            appendRemark(row.remark, variant: row.variant, scheduled: row.noGPS == "1", into: &group.remarks)
            groups[key] = group
        }
        return liveCards(groups: groups, stop: stop) { group in
            stop.visits.filter {
                $0.route == group.route && !group.dir.isEmpty &&
                    $0.direction.uppercased().contains(group.dir) && $0.sequence == group.seq
            }
        } identity: { group in
            "\(stop.op.rawValue):\(stop.providerID):\(group.route):\(group.dir):\(group.seq)"
        }
    }

    static func nlbArrivals(rows: [BatchRow], stop: OperatorBusStop, now: Date) -> [OperatorBusArrival] {
        var groups: [String: LiveGroup] = [:]
        for row in rows {
            let key = "\(row.route)|\(normalizeDestination(row.dest))"
            var group = groups[key] ?? LiveGroup(route: row.route, destination: row.dest, dir: "", seq: 0)
            if group.destination.isEmpty { group.destination = row.dest }
            if let date = HongKongClock.date(fromISO8601: row.eta), date >= now {
                group.dates.append(date)
            }
            appendRemark(row.remark, variant: row.variant, scheduled: row.noGPS == "1", into: &group.remarks)
            groups[key] = group
        }
        return liveCards(groups: groups, stop: stop) { group in
            let wanted = normalizeDestination(group.destination)
            return stop.visits.filter {
                $0.route == group.route && normalizeDestination($0.destination) == wanted
            }
        } identity: { group in
            "\(stop.op.rawValue):\(stop.providerID):\(group.route):\(normalizeDestination(group.destination))"
        }
    }

    static func liveCards(
        groups: [String: LiveGroup],
        stop: OperatorBusStop,
        matches: (LiveGroup) -> [OperatorBusVisit],
        identity: (LiveGroup) -> String
    ) -> [OperatorBusArrival] {
        var cards: [OperatorBusArrival] = []
        var represented = Set<String>()
        var representedVisits = Set<String>()
        for key in groups.keys.sorted() {
            guard let group = groups[key] else { continue }
            let visits = matches(group)
            let destination = resolvedDestination(live: group.destination, visits: visits)
            represented.insert("\(group.route)|\(normalizeDestination(destination))")
            representedVisits.formUnion(visits.map(\.id))
            cards.append(OperatorBusArrival(
                id: "live:\(identity(group))",
                route: group.route,
                destination: destination,
                eta: Set(group.dates).sorted(),
                remark: joinedRemarks(group.remarks)
            ))
        }
        var fallbacks = Set<String>()
        for visit in stop.visits {
            let key = "\(visit.route)|\(normalizeDestination(visit.destination))"
            guard !representedVisits.contains(visit.id), !represented.contains(key),
                  fallbacks.insert(key).inserted else { continue }
            cards.append(arrival(visit, dates: [], remarks: []))
        }
        return cards
    }

    static func resolvedDestination(live: String, visits: [OperatorBusVisit]) -> String {
        if !live.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return live }
        let names = Set(visits.map { normalizeDestination($0.destination) }.filter { !$0.isEmpty })
        guard names.count == 1, let name = visits.first(where: { normalizeDestination($0.destination) == names.first })?.destination else {
            return ""
        }
        return name
    }

    static func normalizeDestination(_ raw: String) -> String {
        var text = raw.folding(options: [.caseInsensitive, .widthInsensitive, .diacriticInsensitive], locale: Locale(identifier: "zh_HK"))
        let dropped = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)
        text.unicodeScalars.removeAll { dropped.contains($0) }
        return text
    }

    static func appendRemark(_ remark: String, variant: String, scheduled: Bool, into remarks: inout [String]) {
        if scheduled && !remarks.contains("預定") { remarks.append("預定") }
        let trimmed = remark.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { remarks.append(trimmed) }
        let extra = variant.trimmingCharacters(in: .whitespacesAndNewlines)
        if !extra.isEmpty { remarks.append(extra) }
    }

    static func joinedRemarks(_ remarks: [String]) -> String? {
        var seen = Set<String>()
        let unique = remarks.filter { seen.insert($0).inserted }
        return unique.isEmpty ? nil : unique.joined(separator: " · ")
    }
}

// MARK: - GMB

private extension OperatorBusDirectory {
    struct GMBEnvelope: Decodable {
        let data: [GMBRow]
    }

    struct GMBRow: Decodable {
        let routeID: Int
        let routeSeq: Int
        let stopSeq: Int
        let enabled: Bool
        let eta: [GMBEta]

        init(from decoder: Decoder) throws {
            let box = try decoder.container(keyedBy: CodingKeys.self)
            routeID = (try? box.decode(LooseInt.self, forKey: .routeID))?.int ?? -1
            routeSeq = (try? box.decode(LooseInt.self, forKey: .routeSeq))?.int ?? -1
            stopSeq = (try? box.decode(LooseInt.self, forKey: .stopSeq))?.int ?? -1
            enabled = (try? box.decode(Bool.self, forKey: .enabled)) ?? true
            eta = (try? box.decode([GMBEta].self, forKey: .eta)) ?? []
        }

        private enum CodingKeys: String, CodingKey {
            case routeID = "route_id"
            case routeSeq = "route_seq"
            case stopSeq = "stop_seq"
            case enabled, eta
        }
    }

    struct GMBEta: Decodable {
        let timestamp: String
        let remark: String

        init(from decoder: Decoder) throws {
            let box = try decoder.container(keyedBy: CodingKeys.self)
            timestamp = (try? box.decode(LooseString.self, forKey: .timestamp))?.value ?? ""
            remark = (try? box.decode(LooseString.self, forKey: .remarksTC))?.value ?? ""
        }

        private enum CodingKeys: String, CodingKey {
            case timestamp
            case remarksTC = "remarks_tc"
        }
    }

    static func gmbArrivals(data: Data, stop: OperatorBusStop, now: Date) throws -> [OperatorBusArrival] {
        let rows = try JSONDecoder().decode(GMBEnvelope.self, from: data).data
        var dates: [String: [Date]] = [:]
        var remarks: [String: [String]] = [:]
        let visitKeys = Set(stop.visits.compactMap(gmbKey))
        for row in rows where row.enabled {
            let key = "\(row.routeID)|\(row.routeSeq)|\(row.stopSeq)"
            guard visitKeys.contains(key) else { continue }
            for item in row.eta {
                if let date = HongKongClock.date(fromISO8601: item.timestamp), date >= now {
                    dates[key, default: []].append(date)
                }
                let remark = item.remark.trimmingCharacters(in: .whitespacesAndNewlines)
                if !remark.isEmpty { remarks[key, default: []].append(remark) }
            }
        }
        return cards(for: stop, dates: dates, remarks: remarks, key: gmbKey)
    }

    static func gmbKey(_ visit: OperatorBusVisit) -> String? {
        guard let routeID = visit.routeID, !routeID.isEmpty else { return nil }
        let seq: String
        switch visit.direction.uppercased() {
        case "O": seq = "1"
        case "I": seq = "2"
        default: return nil
        }
        return "\(routeID)|\(seq)|\(visit.sequence)"
    }
}

// MARK: - MTR Bus

private extension OperatorBusDirectory {
    struct MTRRequest: Encodable {
        let language: String
        let routeName: String
    }

    struct MTRSchedule: Decodable {
        let busStop: [MTRStop]
        let routeName: String
        let status: String

        init(from decoder: Decoder) throws {
            let box = try decoder.container(keyedBy: CodingKeys.self)
            busStop = (try? box.decode([MTRStop].self, forKey: .busStop)) ?? []
            routeName = (try? box.decode(LooseString.self, forKey: .routeName))?.value ?? ""
            status = (try? box.decode(LooseString.self, forKey: .status))?.value ?? ""
        }

        private enum CodingKeys: String, CodingKey { case busStop, routeName, status }
    }

    struct MTRStop: Decodable {
        let bus: [MTRBus]
        let busStopId: String
        let isSuspended: String

        init(from decoder: Decoder) throws {
            let box = try decoder.container(keyedBy: CodingKeys.self)
            bus = (try? box.decode([MTRBus].self, forKey: .bus)) ?? []
            busStopId = (try? box.decode(LooseString.self, forKey: .busStopId))?.value ?? ""
            isSuspended = (try? box.decode(LooseString.self, forKey: .isSuspended))?.value ?? ""
        }

        private enum CodingKeys: String, CodingKey { case bus, busStopId, isSuspended }
    }

    struct MTRBus: Decodable {
        let arrivalTimeInSecond: Int?
        let departureTimeInSecond: Int?
        let isScheduled: String
        let busRemark: String?

        init(from decoder: Decoder) throws {
            let box = try decoder.container(keyedBy: CodingKeys.self)
            arrivalTimeInSecond = try box.decodeIfPresent(LooseInt.self, forKey: .arrivalTimeInSecond)?.int
            departureTimeInSecond = try box.decodeIfPresent(LooseInt.self, forKey: .departureTimeInSecond)?.int
            isScheduled = (try? box.decode(LooseString.self, forKey: .isScheduled))?.value ?? ""
            busRemark = try box.decodeIfPresent(LooseString.self, forKey: .busRemark)?.value
        }

        private enum CodingKeys: String, CodingKey {
            case arrivalTimeInSecond, departureTimeInSecond, isScheduled, busRemark
        }
    }

    func mtrArrivals(stop: OperatorBusStop, now: Date) async throws -> [OperatorBusArrival] {
        let routes = Array(Set(stop.visits.map(\.route))).sorted()
        var byRoute: [String: (dates: [Date], remarks: [String])] = [:]
        var index = 0
        let limit = 4
        while index < routes.count {
            let end = min(index + limit, routes.count)
            let slice = routes[index..<end]
            index = end
            try await withThrowingTaskGroup(of: (String, [Date], [String]).self) { group in
                for route in slice {
                    group.addTask {
                        let body = try JSONEncoder().encode(MTRRequest(language: "zh", routeName: route))
                        let data = try await self.postJSON(body, to: Self.mtrURL)
                        let fetchedAt = Date()
                        let card = Self.mtrRouteCard(data: data, route: route, stop: stop, now: now, fetchedAt: fetchedAt)
                        return (route, card.eta, card.remark.map { [$0] } ?? [])
                    }
                }
                for try await (route, dates, remarks) in group {
                    var slot = byRoute[route] ?? ([], [])
                    slot.dates.append(contentsOf: dates)
                    slot.remarks.append(contentsOf: remarks)
                    byRoute[route] = slot
                }
            }
        }

        return routes.map { route in
            let slot = byRoute[route] ?? ([], [])
            return Self.mtrCard(route: route, stop: stop, dates: slot.dates, remarks: slot.remarks)
        }
    }

    static func mtrRouteCard(data: Data, route: String, stop: OperatorBusStop, now: Date, fetchedAt: Date) -> OperatorBusArrival {
        guard let schedule = try? JSONDecoder().decode(MTRSchedule.self, from: data),
              schedule.status == "0",
              schedule.routeName.isEmpty || schedule.routeName == route else {
            return mtrCard(route: route, stop: stop, dates: [], remarks: [])
        }
        let terminal = stop.visits.contains { $0.route == route && $0.sequence == 1 }
        var dates: [Date] = []
        var remarks: [String] = []
        for place in schedule.busStop where place.busStopId == stop.providerID && place.isSuspended != "1" {
            for bus in place.bus {
                if bus.arrivalTimeInSecond == unavailableMTRSeconds,
                   terminal,
                   bus.isScheduled == "1",
                   let departure = mtrDeparture(seconds: bus.departureTimeInSecond, fetchedAt: fetchedAt, now: now) {
                    dates.append(departure)
                    remarks.append("預定開出")
                } else if let arrival = mtrDate(seconds: bus.arrivalTimeInSecond, fetchedAt: fetchedAt, now: now) {
                    dates.append(arrival)
                }
                if let note = bus.busRemark?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty {
                    remarks.append(note)
                }
            }
        }
        return mtrCard(route: route, stop: stop, dates: dates, remarks: remarks)
    }

    static func mtrCard(route: String, stop: OperatorBusStop, dates: [Date], remarks: [String]) -> OperatorBusArrival {
        let visits = stop.visits.filter { $0.route == route }
        let label = visits.first { $0.sequence == 1 }?.destination ?? visits.first?.destination ?? ""
        let id = visits.count == 1 ? visits[0].id : "live:\(stop.op.rawValue):\(stop.providerID):\(route)"
        return OperatorBusArrival(id: id, route: route, destination: label, eta: dates.sorted(), remark: joinedRemarks(remarks))
    }

    static func mtrDate(seconds: Int?, fetchedAt: Date, now: Date) -> Date? {
        guard let seconds, seconds != unavailableMTRSeconds, seconds >= 0 else { return nil }
        let date = fetchedAt.addingTimeInterval(TimeInterval(seconds))
        return date >= now ? date : nil
    }

    static func mtrDeparture(seconds: Int?, fetchedAt: Date, now: Date) -> Date? {
        guard let seconds, seconds != unavailableMTRSeconds, seconds >= 0, seconds < 12 * 60 * 60 else { return nil }
        let date = fetchedAt.addingTimeInterval(TimeInterval(seconds))
        return date >= now ? date : nil
    }
}

// MARK: - Shared ETA helpers

private extension OperatorBusDirectory {
    static func cards(
        for stop: OperatorBusStop,
        dates: [String: [Date]],
        remarks: [String: [String]],
        key: (OperatorBusVisit) -> String?
    ) -> [OperatorBusArrival] {
        var shown = Set<String>()
        return stop.visits.compactMap { visit in
            guard let bucket = key(visit) else { return arrival(visit, dates: [], remarks: []) }
            guard shown.insert(bucket).inserted else { return nil }
            return arrival(visit, dates: Array(Set(dates[bucket] ?? [])), remarks: remarks[bucket] ?? [])
        }
    }

    static func arrival(_ visit: OperatorBusVisit, dates: [Date], remarks: [String]) -> OperatorBusArrival {
        var seen = Set<String>()
        let uniqueRemarks = remarks.filter { seen.insert($0).inserted }
        return OperatorBusArrival(
            id: visit.id,
            route: visit.route,
            destination: visit.destination,
            eta: dates.sorted(),
            remark: uniqueRemarks.isEmpty ? nil : uniqueRemarks.joined(separator: " · ")
        )
    }
}

private enum HongKongClock {
    private static let zone = TimeZone(identifier: "Asia/Hong_Kong") ?? TimeZone(secondsFromGMT: 8 * 3600)!

    static func date(fromISO8601 string: String) -> Date? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        fractional.timeZone = zone
        if let date = fractional.date(from: trimmed) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        plain.timeZone = zone
        return plain.date(from: trimmed)
    }
}

private struct LooseString: Decodable {
    let value: String?

    init(from decoder: Decoder) throws {
        let box = try decoder.singleValueContainer()
        if box.decodeNil() {
            value = nil
        } else if let string = try? box.decode(String.self) {
            value = string
        } else if let int = try? box.decode(Int.self) {
            value = String(int)
        } else if let double = try? box.decode(Double.self) {
            value = double.rounded() == double ? String(Int(double)) : String(double)
        } else if let bool = try? box.decode(Bool.self) {
            value = bool ? "1" : "0"
        } else {
            value = nil
        }
    }
}

private struct LooseInt: Decodable {
    let int: Int?

    init(from decoder: Decoder) throws {
        let box = try decoder.singleValueContainer()
        if box.decodeNil() {
            int = nil
        } else if let intValue = try? box.decode(Int.self) {
            int = intValue
        } else if let string = try? box.decode(String.self) {
            int = Int(string.trimmingCharacters(in: .whitespacesAndNewlines))
        } else if let double = try? box.decode(Double.self) {
            int = Int(double)
        } else {
            int = nil
        }
    }
}
