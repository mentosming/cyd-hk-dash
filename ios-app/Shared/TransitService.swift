// Transit ETAs (KMB / Citybus / MTR heavy rail) for the 4-byte Transit TLV
// and the 香港有格 KMB bus map + station board.
// One request per configured card per tick — only the instances the layout
// actually references are fetched.
import Foundation

/// Exact KMB route-at-stop branch key: never infers direction from stop name
/// and keeps bidirectional stops, special service types, and circular-route
/// repeat stop sequences distinct.
struct KMBBranchKey: Hashable, Codable, Equatable {
    let stopId: String
    let route: String
    let dir: String          // "O" or "I"
    let serviceType: String  // "1", "2", ...
    let seq: Int             // stop sequence along route (0 if unknown)

    init(stopId: String, route: String, dir: String, serviceType: String, seq: Int = 0) {
        self.stopId = stopId
        self.route = route.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        self.dir = dir.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let st = serviceType.trimmingCharacters(in: .whitespacesAndNewlines)
        self.serviceType = st.isEmpty ? "1" : st
        self.seq = max(0, seq)
    }

    var canonicalKey: String {
        "\(stopId)|\(route)|\(dir)|\(serviceType)|\(seq)"
    }

    var directionPathSegment: String {
        dir == "I" ? "inbound" : "outbound"
    }

    var transitParams: [String: String] {
        [
            "op": "kmb",
            "stop": stopId,
            "route": route,
            "dir": dir,
            "serviceType": serviceType,
        ]
    }
}

/// One parsed KMB ETA entry with absolute timestamp, scheduled/no-service flags,
/// upstream remark, and upstream data_timestamp.
struct KMBETAItem: Equatable, Codable {
    let etaSeq: Int
    let etaDate: Date?
    let minutes: UInt8
    let isScheduled: Bool
    let isNoService: Bool
    let remarkTc: String
    let dataTimestamp: Date?
}

/// One grouped route branch serving a KMB stop (grouped by stop+route+dir+serviceType+seq).
struct KMBStopBoardRoute: Identifiable, Equatable {
    let branch: KMBBranchKey
    let destTc: String
    let destEn: String
    let etas: [KMBETAItem]
    let dataTimestamp: Date?
    let hadExpiredOnly: Bool

    var id: String { branch.canonicalKey }

    var hasLiveETA: Bool {
        etas.contains { !$0.isScheduled && !$0.isNoService && $0.minutes < DashProtocol.etaNoService }
    }

    var hasScheduledOnly: Bool {
        !hasLiveETA && etas.contains { $0.isScheduled }
    }

    var hasNoServiceOnly: Bool {
        !hasLiveETA && !hasScheduledOnly && etas.contains { $0.isNoService }
    }

    var summaryETAs: TransitService.ETAs {
        var mins: [UInt8] = [DashProtocol.etaNA, DashProtocol.etaNA, DashProtocol.etaNA]
        var dates: [Date?] = [nil, nil, nil]
        var remarks: [String?] = [nil, nil, nil]
        var schedMask: UInt8 = 0
        var i = 0
        for item in etas.prefix(3) {
            mins[i] = item.minutes
            dates[i] = item.etaDate
            remarks[i] = item.remarkTc.isEmpty ? nil : item.remarkTc
            if item.isScheduled { schedMask |= (1 << i) }
            i += 1
        }
        var flags: UInt8 = 0
        if hasScheduledOnly { flags |= 0x01 }
        return TransitService.ETAs(
            minutes: mins,
            flags: flags,
            etaDates: dates,
            scheduledMask: schedMask,
            dataTimestamp: dataTimestamp,
            remarks: remarks)
    }
}

/// Complete parsed response from `/v1/transport/kmb/stop-eta/{stop_id}`.
struct KMBStopBoardSnapshot: Equatable {
    let stopId: String
    let routes: [KMBStopBoardRoute]
    let sourceTimestamp: Date?
    let fetchedAt: Date
}

/// Official route-stop membership for a specific KMB stopId on one (route, dir, serviceType) branch,
/// derived solely from `/v1/transport/kmb/route-stop/{route}/{outbound|inbound}/{serviceType}`.
/// A single ETA row or single stop-board row must NEVER infer `.unique`.
enum KMBStopVisitMembership: Equatable {
    case unique(seq: Int)
    case repeated(seqs: [Int])
    case unknown

    var uniqueSeq: Int? {
        if case .unique(let seq) = self { return seq }
        return nil
    }
}

private final class KMBRouteStopCache {
    static let shared = KMBRouteStopCache()
    private let lock = NSLock()
    private var entries: [String: [(seq: Int, stopId: String)]] = [:]

    func get(_ key: String) -> [(seq: Int, stopId: String)]? {
        lock.lock()
        defer { lock.unlock() }
        return entries[key]
    }

    func set(_ key: String, value: [(seq: Int, stopId: String)]) {
        lock.lock()
        defer { lock.unlock() }
        entries[key] = value
    }
}

final class TransitService {
    /// Rejects genuinely expired ETA samples older than -60s relative to `now`.
    static let expiredETAToleranceSeconds: TimeInterval = -60

    private let dataLoader: (URL) async -> Data?
    private let membershipResolver: (String, String, String, String) async -> KMBStopVisitMembership
    private let cacheDefaults: UserDefaults

    init(
        dataLoader: ((URL) async -> Data?)? = nil,
        membershipResolver: ((String, String, String, String) async -> KMBStopVisitMembership)? = nil,
        cacheDefaults: UserDefaults = AppGroup.defaults
    ) {
        self.dataLoader = dataLoader ?? TransitService.get
        self.membershipResolver = membershipResolver ?? TransitService.resolveKMBStopMembership
        self.cacheDefaults = cacheDefaults
    }

    /// Card params (stored in ScreenLayout.Card.params):
    ///  op: "kmb" | "ctb" | "mtr"
    ///  kmb: stop, route, serviceType (default "1"), dir ("O"/"I")
    ///  ctb: stop, route, dir ("O"/"I")
    ///  mtr: line, sta, dir ("UP"/"DOWN")
    struct ETAs: Equatable, Codable {
        var minutes: [UInt8] = [DashProtocol.etaNA, DashProtocol.etaNA, DashProtocol.etaNA]
        var flags: UInt8 = 0
        /// Optional rich metadata (backward-compatible with existing AppGroup caches).
        var etaDates: [Date?]? = nil
        /// Bitmask (bits 0..2) indicating whether each ETA slot is 原定班次 (scheduled).
        var scheduledMask: UInt8? = nil
        /// Upstream `data_timestamp` when provided by the operator API.
        var dataTimestamp: Date? = nil
        /// Optional upstream remarks (`rmk_tc`) per slot.
        var remarks: [String?]? = nil

        init(minutes: [UInt8] = [DashProtocol.etaNA, DashProtocol.etaNA, DashProtocol.etaNA],
             flags: UInt8 = 0,
             etaDates: [Date?]? = nil,
             scheduledMask: UInt8? = nil,
             dataTimestamp: Date? = nil,
             remarks: [String?]? = nil) {
            self.minutes = minutes
            self.flags = flags
            self.etaDates = etaDates
            self.scheduledMask = scheduledMask
            self.dataTimestamp = dataTimestamp
            self.remarks = remarks
        }

        private enum CodingKeys: String, CodingKey {
            case minutes, flags, etaDates, scheduledMask, dataTimestamp, remarks
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            minutes = try c.decodeIfPresent([UInt8].self, forKey: .minutes)
                ?? [DashProtocol.etaNA, DashProtocol.etaNA, DashProtocol.etaNA]
            flags = try c.decodeIfPresent(UInt8.self, forKey: .flags) ?? 0
            etaDates = try c.decodeIfPresent([Date?].self, forKey: .etaDates)
            scheduledMask = try c.decodeIfPresent(UInt8.self, forKey: .scheduledMask)
            dataTimestamp = try c.decodeIfPresent(Date.self, forKey: .dataTimestamp)
            remarks = try c.decodeIfPresent([String?].self, forKey: .remarks)
        }

        func isScheduled(at index: Int) -> Bool {
            guard index >= 0, index < 3 else { return false }
            if let mask = scheduledMask, (mask & (1 << index)) != 0 { return true }
            return index == 0 && minutes[0] == DashProtocol.etaNA && (flags & 0x01) != 0
        }

        func etaDate(at index: Int) -> Date? {
            guard let etaDates, etaDates.indices.contains(index) else { return nil }
            return etaDates[index]
        }

        func remark(at index: Int) -> String? {
            guard let remarks, remarks.indices.contains(index) else { return nil }
            return remarks[index]
        }
    }

    // MARK: App Group last-good cache (widget fallback when a live fetch fails)

    /// Stable key for a params set (order-independent). Includes `seq` for KMB
    /// when a positive stop sequence is provided so repeated circular visits stay distinct.
    static func key(for params: [String: String], stopSeq: Int? = nil) -> String {
        let base = params.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "&")
        if let stopSeq, stopSeq > 0, params["op"] == "kmb" {
            return "\(base)&seq=\(stopSeq)"
        }
        return base
    }

    private static func readCacheEntry(forKey k: String,
                                       defaults: UserDefaults) -> (etas: ETAs, at: Date)? {
        guard let data = defaults.data(forKey: k),
              let etas = try? JSONDecoder().decode(ETAs.self, from: data),
              let raw = defaults.object(forKey: "\(k)_at") as? NSNumber,
              CFGetTypeID(raw) != CFBooleanGetTypeID() else { return nil }
        let at = raw.doubleValue
        guard at.isFinite, at > 0 else { return nil }
        return (etas, Date(timeIntervalSince1970: at))
    }

    static func cachedETAs(params: [String: String],
                           stopSeq: Int? = nil,
                           allowGenericFallback: Bool = false,
                           defaults: UserDefaults = AppGroup.defaults) -> (etas: ETAs, at: Date)? {
        let primaryKey = "transitEta_\(key(for: params, stopSeq: stopSeq))"
        if let hit = readCacheEntry(forKey: primaryKey, defaults: defaults) {
            return hit
        }
        // Only fall back to the generic (no-seq) cache for seq-bearing KMB lines when
        // the caller explicitly proved canonical single-visit membership. True sequence-less
        // legacy callers (stopSeq == nil) already read the generic key directly via primaryKey.
        if allowGenericFallback, let stopSeq, stopSeq > 0, params["op"] == "kmb" {
            let genericKey = "transitEta_\(key(for: params))"
            return readCacheEntry(forKey: genericKey, defaults: defaults)
        }
        return nil
    }

    static func writeCache(_ etas: ETAs, params: [String: String],
                           stopSeq: Int? = nil,
                           writeGenericAlias: Bool = false,
                           at: Date = Date(),
                           defaults: UserDefaults = AppGroup.defaults) {
        let ts = at.timeIntervalSince1970
        guard ts.isFinite, ts > 0,
              let data = try? JSONEncoder().encode(etas) else { return }
        let primaryKey = "transitEta_\(key(for: params, stopSeq: stopSeq))"
        defaults.set(data, forKey: primaryKey)
        defaults.set(ts, forKey: "\(primaryKey)_at")

        if let stopSeq, stopSeq > 0, params["op"] == "kmb" {
            let genericKey = "transitEta_\(key(for: params))"
            if writeGenericAlias {
                // Only uniquely-proved KMB stops retain a generic alias for true
                // sequence-less legacy callers.
                defaults.set(data, forKey: genericKey)
                defaults.set(ts, forKey: "\(genericKey)_at")
            } else {
                // Repeated circular visit or unknown membership: clear any stale generic
                // key so distinct visits at the same stop never cross-contaminate.
                defaults.removeObject(forKey: genericKey)
                defaults.removeObject(forKey: "\(genericKey)_at")
            }
        }
    }

    // MARK: Official KMB route-stop membership (canonical, cached per branch)

    /// Parses `/v1/transport/kmb/route-stop/{route}/{outbound|inbound}/{serviceType}` JSON
    /// into ordered `(seq, stopId)` pairs.
    static func parseKMBRouteStopPairs(_ data: Data) -> [(seq: Int, stopId: String)] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = root["data"] as? [[String: Any]] else { return [] }
        var out: [(seq: Int, stopId: String)] = []
        out.reserveCapacity(rows.count)
        for row in rows {
            guard let rawStop = row["stop"] as? String else { continue }
            let stopId = rawStop.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !stopId.isEmpty else { continue }
            let seq = parseInt(row["seq"]) ?? (out.count + 1)
            out.append((seq: seq, stopId: stopId))
        }
        return out.sorted { $0.seq < $1.seq }
    }

    /// Classifies how many times `stopId` appears on one official KMB route+dir+serviceType branch.
    static func classifyKMBStopMembership(
        stopId: String,
        routeStopPairs: [(seq: Int, stopId: String)]
    ) -> KMBStopVisitMembership {
        let target = stopId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty, !routeStopPairs.isEmpty else { return .unknown }
        var seen = Set<Int>()
        let matchedSeqs = routeStopPairs
            .filter { $0.stopId == target && $0.seq > 0 }
            .map(\.seq)
            .filter { seen.insert($0).inserted }
        if matchedSeqs.count == 1, let sole = matchedSeqs.first {
            return .unique(seq: sole)
        }
        if matchedSeqs.count > 1 {
            return .repeated(seqs: matchedSeqs)
        }
        return .unknown
    }

    /// Fetches `/v1/transport/kmb/route-stop/{route}/{outbound|inbound}/{serviceType}` with
    /// in-memory session caching of non-empty responses (failures are never cached so retries succeed).
    static func fetchKMBRouteStopPairs(
        route: String,
        dir: String,
        serviceType: String,
        dataLoader: ((URL) async -> Data?)? = nil,
        useCache: Bool = true
    ) async -> [(seq: Int, stopId: String)] {
        let normRoute = route.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let dirSegment = dir.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() == "I"
            ? "inbound" : "outbound"
        let trimmedST = serviceType.trimmingCharacters(in: .whitespacesAndNewlines)
        let st = trimmedST.isEmpty ? "1" : trimmedST
        guard !normRoute.isEmpty else { return [] }

        let cacheKey = "\(normRoute)|\(dirSegment)|\(st)"
        if useCache, let cached = KMBRouteStopCache.shared.get(cacheKey) {
            return cached
        }
        guard let url = URL(string: "https://data.etabus.gov.hk/v1/transport/kmb/route-stop/\(normRoute)/\(dirSegment)/\(st)"),
              let data = await (dataLoader ?? Self.get)(url) else {
            return []
        }
        let pairs = parseKMBRouteStopPairs(data)
        if !pairs.isEmpty && useCache {
            KMBRouteStopCache.shared.set(cacheKey, value: pairs)
        }
        return pairs
    }

    /// Resolves official route-stop membership for one KMB `(stopId, route, dir, serviceType)`.
    static func resolveKMBStopMembership(
        stopId: String,
        route: String,
        dir: String,
        serviceType: String
    ) async -> KMBStopVisitMembership {
        let pairs = await fetchKMBRouteStopPairs(route: route, dir: dir, serviceType: serviceType)
        return classifyKMBStopMembership(stopId: stopId, routeStopPairs: pairs)
    }

    /// Live fetch that also writes the last-good cache on success.
    func fetchAndCache(params: [String: String], stopSeq: Int? = nil, now: Date = Date()) async -> ETAs? {
        guard let result = await fetchWithMeta(params: params, stopSeq: stopSeq, now: now) else { return nil }
        Self.writeCache(
            result.etas,
            params: params,
            stopSeq: stopSeq,
            writeGenericAlias: result.allowGenericAlias,
            at: result.etas.dataTimestamp ?? now,
            defaults: cacheDefaults)
        return result.etas
    }

    func fetch(params: [String: String], stopSeq: Int? = nil, now: Date = Date()) async -> ETAs? {
        await fetchWithMeta(params: params, stopSeq: stopSeq, now: now)?.etas
    }

    private func fetchWithMeta(params: [String: String],
                               stopSeq: Int? = nil,
                               now: Date = Date()) async -> (etas: ETAs, hasRepeatedSeq: Bool, allowGenericAlias: Bool)? {
        switch params["op"] {
        case "kmb":
            guard let stop = params["stop"], let route = params["route"] else { return nil }
            let dir = params["dir"] ?? "O"
            let st = params["serviceType"] ?? "1"
            guard let url = URL(string:
                "https://data.etabus.gov.hk/v1/transport/kmb/eta/\(stop)/\(route)/\(st)")
            else { return nil }
            guard let data = await dataLoader(url) else { return nil }
            let membership: KMBStopVisitMembership
            if let seq = stopSeq, seq > 0 {
                membership = await membershipResolver(stop, route, dir, st)
            } else {
                membership = .unknown
            }
            return Self.parseBusETAResult(
                data,
                dir: dir,
                serviceType: st,
                seq: stopSeq,
                stopMembership: membership,
                now: now)
        case "ctb":
            guard let stop = params["stop"], let route = params["route"] else { return nil }
            guard let url = URL(string:
                "https://rt.data.gov.hk/v2/transport/citybus/eta/CTB/\(stop)/\(route)")
            else { return nil }
            guard let data = await dataLoader(url) else { return nil }
            return Self.parseBusETAResult(data, dir: params["dir"] ?? "O", serviceType: nil, seq: nil, now: now)
        case "mtr":
            guard let line = params["line"], let sta = params["sta"] else { return nil }
            guard let url = URL(string: "https://rt.data.gov.hk/v1/transport/mtr/getSchedule.php"
                + "?line=\(line)&sta=\(sta)") else { return nil }
            guard let data = await dataLoader(url) else { return nil }
            guard let etas = Self.parseMTR(data, line: line, sta: sta,
                                           dir: params["dir"] ?? "UP", now: now) else { return nil }
            return (etas, false, true)
        default:
            return nil
        }
    }

    private static func get(_ url: URL) async -> Data? {
        var req = URLRequest(url: url)
        req.timeoutInterval = 12
        return try? await URLSession.shared.data(for: req).0
    }

    // MARK: ISO8601 & KMB remark helpers

    static func parseISO8601(_ raw: String?) -> Date? {
        guard let raw else { return nil }
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        let standard = ISO8601DateFormatter()
        if let d = standard.date(from: s) { return d }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: s)
    }

    static func isScheduledRemark(rmkTc: String, rmkEn: String) -> Bool {
        rmkTc.contains("原定班次") || rmkTc.contains("原定")
            || rmkEn.localizedCaseInsensitiveContains("scheduled")
    }

    static func isNoServiceRemark(rmkTc: String, rmkEn: String) -> Bool {
        rmkTc.contains("尾班") || rmkTc.contains("最後") || rmkTc.contains("服務已完結")
            || rmkEn.localizedCaseInsensitiveContains("last bus")
    }

    private static func parseInt(_ raw: Any?) -> Int? {
        if let i = raw as? Int { return i }
        if let s = raw as? String { return Int(s.trimmingCharacters(in: .whitespacesAndNewlines)) }
        if let n = raw as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() { return n.intValue }
        return nil
    }

    private static func parseServiceType(_ raw: Any?) -> String {
        if let s = raw as? String {
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "1" : trimmed
        }
        if let i = raw as? Int { return String(i) }
        if let n = raw as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() { return n.stringValue }
        return "1"
    }

    /// One route serving a stop, with its next ETAs (used by ESP32 站頭模式).
    struct StopRoute { let route: String; let destTc: String; let minutes: [UInt8]; let flags: UInt8 }

    /// Fetch and parse `/v1/transport/kmb/stop-eta/{stop_id}` with full branch grouping
    /// (stopId + route + dir + serviceType + seq), absolute ETA retention, expired-sample
    /// rejection, scheduled-bus distinction, and honest upstream `data_timestamp`.
    static func fetchKMBStopBoard(stopId: String, now: Date = Date()) async -> KMBStopBoardSnapshot? {
        guard !stopId.isEmpty,
              let url = URL(string: "https://data.etabus.gov.hk/v1/transport/kmb/stop-eta/\(stopId)"),
              let data = await get(url) else { return nil }
        return parseKMBStopBoard(data, stopId: stopId, now: now)
    }

    static func parseKMBStopBoard(_ data: Data, stopId: String, now: Date) -> KMBStopBoardSnapshot? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = root["data"] as? [[String: Any]] else { return nil }

        let generatedTimestamp = parseISO8601(root["generated_timestamp"] as? String)

        struct GroupAcc {
            var destTc: String = ""
            var destEn: String = ""
            var items: [KMBETAItem] = []
            var oldestDataTimestamp: Date? = nil
            var sawExpired: Bool = false
        }

        var groups: [KMBBranchKey: GroupAcc] = [:]
        var overallOldestTimestamp: Date? = nil

        for row in rows {
            guard let rawRoute = row["route"] as? String else { continue }
            let route = rawRoute.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            guard !route.isEmpty else { continue }
            let dir = ((row["dir"] as? String) ?? "O").trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            let st = parseServiceType(row["service_type"])
            let seq = parseInt(row["seq"]) ?? 0
            let key = KMBBranchKey(stopId: stopId, route: route, dir: dir, serviceType: st, seq: seq)

            var acc = groups[key] ?? GroupAcc()
            if let dtc = row["dest_tc"] as? String, !dtc.isEmpty { acc.destTc = dtc }
            if let den = row["dest_en"] as? String, !den.isEmpty { acc.destEn = den }

            let etaSeq = parseInt(row["eta_seq"]) ?? (acc.items.count + 1)
            let rmkTc = ((row["rmk_tc"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let rmkEn = ((row["rmk_en"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let rowTs = parseISO8601(row["data_timestamp"] as? String)
            if let rowTs {
                acc.oldestDataTimestamp = acc.oldestDataTimestamp.map { min($0, rowTs) } ?? rowTs
                overallOldestTimestamp = overallOldestTimestamp.map { min($0, rowTs) } ?? rowTs
            }

            let scheduled = isScheduledRemark(rmkTc: rmkTc, rmkEn: rmkEn)
            let noService = isNoServiceRemark(rmkTc: rmkTc, rmkEn: rmkEn)

            if let etaStr = row["eta"] as? String, !etaStr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                guard let etaDate = parseISO8601(etaStr) else {
                    groups[key] = acc
                    continue
                }
                let delta = etaDate.timeIntervalSince(now)
                if delta < expiredETAToleranceSeconds {
                    // Genuinely expired sample — reject for UI.
                    acc.sawExpired = true
                    groups[key] = acc
                    continue
                }
                let mins: UInt8
                if delta <= 0 {
                    mins = DashProtocol.etaArriving
                } else {
                    let rounded = Int((delta / 60).rounded(.up))
                    mins = rounded <= 0 ? DashProtocol.etaArriving : UInt8(clamping: min(rounded, 250))
                }
                acc.items.append(KMBETAItem(
                    etaSeq: etaSeq,
                    etaDate: etaDate,
                    minutes: mins,
                    isScheduled: scheduled,
                    isNoService: false,
                    remarkTc: rmkTc,
                    dataTimestamp: rowTs))
            } else {
                // Null or empty ETA: distinguish last bus / scheduled / remark-only / no-data.
                if noService {
                    acc.items.append(KMBETAItem(
                        etaSeq: etaSeq,
                        etaDate: nil,
                        minutes: DashProtocol.etaNoService,
                        isScheduled: false,
                        isNoService: true,
                        remarkTc: rmkTc,
                        dataTimestamp: rowTs))
                } else if scheduled {
                    acc.items.append(KMBETAItem(
                        etaSeq: etaSeq,
                        etaDate: nil,
                        minutes: DashProtocol.etaNA,
                        isScheduled: true,
                        isNoService: false,
                        remarkTc: rmkTc.isEmpty ? "原定班次" : rmkTc,
                        dataTimestamp: rowTs))
                } else if !rmkTc.isEmpty {
                    acc.items.append(KMBETAItem(
                        etaSeq: etaSeq,
                        etaDate: nil,
                        minutes: DashProtocol.etaNA,
                        isScheduled: false,
                        isNoService: false,
                        remarkTc: rmkTc,
                        dataTimestamp: rowTs))
                }
            }
            groups[key] = acc
        }

        var routes: [KMBStopBoardRoute] = []
        for (key, acc) in groups {
            let sortedItems = acc.items.sorted { a, b in
                if a.etaSeq != b.etaSeq { return a.etaSeq < b.etaSeq }
                return (a.etaDate ?? .distantFuture) < (b.etaDate ?? .distantFuture)
            }
            let capped = Array(sortedItems.prefix(3))
            routes.append(KMBStopBoardRoute(
                branch: key,
                destTc: acc.destTc,
                destEn: acc.destEn,
                etas: capped,
                dataTimestamp: acc.oldestDataTimestamp ?? generatedTimestamp,
                hadExpiredOnly: capped.isEmpty && acc.sawExpired))
        }

        func sortRank(_ r: KMBStopBoardRoute) -> (Int, Int, String, String, String, Int) {
            if let first = r.etas.first(where: { $0.minutes < DashProtocol.etaNoService }) {
                let m = first.minutes == DashProtocol.etaArriving ? 0 : Int(first.minutes)
                return (first.isScheduled ? 1 : 0, m, r.branch.route, r.branch.dir, r.branch.serviceType, r.branch.seq)
            }
            return (2, 999, r.branch.route, r.branch.dir, r.branch.serviceType, r.branch.seq)
        }

        routes.sort { a, b in
            let ra = sortRank(a), rb = sortRank(b)
            if ra.0 != rb.0 { return ra.0 < rb.0 }
            if ra.1 != rb.1 { return ra.1 < rb.1 }
            let cmp = ra.2.localizedStandardCompare(rb.2)
            if cmp != .orderedSame { return cmp == .orderedAscending }
            if ra.3 != rb.3 { return ra.3 < rb.3 }
            if ra.4 != rb.4 { return ra.4 < rb.4 }
            return ra.5 < rb.5
        }

        return KMBStopBoardSnapshot(
            stopId: stopId,
            routes: routes,
            sourceTimestamp: overallOldestTimestamp ?? generatedTimestamp,
            fetchedAt: now)
    }

    /// All routes at a KMB stop (stop-eta API), each with its next 3 ETAs,
    /// soonest-arriving route first. Powers the ESP32 "站頭模式" bus board.
    static func kmbStopETAs(stopId: String, now: Date = Date()) async -> [StopRoute] {
        guard let board = await fetchKMBStopBoard(stopId: stopId, now: now) else { return [] }
        return board.routes.map { r in
            let etas = r.summaryETAs
            return StopRoute(route: r.branch.route, destTc: r.destTc,
                             minutes: etas.minutes, flags: etas.flags)
        }
    }

    /// KMB & CTB share the shape: {"data":[{dir:"O"|"I", eta: ISO8601?|null,
    /// rmk_tc, data_timestamp, ...}]}. Rejects genuinely expired samples (< -60s),
    /// retains absolute etaDates + upstream data_timestamp, and marks 原定班次.
    /// When `seq` is provided (> 0), matches exact `seq` first; renumbering recovery
    /// requires official `.unique(seq:)` membership proven by `/route-stop/` — a single
    /// ETA seq never infers uniqueness. Returns `nil` when the exact visit is absent on
    /// repeated or unknown-membership routes so last-good sequence cache is preserved.
    static func parseBusETA(_ data: Data,
                            dir: String,
                            serviceType: String? = nil,
                            seq: Int? = nil,
                            stopMembership: KMBStopVisitMembership = .unknown,
                            now: Date) -> ETAs? {
        parseBusETAResult(
            data,
            dir: dir,
            serviceType: serviceType,
            seq: seq,
            stopMembership: stopMembership,
            now: now)?.etas
    }

    static func parseBusETAResult(_ data: Data,
                                  dir: String,
                                  serviceType: String? = nil,
                                  seq: Int? = nil,
                                  stopMembership: KMBStopVisitMembership = .unknown,
                                  now: Date) -> (etas: ETAs, hasRepeatedSeq: Bool, allowGenericAlias: Bool)? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = root["data"] as? [[String: Any]] else { return nil }
        let wantDir = dir.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let wantST: String? = {
            guard let raw = serviceType?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !raw.isEmpty else { return nil }
            return raw
        }()
        let generatedTs = parseISO8601(root["generated_timestamp"] as? String)

        let contextRows = rows.filter { row in
            guard ((row["dir"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()) == wantDir else {
                return false
            }
            if let wantST, row["service_type"] != nil {
                return parseServiceType(row["service_type"]) == wantST
            }
            return true
        }

        let distinctSeqs = Set(contextRows.compactMap { parseInt($0["seq"]) }.filter { $0 > 0 })
        let isRepeatedByCatalog: Bool
        if case .repeated = stopMembership {
            isRepeatedByCatalog = true
        } else {
            isRepeatedByCatalog = false
        }
        let hasRepeatedSeq = distinctSeqs.count > 1 || isRepeatedByCatalog
        let isProvenUnique: Bool
        if case .unique = stopMembership, !hasRepeatedSeq {
            isProvenUnique = true
        } else {
            isProvenUnique = false
        }

        let targetRows: [[String: Any]]
        if let wantSeq = seq, wantSeq > 0 {
            let exactRows = contextRows.filter { parseInt($0["seq"]) == wantSeq }
            if !exactRows.isEmpty {
                targetRows = exactRows
            } else if case .unique(let canonicalSeq) = stopMembership, !hasRepeatedSeq {
                let canonicalRows = contextRows.filter { parseInt($0["seq"]) == canonicalSeq }
                if !canonicalRows.isEmpty {
                    targetRows = canonicalRows
                } else if contextRows.isEmpty {
                    // Proven unique stop on this branch with genuinely no ETA rows right now:
                    // safe to surface genuine empty / non-service status.
                    targetRows = []
                } else {
                    // ETA feed carries a sequence that disagrees with official route-stop:
                    // never overwrite last-good cache.
                    return nil
                }
            } else {
                // Repeated circular visit or directory lookup unavailable — stick to exact
                // saved sequence, never infer uniqueness from a single ETA row, and never
                // overwrite last-good cache from another visit.
                return nil
            }
        } else {
            targetRows = contextRows
        }

        var out = ETAs()
        var dates: [Date?] = [nil, nil, nil]
        var remarks: [String?] = [nil, nil, nil]
        var schedMask: UInt8 = 0
        var oldestTs: Date? = nil
        var idx = 0
        var sawScheduled = false
        var sawNoService = false
        var anyDate = false
        var anyRemark = false

        for row in targetRows {
            if let rowTs = parseISO8601(row["data_timestamp"] as? String) {
                oldestTs = oldestTs.map { min($0, rowTs) } ?? rowTs
            }
            guard idx < 3 else { continue }

            let rmkTc = ((row["rmk_tc"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let rmkEn = ((row["rmk_en"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let scheduled = isScheduledRemark(rmkTc: rmkTc, rmkEn: rmkEn)
            let noService = isNoServiceRemark(rmkTc: rmkTc, rmkEn: rmkEn)

            if let etaStr = row["eta"] as? String, !etaStr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                guard let etaDate = parseISO8601(etaStr) else { continue }
                let delta = etaDate.timeIntervalSince(now)
                if delta < expiredETAToleranceSeconds {
                    continue
                }
                let mins = Int((delta / 60).rounded(.up))
                out.minutes[idx] = mins <= 0 ? DashProtocol.etaArriving
                                             : UInt8(clamping: min(mins, 250))
                dates[idx] = etaDate
                anyDate = true
                if scheduled {
                    schedMask |= (1 << idx)
                    sawScheduled = true
                }
                if !rmkTc.isEmpty {
                    remarks[idx] = rmkTc
                    anyRemark = true
                }
                idx += 1
            } else {
                if noService {
                    sawNoService = true
                } else {
                    sawScheduled = true
                }
            }
        }

        if idx == 0 {
            if sawNoService {
                out.minutes[0] = DashProtocol.etaNoService
            } else if sawScheduled {
                out.flags |= 0x01  // timetable only
            }
        } else if schedMask != 0 {
            // If every populated slot is scheduled, set timetable flag as well.
            let fullMask: UInt8 = UInt8((1 << idx) - 1)
            if (schedMask & fullMask) == fullMask {
                out.flags |= 0x01
            }
        }

        if anyDate { out.etaDates = dates }
        if schedMask != 0 { out.scheduledMask = schedMask }
        if anyRemark { out.remarks = remarks }
        out.dataTimestamp = oldestTs ?? generatedTs
        let allowGenericAlias: Bool
        if let wantSeq = seq, wantSeq > 0 {
            allowGenericAlias = isProvenUnique
        } else {
            allowGenericAlias = !hasRepeatedSeq
        }
        return (out, hasRepeatedSeq, allowGenericAlias)
    }

    /// MTR: {"status":1,"data":{"LINE-STA":{"UP":[{"time":"yyyy-MM-dd HH:mm:ss"}],
    /// "DOWN":[...]}},"isdelay":"N"}
    static func parseMTR(_ data: Data, line: String, sta: String, dir: String,
                         now: Date) -> ETAs? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (root["status"] as? Int) != 0,
              let payload = root["data"] as? [String: Any],
              let station = payload["\(line)-\(sta)"] as? [String: Any],
              let trains = station[dir] as? [[String: Any]] else { return nil }
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd HH:mm:ss"
        df.timeZone = TimeZone(identifier: "Asia/Hong_Kong")
        var out = ETAs()
        var idx = 0
        for train in trains {
            guard idx < 3, let timeStr = train["time"] as? String,
                  let t = df.date(from: timeStr) else { continue }
            let mins = Int((t.timeIntervalSince(now) / 60).rounded(.up))
            out.minutes[idx] = mins <= 0 ? DashProtocol.etaArriving
                                         : UInt8(clamping: min(mins, 250))
            idx += 1
        }
        if (root["isdelay"] as? String) == "Y" { out.flags |= 0x04 }
        return out
    }
}
