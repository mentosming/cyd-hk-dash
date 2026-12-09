// Catalogs for the transit card picker. MTR heavy-rail lines/stations are
// baked (stable for years); KMB/CTB stops are fetched on demand per route —
// never the whole network.
import Foundation

enum TransitCatalog {
    // MARK: MTR (nexttrain API codes)

    struct MTRStation: Identifiable {
        let code: String
        let name: String
        var id: String { code }
    }

    struct MTRLine: Identifiable {
        let code: String
        let name: String
        let upDest: String    // terminus shown for dir=UP
        let downDest: String  // terminus shown for dir=DOWN
        let stations: [MTRStation]
        var id: String { code }
    }

    static let mtrLines: [MTRLine] = [
        MTRLine(code: "TKL", name: "將軍澳綫", upDest: "寶琳/康城", downDest: "北角",
                stations: st([("NOP", "北角"), ("QUB", "鰂魚涌"), ("YAT", "油塘"),
                              ("TIK", "調景嶺"), ("TKO", "將軍澳"), ("LHP", "康城"),
                              ("HAH", "坑口"), ("POA", "寶琳")])),
        MTRLine(code: "TML", name: "屯馬綫", upDest: "屯門", downDest: "烏溪沙",
                stations: st([("WKS", "烏溪沙"), ("MOS", "馬鞍山"), ("HEO", "恆安"),
                              ("TSH", "大水坑"), ("SHM", "石門"), ("CIO", "第一城"),
                              ("STW", "沙田圍"), ("CKT", "車公廟"), ("TAW", "大圍"),
                              ("HIK", "顯徑"), ("DIH", "鑽石山"), ("KAT", "啟德"),
                              ("SUW", "宋皇臺"), ("TKW", "土瓜灣"), ("HOM", "何文田"),
                              ("HUH", "紅磡"), ("ETS", "尖東"), ("AUS", "柯士甸"),
                              ("NAC", "南昌"), ("MEF", "美孚"), ("TWW", "荃灣西"),
                              ("KSR", "錦上路"), ("YUL", "元朗"), ("LOP", "朗屏"),
                              ("TIS", "天水圍"), ("SIH", "兆康"), ("TUM", "屯門")])),
        MTRLine(code: "EAL", name: "東鐵綫", upDest: "羅湖/落馬洲", downDest: "金鐘",
                stations: st([("ADM", "金鐘"), ("EXC", "會展"), ("HUH", "紅磡"),
                              ("MKK", "旺角東"), ("KOT", "九龍塘"), ("TAW", "大圍"),
                              ("SHT", "沙田"), ("FOT", "火炭"), ("RAC", "馬場"),
                              ("UNI", "大學"), ("TAP", "大埔墟"), ("TWO", "太和"),
                              ("FAN", "粉嶺"), ("SHS", "上水"), ("LOW", "羅湖"),
                              ("LMC", "落馬洲")])),
        MTRLine(code: "ISL", name: "港島綫", upDest: "柴灣", downDest: "堅尼地城",
                stations: st([("KET", "堅尼地城"), ("HKU", "香港大學"), ("SYP", "西營盤"),
                              ("SHW", "上環"), ("CEN", "中環"), ("ADM", "金鐘"),
                              ("WAC", "灣仔"), ("CAB", "銅鑼灣"), ("TIH", "天后"),
                              ("FOH", "炮台山"), ("NOP", "北角"), ("QUB", "鰂魚涌"),
                              ("TAK", "太古"), ("SWH", "西灣河"), ("SKW", "筲箕灣"),
                              ("HFC", "杏花邨"), ("CHW", "柴灣")])),
        MTRLine(code: "TWL", name: "荃灣綫", upDest: "荃灣", downDest: "中環",
                stations: st([("CEN", "中環"), ("ADM", "金鐘"), ("TST", "尖沙咀"),
                              ("JOR", "佐敦"), ("YMT", "油麻地"), ("MOK", "旺角"),
                              ("PRE", "太子"), ("SSP", "深水埗"), ("CSW", "長沙灣"),
                              ("LCK", "茘枝角"), ("MEF", "美孚"), ("LAK", "茘景"),
                              ("KWF", "葵芳"), ("KWH", "葵興"), ("TWH", "大窩口"),
                              ("TSW", "荃灣")])),
        MTRLine(code: "KTL", name: "觀塘綫", upDest: "調景嶺", downDest: "黃埔",
                stations: st([("WHA", "黃埔"), ("HOM", "何文田"), ("YMT", "油麻地"),
                              ("MOK", "旺角"), ("PRE", "太子"), ("SKM", "石硤尾"),
                              ("KOT", "九龍塘"), ("LOF", "樂富"), ("WTS", "黃大仙"),
                              ("DIH", "鑽石山"), ("CHH", "彩虹"), ("KOB", "九龍灣"),
                              ("NTK", "牛頭角"), ("KWT", "觀塘"), ("LAT", "藍田"),
                              ("YAT", "油塘"), ("TIK", "調景嶺")])),
        MTRLine(code: "TCL", name: "東涌綫", upDest: "東涌", downDest: "香港",
                stations: st([("HOK", "香港"), ("KOW", "九龍"), ("OLY", "奧運"),
                              ("NAC", "南昌"), ("LAK", "茘景"), ("TSY", "青衣"),
                              ("SUN", "欣澳"), ("TUC", "東涌")])),
        MTRLine(code: "AEL", name: "機場快綫", upDest: "博覽館", downDest: "香港",
                stations: st([("HOK", "香港"), ("KOW", "九龍"), ("TSY", "青衣"),
                              ("AIR", "機場"), ("AWE", "博覽館")])),
        MTRLine(code: "SIL", name: "南港島綫", upDest: "海怡半島", downDest: "金鐘",
                stations: st([("ADM", "金鐘"), ("OCP", "海洋公園"), ("WCH", "黃竹坑"),
                              ("LET", "利東"), ("SOH", "海怡半島")])),
    ]

    private static func st(_ pairs: [(String, String)]) -> [MTRStation] {
        pairs.map { MTRStation(code: $0.0, name: $0.1) }
    }

    // MARK: bus routes (full directory, fetched once per operator per session)

    struct BusRoute: Identifiable {
        let route: String
        let origTC: String
        let destTC: String
        let serviceType: String   // kmb only ("1" = main service)
        var id: String { route }
    }

    private static var routeCache: [String: [BusRoute]] = [:]
    private static var kmbVariantCache: [KMBRouteVariant]?

    /// Full KMB route variant preserving direction (`O`/`I`) and `serviceType`
    /// so bus search can inspect outbound, inbound, and special departures.
    struct KMBRouteVariant: Identifiable, Equatable {
        let route: String
        let bound: String        // "O" or "I"
        let serviceType: String  // "1", "2", ...
        let origTC: String
        let destTC: String
        var id: String { "\(route)|\(bound)|\(serviceType)" }
    }

    /// One stop from `/v1/transport/kmb/stop` (lat/long arrive as strings).
    struct KMBStop: Identifiable, Codable, Equatable {
        let id: String        // exact 16-char KMB stop id
        let nameTc: String
        let nameEn: String
        let nameSc: String
        let lat: Double
        let long: Double

        /// Short stable identifier suffix to help disambiguate same-name stop pairs.
        var shortCode: String { String(id.suffix(6)) }
    }

    /// One ordered stop along a KMB route from `/route-stop/{route}/{outbound|inbound}/{serviceType}`.
    struct KMBRouteStop: Identifiable, Equatable {
        let seq: Int
        let stopId: String
        let stop: KMBStop?

        var id: String { "\(seq)-\(stopId)" }
        var displayName: String { stop?.nameTc ?? stopId }
    }

    /// Parses `/v1/transport/kmb/stop` JSON. Preserves every distinct `stop` ID
    /// (including same-name pairs on opposite sides of a road) and parses string
    /// `lat`/`long` values while rejecting invalid coordinates.
    static func parseKMBStops(_ data: Data) -> [KMBStop] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = root["data"] as? [[String: Any]] else { return [] }
        var seen = Set<String>()
        var out: [KMBStop] = []
        out.reserveCapacity(rows.count)
        for row in rows {
            guard let rawId = row["stop"] as? String else { continue }
            let id = rawId.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty, !seen.contains(id) else { continue }
            guard let lat = parseCoord(row["lat"]), let lng = parseCoord(row["long"]),
                  lat >= 22.0, lat <= 22.65, lng >= 113.8, lng <= 114.55 else { continue }
            let nameTc = ((row["name_tc"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let nameEn = ((row["name_en"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let nameSc = ((row["name_sc"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            seen.insert(id)
            out.append(KMBStop(
                id: id,
                nameTc: nameTc.isEmpty ? (nameEn.isEmpty ? id : nameEn) : nameTc,
                nameEn: nameEn,
                nameSc: nameSc,
                lat: lat,
                long: lng))
        }
        return out
    }

    private static func parseCoord(_ raw: Any?) -> Double? {
        if let s = raw as? String, let v = Double(s.trimmingCharacters(in: .whitespacesAndNewlines)), v.isFinite {
            return v
        }
        if let n = raw as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() {
            let v = n.doubleValue
            return v.isFinite ? v : nil
        }
        return nil
    }

    /// Parses `/v1/transport/kmb/route-stop/{route}/{outbound|inbound}/{serviceType}`
    /// and resolves stop metadata from the cached KMB stop dictionary (zero extra network calls).
    static func parseKMBRouteStops(_ data: Data, stopsById: [String: KMBStop]) -> [KMBRouteStop] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = root["data"] as? [[String: Any]] else { return [] }
        var out: [KMBRouteStop] = []
        out.reserveCapacity(rows.count)
        for row in rows {
            guard let rawStop = row["stop"] as? String else { continue }
            let stopId = rawStop.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !stopId.isEmpty else { continue }
            let seq: Int
            if let i = row["seq"] as? Int { seq = i }
            else if let s = row["seq"] as? String, let i = Int(s) { seq = i }
            else { seq = out.count + 1 }
            out.append(KMBRouteStop(seq: seq, stopId: stopId, stop: stopsById[stopId]))
        }
        return out.sorted { $0.seq < $1.seq }
    }

    /// Ordered stops for an exact KMB route+direction+serviceType branch (session-cached
    /// via `TransitService.fetchKMBRouteStopPairs` so repeated lookups avoid duplicate calls).
    static func kmbRouteStops(
        route: String,
        dir: String,
        serviceType: String,
        stopsById: [String: KMBStop] = [:]
    ) async -> [KMBRouteStop] {
        let pairs = await TransitService.fetchKMBRouteStopPairs(
            route: route,
            dir: dir,
            serviceType: serviceType)
        return pairs.map { KMBRouteStop(seq: $0.seq, stopId: $0.stopId, stop: stopsById[$0.stopId]) }
    }

    /// Classifies how many times `stopId` appears in an already-parsed official route-stop list.
    static func kmbStopVisitMembership(
        stopId: String,
        in routeStops: [KMBRouteStop]
    ) -> KMBStopVisitMembership {
        TransitService.classifyKMBStopMembership(
            stopId: stopId,
            routeStopPairs: routeStops.map { (seq: $0.seq, stopId: $0.stopId) })
    }

    /// Official stop membership for one KMB `(stopId, route, dir, serviceType)` branch
    /// via `kmbRouteStops(route:dir:serviceType:)`.
    static func kmbStopVisitMembership(
        stopId: String,
        route: String,
        dir: String,
        serviceType: String
    ) async -> KMBStopVisitMembership {
        let routeStops = await kmbRouteStops(
            route: route,
            dir: dir,
            serviceType: serviceType)
        return kmbStopVisitMembership(stopId: stopId, in: routeStops)
    }

    /// All KMB route+bound+serviceType variants (cached per session).
    static func kmbRouteVariants() async -> [KMBRouteVariant] {
        if let cached = kmbVariantCache { return cached }
        guard let d = await get("https://data.etabus.gov.hk/v1/transport/kmb/route/"),
              let root = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let rows = root["data"] as? [[String: Any]] else { return [] }
        var out: [KMBRouteVariant] = []
        out.reserveCapacity(rows.count)
        var seen = Set<String>()
        for row in rows {
            guard let route = (row["route"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
                  !route.isEmpty,
                  let orig = row["orig_tc"] as? String,
                  let dest = row["dest_tc"] as? String else { continue }
            let bound = ((row["bound"] as? String) ?? "O").uppercased()
            let st: String
            if let s = row["service_type"] as? String, !s.isEmpty { st = s }
            else if let i = row["service_type"] as? Int { st = String(i) }
            else { st = "1" }
            let v = KMBRouteVariant(route: route, bound: bound, serviceType: st,
                                    origTC: orig, destTC: dest)
            if seen.insert(v.id).inserted {
                out.append(v)
            }
        }
        out.sort { a, b in
            let cmp = a.route.localizedStandardCompare(b.route)
            if cmp != .orderedSame { return cmp == .orderedAscending }
            if a.serviceType != b.serviceType { return a.serviceType < b.serviceType }
            return a.bound > b.bound  // O before I
        }
        if !out.isEmpty { kmbVariantCache = out }
        return out
    }

    /// Whole route directory for the picker (KMB ~1300 routes, CTB ~400).
    /// KMB lists one row per route+bound+service_type — deduped to one row
    /// per route (outbound, main service preferred) for orig→dest display.
    static func busRoutes(op: String) async -> [BusRoute] {
        if let cached = routeCache[op] { return cached }
        var out: [BusRoute] = []
        if op == "kmb" {
            guard let d = await get("https://data.etabus.gov.hk/v1/transport/kmb/route/"),
                  let root = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                  let rows = root["data"] as? [[String: Any]] else { return [] }
            var byRoute: [String: BusRoute] = [:]
            for row in rows {
                guard let route = row["route"] as? String,
                      let orig = row["orig_tc"] as? String,
                      let dest = row["dest_tc"] as? String else { continue }
                let bound = (row["bound"] as? String) ?? "O"
                let st = (row["service_type"] as? String) ?? "1"
                let candidate = BusRoute(route: route, origTC: orig, destTC: dest,
                                         serviceType: st)
                if let existing = byRoute[route] {
                    // prefer outbound + main service_type
                    if !(existing.serviceType == "1") && st == "1" && bound == "O" {
                        byRoute[route] = candidate
                    }
                } else if bound == "O" || byRoute[route] == nil {
                    byRoute[route] = candidate
                }
            }
            out = byRoute.values.sorted { $0.route.localizedStandardCompare($1.route) == .orderedAscending }
        } else {
            guard let d = await get("https://rt.data.gov.hk/v2/transport/citybus/route/CTB"),
                  let root = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                  let rows = root["data"] as? [[String: Any]] else { return [] }
            for row in rows {
                guard let route = row["route"] as? String,
                      let orig = row["orig_tc"] as? String,
                      let dest = row["dest_tc"] as? String else { continue }
                out.append(BusRoute(route: route, origTC: orig, destTC: dest, serviceType: "1"))
            }
            out.sort { $0.route.localizedStandardCompare($1.route) == .orderedAscending }
        }
        if !out.isEmpty { routeCache[op] = out }
        return out
    }

    // MARK: bus stops (lazy, per route)

    struct BusStop: Identifiable {
        let id: String     // stop id used in the ETA URL
        let name: String   // TC name
        let seq: Int
    }

    /// KMB: route-stop list + per-stop names (two-step, fetched on demand).
    static func kmbStops(route: String, direction: String) async -> [BusStop] {
        let dir = direction == "I" ? "inbound" : "outbound"
        guard let listData = await get("https://data.etabus.gov.hk/v1/transport/kmb/"
            + "route-stop/\(route)/\(dir)/1"),
            let root = try? JSONSerialization.jsonObject(with: listData) as? [String: Any],
            let rows = root["data"] as? [[String: Any]] else { return [] }
        var out: [BusStop] = []
        for row in rows {
            guard let stopID = row["stop"] as? String,
                  let seqStr = row["seq"] as? String ?? (row["seq"] as? Int).map(String.init)
            else { continue }
            // Per-stop name lookup (small responses, sequential is fine for ≤80 stops)
            var name = stopID
            if let d = await get("https://data.etabus.gov.hk/v1/transport/kmb/stop/\(stopID)"),
               let r = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
               let n = (r["data"] as? [String: Any])?["name_tc"] as? String {
                name = n
            }
            out.append(BusStop(id: stopID, name: name, seq: Int(seqStr) ?? 0))
        }
        return out.sorted { $0.seq < $1.seq }
    }

    /// Citybus: route-stop (ids) + per-stop names.
    static func ctbStops(route: String, direction: String) async -> [BusStop] {
        let dir = direction == "I" ? "inbound" : "outbound"
        guard let listData = await get("https://rt.data.gov.hk/v2/transport/citybus/"
            + "route-stop/CTB/\(route)/\(dir)"),
            let root = try? JSONSerialization.jsonObject(with: listData) as? [String: Any],
            let rows = root["data"] as? [[String: Any]] else { return [] }
        var out: [BusStop] = []
        for row in rows {
            guard let stopID = row["stop"] as? String else { continue }
            let seq = (row["seq"] as? Int) ?? Int((row["seq"] as? String) ?? "") ?? 0
            var name = stopID
            if let d = await get("https://rt.data.gov.hk/v2/transport/citybus/stop/\(stopID)"),
               let r = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
               let n = (r["data"] as? [String: Any])?["name_tc"] as? String {
                name = n
            }
            out.append(BusStop(id: stopID, name: name, seq: seq))
        }
        return out.sorted { $0.seq < $1.seq }
    }

    /// Destination (dest_tc) of a bus route+direction, for the board label.
    static func busDest(op: String, route: String, direction: String) async -> String {
        if op == "kmb" {
            let dir = direction == "I" ? "inbound" : "outbound"
            if let d = await get("https://data.etabus.gov.hk/v1/transport/kmb/"
                + "route/\(route)/\(dir)/1"),
               let r = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
               let dest = (r["data"] as? [String: Any])?["dest_tc"] as? String {
                return dest
            }
        } else {
            if let d = await get("https://rt.data.gov.hk/v2/transport/citybus/"
                + "route/CTB/\(route)"),
               let r = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
               let data = r["data"] as? [String: Any] {
                // CTB route info is direction-agnostic: outbound → dest,
                // inbound → orig
                let key = direction == "I" ? "orig_tc" : "dest_tc"
                if let dest = data[key] as? String { return dest }
            }
        }
        return ""
    }

    /// Board label "ROUTE往DEST", fitted to the 8-char CardLabels cap —
    /// parenthetical suffixes (循環線) are dropped first if it runs long.
    static func busLabel(route: String, dest: String) -> String {
        var d = dest.replacingOccurrences(of: " ", with: "")
        guard !d.isEmpty else { return route }
        var label = route + "往" + d
        if label.count > 8, let idx = d.firstIndex(where: { $0 == "(" || $0 == "（" }) {
            d = String(d[..<idx])
            label = route + "往" + d
        }
        return String(label.prefix(8))
    }

    private static func get(_ urlString: String) async -> Data? {
        guard let url = URL(string: urlString) else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 12
        return try? await URLSession.shared.data(for: req).0
    }
}
