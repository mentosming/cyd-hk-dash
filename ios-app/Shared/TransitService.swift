// Transit ETAs (KMB / Citybus / MTR heavy rail) for the 4-byte Transit TLV.
// One request per configured card per tick — only the instances the layout
// actually references are fetched.
import Foundation

final class TransitService {
    /// Card params (stored in ScreenLayout.Card.params):
    ///  op: "kmb" | "ctb" | "mtr"
    ///  kmb: stop, route, serviceType (default "1"), dir ("O"/"I")
    ///  ctb: stop, route, dir ("O"/"I")
    ///  mtr: line, sta, dir ("UP"/"DOWN")
    struct ETAs: Equatable, Codable {
        var minutes: [UInt8] = [DashProtocol.etaNA, DashProtocol.etaNA, DashProtocol.etaNA]
        var flags: UInt8 = 0
    }

    // MARK: App Group last-good cache (widget fallback when a live fetch fails)

    /// Stable key for a params set (order-independent).
    static func key(for params: [String: String]) -> String {
        params.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "&")
    }

    static func cachedETAs(params: [String: String],
                           defaults: UserDefaults = AppGroup.defaults) -> (etas: ETAs, at: Date)? {
        let k = "transitEta_\(key(for: params))"
        guard let data = defaults.data(forKey: k),
              let etas = try? JSONDecoder().decode(ETAs.self, from: data),
              let raw = defaults.object(forKey: "\(k)_at") as? NSNumber,
              CFGetTypeID(raw) != CFBooleanGetTypeID() else { return nil }
        let at = raw.doubleValue
        guard at.isFinite, at > 0 else { return nil }
        return (etas, Date(timeIntervalSince1970: at))
    }

    static func writeCache(_ etas: ETAs, params: [String: String],
                           at: Date = Date(),
                           defaults: UserDefaults = AppGroup.defaults) {
        let k = "transitEta_\(key(for: params))"
        let ts = at.timeIntervalSince1970
        guard ts.isFinite, ts > 0,
              let data = try? JSONEncoder().encode(etas) else { return }
        defaults.set(data, forKey: k)
        defaults.set(ts, forKey: "\(k)_at")
    }

    /// Live fetch that also writes the last-good cache on success.
    func fetchAndCache(params: [String: String], now: Date = Date()) async -> ETAs? {
        guard let etas = await fetch(params: params, now: now) else { return nil }
        Self.writeCache(etas, params: params)
        return etas
    }

    func fetch(params: [String: String], now: Date = Date()) async -> ETAs? {
        switch params["op"] {
        case "kmb":
            guard let stop = params["stop"], let route = params["route"] else { return nil }
            let st = params["serviceType"] ?? "1"
            let url = URL(string:
                "https://data.etabus.gov.hk/v1/transport/kmb/eta/\(stop)/\(route)/\(st)")!
            guard let data = await Self.get(url) else { return nil }
            return Self.parseBusETA(data, dir: params["dir"] ?? "O", now: now)
        case "ctb":
            guard let stop = params["stop"], let route = params["route"] else { return nil }
            let url = URL(string:
                "https://rt.data.gov.hk/v2/transport/citybus/eta/CTB/\(stop)/\(route)")!
            guard let data = await Self.get(url) else { return nil }
            return Self.parseBusETA(data, dir: params["dir"] ?? "O", now: now)
        case "mtr":
            guard let line = params["line"], let sta = params["sta"] else { return nil }
            let url = URL(string: "https://rt.data.gov.hk/v1/transport/mtr/getSchedule.php"
                + "?line=\(line)&sta=\(sta)")!
            guard let data = await Self.get(url) else { return nil }
            return Self.parseMTR(data, line: line, sta: sta,
                                 dir: params["dir"] ?? "UP", now: now)
        default:
            return nil
        }
    }

    private static func get(_ url: URL) async -> Data? {
        var req = URLRequest(url: url)
        req.timeoutInterval = 12
        return try? await URLSession.shared.data(for: req).0
    }

    /// One route serving a stop, with its next ETAs.
    struct StopRoute { let route: String; let destTc: String; let minutes: [UInt8]; let flags: UInt8 }

    /// All routes at a KMB stop (stop-eta API), each with its next 3 ETAs,
    /// soonest-arriving route first. Powers the "站頭模式" bus board.
    static func kmbStopETAs(stopId: String, now: Date = Date()) async -> [StopRoute] {
        let url = URL(string: "https://data.etabus.gov.hk/v1/transport/kmb/stop-eta/\(stopId)")!
        guard let data = await get(url),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = root["data"] as? [[String: Any]] else { return [] }
        let iso = ISO8601DateFormatter()
        struct Key: Hashable { let route: String; let st: Int; let dir: String }
        var groups: [Key: (dest: String, etas: [(seq: Int, min: UInt8, sched: Bool)])] = [:]
        for row in rows {
            guard let route = row["route"] as? String else { continue }
            let key = Key(route: route, st: row["service_type"] as? Int ?? 1,
                          dir: row["dir"] as? String ?? "O")
            var g = groups[key] ?? ("", [])
            g.dest = row["dest_tc"] as? String ?? g.dest
            let seq = row["eta_seq"] as? Int ?? 0
            if let s = row["eta"] as? String, let d = iso.date(from: s) {
                let mins = Int((d.timeIntervalSince(now) / 60).rounded(.up))
                g.etas.append((seq, mins <= 0 ? DashProtocol.etaArriving
                                              : UInt8(clamping: min(mins, 250)), false))
            } else {
                g.etas.append((seq, DashProtocol.etaNA, true))
            }
            groups[key] = g
        }
        var result: [StopRoute] = []
        for (key, g) in groups {
            var mins: [UInt8] = [DashProtocol.etaNA, DashProtocol.etaNA, DashProtocol.etaNA]
            var i = 0
            for e in g.etas.sorted(by: { $0.seq < $1.seq }) where !e.sched && i < 3 {
                mins[i] = e.min; i += 1
            }
            result.append(StopRoute(route: key.route, destTc: g.dest, minutes: mins,
                                    flags: i == 0 ? 0x01 : 0))
        }
        func soon(_ r: StopRoute) -> Int {
            let m = r.minutes[0]
            return m == DashProtocol.etaArriving ? 0 : (m == DashProtocol.etaNA ? 999 : Int(m))
        }
        return result.sorted { soon($0) < soon($1) }
    }

    /// KMB & CTB share the shape: {"data":[{dir:"O"|"I", eta: ISO8601?|null,
    /// rmk_tc, ...}]}. eta null = scheduled trip with no live position.
    static func parseBusETA(_ data: Data, dir: String, now: Date) -> ETAs? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = root["data"] as? [[String: Any]] else { return nil }
        let iso = ISO8601DateFormatter()
        var out = ETAs()
        var idx = 0
        var sawScheduled = false
        for row in rows where (row["dir"] as? String) == dir {
            guard idx < 3 else { break }
            guard let etaStr = row["eta"] as? String, let etaDate = iso.date(from: etaStr)
            else {
                sawScheduled = true
                continue
            }
            let mins = Int((etaDate.timeIntervalSince(now) / 60).rounded(.up))
            if mins <= 0 {
                out.minutes[idx] = DashProtocol.etaArriving
            } else {
                out.minutes[idx] = UInt8(clamping: min(mins, 250))
            }
            idx += 1
        }
        if idx == 0 && sawScheduled { out.flags |= 0x01 }  // timetable only
        return out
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
