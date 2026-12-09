// One-shot KMB bus arrival alert models, config validation, and typed APNs payload parsing.
import Foundation

// MARK: - Build Configuration (`BusAlertsBaseURL` Info.plist key)

enum BusAlertConfig {
    static let infoPlistKey = "BusAlertsBaseURL"

    static func resolveBaseURL(from bundle: Bundle = .main) -> URL? {
        resolveBaseURL(raw: bundle.object(forInfoDictionaryKey: infoPlistKey) as? String)
    }

    /// Accepts only a usable HTTPS base URL (no default production URL, no secrets,
    /// no unexpanded Xcode `$(...)` variables, no credentials, query, or fragment).
    static func resolveBaseURL(raw: String?) -> URL? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.contains("$("),
              !trimmed.contains(")"),
              var comps = URLComponents(string: trimmed),
              comps.scheme?.lowercased() == "https",
              let host = comps.host, !host.isEmpty,
              comps.user == nil,
              comps.password == nil,
              comps.query == nil,
              comps.fragment == nil else {
            return nil
        }
        while comps.path.hasSuffix("/") {
            comps.path.removeLast()
        }
        return comps.url
    }
}

// MARK: - Lead Time & Server Alert Lifecycle

enum BusAlertLeadMinutes: Int, CaseIterable, Identifiable, Codable, Equatable {
    case three = 3
    case five = 5
    case ten = 10

    static let defaultValue: BusAlertLeadMinutes = .five

    var id: Int { rawValue }
    var title: String { "\(rawValue) 分鐘" }
    var shortTitle: String { "\(rawValue)分" }
}

/// Inclusive start, exclusive end, in absolute instants. Wall times are always Hong Kong.
struct BusAlertNotifyWindow: Codable, Equatable, Hashable {
    let notifyFrom: Date
    let notifyUntil: Date

    static var hongKongCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = WidgetFormat.hkTimeZone
        return calendar
    }

    /// Next half-hour boundary in Asia/Hong_Kong, lasting 30 minutes.
    /// A boundary at or after 23:30 rolls onto the next calendar day.
    static func defaultWindow(now: Date = Date()) -> BusAlertNotifyWindow {
        let calendar = hongKongCalendar
        let startOfMinute = calendar.date(
            from: calendar.dateComponents([.year, .month, .day, .hour, .minute], from: now)
        ) ?? now
        let minute = calendar.component(.minute, from: startOfMinute)
        let remainder = minute % 30
        let minutesToAdd = remainder == 0 ? 30 : (30 - remainder)
        let from = calendar.date(byAdding: .minute, value: minutesToAdd, to: startOfMinute) ?? startOfMinute
        let until = calendar.date(byAdding: .minute, value: 30, to: from) ?? from.addingTimeInterval(30 * 60)
        return BusAlertNotifyWindow(notifyFrom: from, notifyUntil: until)
    }

    /// End must be strictly after start and still in the future. Overnight is valid when the dates say so.
    func rejectionReason(now: Date = Date()) -> String? {
        if notifyUntil <= notifyFrom {
            return "結束時間必須遲過開始時間。跨夜請分別揀開始同結束日期。"
        }
        if notifyUntil <= now {
            return "結束時間必須係未來（以香港時間計）。"
        }
        let day: TimeInterval = 86_400
        if notifyUntil.timeIntervalSince(notifyFrom) > day || notifyUntil.timeIntervalSince(now) > 7 * day {
            return "提醒時段最多 24 小時，結束時間須在未來 7 日內。"
        }
        return nil
    }

    static func iso8601HongKong(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = WidgetFormat.hkTimeZone
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }

    static func hongKongReadout(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = WidgetFormat.hkTimeZone
        formatter.locale = Locale(identifier: "zh_HK")
        formatter.dateFormat = "M月d日 HH:mm"
        return formatter.string(from: date)
    }

    var readout: String {
        "\(Self.hongKongReadout(notifyFrom)) 至 \(Self.hongKongReadout(notifyUntil))"
    }

    func matchesWireWindow(_ actual: BusAlertNotifyWindow?) -> Bool {
        guard let actual else { return false }
        return abs(actual.notifyFrom.timeIntervalSince(notifyFrom)) < 1 &&
            abs(actual.notifyUntil.timeIntervalSince(notifyUntil)) < 1
    }

}

enum BusAlertState: String, Codable, Equatable {
    case armed
    case sending
    case sent
    case cancelled
    case expired
    case failed

    var isActive: Bool {
        self == .armed || self == .sending
    }

    var isTerminal: Bool {
        switch self {
        case .sent, .cancelled, .expired, .failed: return true
        case .armed, .sending: return false
        }
    }
}

// MARK: - Validated KMB Alert Target (Never CTB, MTR, or unknown stop)

struct BusAlertTarget: Hashable, Codable, Equatable, Identifiable {
    let stopId: String       // 16-char uppercase hex
    let stopName: String
    let route: String        // uppercased KMB route code
    let direction: String    // "O" or "I"
    let serviceType: Int     // positive integer (1, 2, ...)
    let stopSequence: Int?   // positive integer if known
    let destTc: String

    var id: String { canonicalKey }

    var canonicalKey: String {
        "\(stopId)|\(route)|\(direction)|\(serviceType)|\(stopSequence ?? 0)"
    }

    var directionLabel: String {
        direction == "I" ? "回程" : "去程"
    }

    static func isValidKMBStopId(_ raw: String) -> Bool {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard s.count == 16 else { return false }
        return s.unicodeScalars.allSatisfy { scalar in
            (scalar.value >= 0x30 && scalar.value <= 0x39) || (scalar.value >= 0x41 && scalar.value <= 0x46)
        }
    }

    static func isValidKMBRoute(_ raw: String) -> Bool {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !s.isEmpty, s.count <= 10 else { return false }
        return s.unicodeScalars.allSatisfy { scalar in
            (scalar.value >= 0x30 && scalar.value <= 0x39) || (scalar.value >= 0x41 && scalar.value <= 0x5A)
        }
    }

    static func validated(
        op: String?,
        stopId: String?,
        stopName: String?,
        route: String?,
        dir: String?,
        serviceType: String?,
        stopSeq: Int?,
        destTc: String?
    ) -> BusAlertTarget? {
        guard op?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "kmb" else {
            return nil
        }
        guard let rawStop = stopId else { return nil }
        let normStop = rawStop.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard isValidKMBStopId(normStop) else { return nil }

        guard let rawRoute = route else { return nil }
        let normRoute = rawRoute.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard isValidKMBRoute(normRoute) else { return nil }

        let normDir = (dir ?? "O").trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard normDir == "O" || normDir == "I" else { return nil }

        let stString = (serviceType ?? "1").trimmingCharacters(in: .whitespacesAndNewlines)
        guard let stInt = Int(stString.isEmpty ? "1" : stString), stInt > 0 else { return nil }

        let normSeq: Int?
        if let stopSeq, stopSeq > 0 {
            normSeq = stopSeq
        } else {
            normSeq = nil
        }

        let cleanStopName = (stopName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanDest = (destTc ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        return BusAlertTarget(
            stopId: normStop,
            stopName: cleanStopName,
            route: normRoute,
            direction: normDir,
            serviceType: stInt,
            stopSequence: normSeq,
            destTc: cleanDest)
    }

    static func from(stop: TransitCatalog.KMBStop, item: KMBStopBoardRoute) -> BusAlertTarget? {
        validated(
            op: "kmb",
            stopId: stop.id,
            stopName: stop.nameTc,
            route: item.branch.route,
            dir: item.branch.dir,
            serviceType: item.branch.serviceType,
            stopSeq: item.branch.seq > 0 ? item.branch.seq : nil,
            destTc: item.destTc)
    }

    static func from(displayLine line: TransitDisplayLine) -> BusAlertTarget? {
        let split = CityFormat.transitSplitLabel(line.label)
        let resolvedRoute = (line.route?.isEmpty == false) ? line.route : split.route
        let resolvedDest: String = {
            if let d = line.destName, !d.isEmpty { return d }
            if split.dest.hasPrefix("往") { return String(split.dest.dropFirst()) }
            return split.dest
        }()
        return validated(
            op: line.op,
            stopId: line.stopId,
            stopName: line.stopName,
            route: resolvedRoute,
            dir: line.dir,
            serviceType: line.serviceType,
            stopSeq: line.stopSeq,
            destTc: resolvedDest)
    }
}

// MARK: - Server Alert Record

struct BusAlertRecord: Codable, Equatable {
    let id: String
    let state: BusAlertState
    let expiresAt: Date
    let stopId: String
    let route: String
    let direction: String
    let serviceType: Int
    let stopSequence: Int?
    let leadMinutes: Int
    /// Absent on instant alerts and on records saved before scheduled windows existed.
    var notifyFrom: Date? = nil
    var notifyUntil: Date? = nil

    var schedule: BusAlertNotifyWindow? {
        guard let notifyFrom, let notifyUntil else { return nil }
        return BusAlertNotifyWindow(notifyFrom: notifyFrom, notifyUntil: notifyUntil)
    }

    func replacing(state: BusAlertState) -> BusAlertRecord {
        BusAlertRecord(
            id: id,
            state: state,
            expiresAt: expiresAt,
            stopId: stopId,
            route: route,
            direction: direction,
            serviceType: serviceType,
            stopSequence: stopSequence,
            leadMinutes: leadMinutes,
            notifyFrom: notifyFrom,
            notifyUntil: notifyUntil)
    }

    var targetKey: String {
        "\(stopId.uppercased())|\(route.uppercased())|\(direction.uppercased())|\(serviceType)|\(stopSequence ?? 0)"
    }

    /// The server may resolve the only valid stop sequence if none was requested.
    func matchesTargetKey(_ key: String) -> Bool {
        targetKey == key || key == "\(stopId.uppercased())|\(route.uppercased())|\(direction.uppercased())|\(serviceType)|0"
    }

    /// True if the server marked it expired or an armed alert has passed its expiry window.
    /// Does not claim a `sending` row expired mid-network.
    func isEffectivelyExpired(now: Date = Date()) -> Bool {
        if state == .expired { return true }
        if state == .armed && expiresAt <= now { return true }
        return false
    }

    var isConfirmedArmed: Bool {
        state == .armed
    }
}

// MARK: - Canonical Bus Stop Deep Link (`hkcardash://bus/stop?...`)

struct BusAlertDeepLink: Equatable {
    let stopId: String
    let route: String
    let direction: String
    let serviceType: Int
    let stopSequence: Int?
    let alertId: String?

    var focusRequest: Router.BusStopFocusRequest {
        Router.BusStopFocusRequest(
            stopId: stopId,
            route: route,
            dir: direction,
            serviceType: String(serviceType),
            stopSeq: stopSequence)
    }

    var url: URL? {
        var comps = URLComponents()
        comps.scheme = "hkcardash"
        comps.host = "bus"
        comps.path = "/stop"
        var items: [URLQueryItem] = [
            URLQueryItem(name: "stopId", value: stopId),
            URLQueryItem(name: "route", value: route),
            URLQueryItem(name: "direction", value: direction),
            URLQueryItem(name: "serviceType", value: String(serviceType)),
        ]
        if let stopSequence {
            items.append(URLQueryItem(name: "stopSequence", value: String(stopSequence)))
        }
        if let alertId {
            items.append(URLQueryItem(name: "alertId", value: alertId))
        }
        comps.queryItems = items
        return comps.url
    }

    private static let allowedQueryKeys: Set<String> = [
        "stopId", "route", "direction", "serviceType", "stopSequence", "alertId",
    ]

    static func parse(_ raw: String) -> BusAlertDeepLink? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let url = URL(string: trimmed) else { return nil }
        return parse(url)
    }

    static func parse(_ url: URL) -> BusAlertDeepLink? {
        guard let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
              comps.scheme?.lowercased() == "hkcardash",
              comps.host?.lowercased() == "bus",
              comps.path == "/stop",
              comps.user == nil,
              comps.password == nil,
              comps.port == nil,
              comps.fragment == nil,
              let queryItems = comps.queryItems,
              !queryItems.isEmpty else {
            return nil
        }

        var params: [String: String] = [:]
        for item in queryItems {
            guard allowedQueryKeys.contains(item.name),
                  params[item.name] == nil,
                  let rawValue = item.value else {
                return nil
            }
            let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            params[item.name] = trimmed
        }

        guard let rawStopId = params["stopId"]?.uppercased(),
              BusAlertTarget.isValidKMBStopId(rawStopId),
              let rawRoute = params["route"]?.uppercased(),
              BusAlertTarget.isValidKMBRoute(rawRoute),
              let rawDir = params["direction"]?.uppercased(),
              rawDir == "O" || rawDir == "I",
              let rawServiceType = params["serviceType"],
              let serviceType = parseStrictPositiveIntString(rawServiceType) else {
            return nil
        }

        let stopSequence: Int?
        if let rawSeq = params["stopSequence"] {
            guard let parsedSeq = parseStrictPositiveIntString(rawSeq) else { return nil }
            stopSequence = parsedSeq
        } else {
            stopSequence = nil
        }

        let alertId: String?
        if let rawAlertId = params["alertId"] {
            guard BusAlertNotificationPayload.isValidUUIDv4(rawAlertId) else { return nil }
            alertId = rawAlertId.lowercased()
        } else {
            alertId = nil
        }

        return BusAlertDeepLink(
            stopId: rawStopId,
            route: rawRoute,
            direction: rawDir,
            serviceType: serviceType,
            stopSequence: stopSequence,
            alertId: alertId)
    }

    private static func parseStrictPositiveIntString(_ raw: String) -> Int? {
        guard !raw.isEmpty,
              raw.unicodeScalars.allSatisfy({ $0.value >= 0x30 && $0.value <= 0x39 }),
              let value = Int(raw),
              value > 0 else {
            return nil
        }
        return value
    }
}

// MARK: - Typed APNs Notification Payload Validation

struct BusAlertNotificationPayload: Equatable {
    static let expectedVersion = "1"
    static let expectedType = "bus_arrival_alert"

    let version: String
    let type: String
    let route: String
    let stopId: String
    let direction: String
    let serviceType: Int
    let stopSequence: Int?
    let alertId: String
    let etaAt: Date
    let stopName: String
    let expiresAt: Date
    let deepLink: BusAlertDeepLink

    enum ParseResult: Equatable {
        case valid(BusAlertNotificationPayload)
        case expired(alertId: String)
        case malformed
        case ignored
    }

    var etaClockText: String {
        WidgetFormat.clockTimeText(etaAt)
    }

    var focusRequest: Router.BusStopFocusRequest {
        deepLink.focusRequest
    }

    private static let busAlertIndicatorKeys: Set<String> = [
        "version", "type", "alertId", "stopId", "route", "direction",
        "serviceType", "stopSequence", "stopName", "etaAt", "expiresAt",
        "deepLink", "aps",
    ]

    /// True when the notification payload carries any bus-alert or remote APNs key.
    /// Non-bus local notifications (such as Sushiro queue alerts) carry none of these keys.
    static func isBusAlertCandidate(_ userInfo: [AnyHashable: Any]) -> Bool {
        for key in userInfo.keys {
            if let keyStr = key as? String, busAlertIndicatorKeys.contains(keyStr) {
                return true
            }
        }
        return false
    }

    static func isValidUUIDv4(_ raw: String) -> Bool {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard s.count == 36, UUID(uuidString: s) != nil else { return false }
        let chars = Array(s.lowercased())
        guard chars[8] == "-", chars[13] == "-", chars[18] == "-", chars[23] == "-" else {
            return false
        }
        guard chars[14] == "4" else { return false }
        switch chars[19] {
        case "8", "9", "a", "b":
            return true
        default:
            return false
        }
    }

    /// Parses an ISO 8601 timestamp only when it includes an explicit timezone offset (`Z` or `±HH:MM`/`±HHMM`).
    static func parseOffsetAwareISO8601(_ raw: String?) -> Date? {
        guard let raw else { return nil }
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, hasExplicitTimezoneOffset(s) else { return nil }
        return TransitService.parseISO8601(s)
    }

    private static func hasExplicitTimezoneOffset(_ s: String) -> Bool {
        if s.hasSuffix("Z") || s.hasSuffix("z") { return true }
        guard let tIndex = s.firstIndex(where: { $0 == "T" || $0 == "t" }) else { return false }
        let timePart = s[s.index(after: tIndex)...]
        guard let signIndex = timePart.lastIndex(where: { $0 == "+" || $0 == "-" }) else {
            return false
        }
        let offset = String(timePart[timePart.index(after: signIndex)...])
        let digits: String
        if offset.count == 5, offset[offset.index(offset.startIndex, offsetBy: 2)] == ":" {
            digits = offset.replacingOccurrences(of: ":", with: "")
        } else if offset.count == 4 {
            digits = offset
        } else {
            return false
        }
        guard digits.count == 4,
              digits.unicodeScalars.allSatisfy({ $0.value >= 0x30 && $0.value <= 0x39 }),
              let hh = Int(digits.prefix(2)),
              let mm = Int(digits.suffix(2)),
              hh <= 23, mm <= 59 else {
            return false
        }
        return true
    }

    /// Validates an incoming APNs `userInfo` dictionary strictly against the
    /// common one-shot bus alerts provider contract:
    /// - `version == "1"`, `type == "bus_arrival_alert"`
    /// - UUIDv4 `alertId`, KMB `stopId`/`route`, `"O"`/`"I"` `direction`
    /// - positive integer JSON `serviceType` and optional `stopSequence`
    /// - non-empty `stopName`, offset-aware `etaAt` and `expiresAt`
    /// - canonical `deepLink` (`hkcardash://bus/stop?...`) matching all payload fields without disagreement
    /// Returns `.ignored` only for non-bus local notifications (e.g. Sushiro).
    static func parse(userInfo: [AnyHashable: Any], now: Date = Date()) -> ParseResult {
        guard isBusAlertCandidate(userInfo) else {
            return .ignored
        }

        guard let version = stringValue(userInfo["version"]),
              version == expectedVersion,
              let type = stringValue(userInfo["type"]),
              type == expectedType else {
            return .malformed
        }

        guard let rawAlertId = stringValue(userInfo["alertId"]),
              isValidUUIDv4(rawAlertId) else {
            return .malformed
        }
        let alertId = rawAlertId.lowercased()

        guard let rawStopId = stringValue(userInfo["stopId"])?.uppercased(),
              BusAlertTarget.isValidKMBStopId(rawStopId) else {
            return .malformed
        }

        guard let rawRoute = stringValue(userInfo["route"])?.uppercased(),
              BusAlertTarget.isValidKMBRoute(rawRoute) else {
            return .malformed
        }

        guard let rawDir = stringValue(userInfo["direction"])?.uppercased(),
              rawDir == "O" || rawDir == "I" else {
            return .malformed
        }

        guard let serviceType = strictPositiveIntValue(userInfo["serviceType"]) else {
            return .malformed
        }

        let stopSequence: Int?
        if let rawSeq = userInfo["stopSequence"], !(rawSeq is NSNull) {
            guard let parsedSeq = strictPositiveIntValue(rawSeq) else {
                return .malformed
            }
            stopSequence = parsedSeq
        } else {
            stopSequence = nil
        }

        guard let stopName = stringValue(userInfo["stopName"]) else {
            return .malformed
        }

        guard let rawEta = stringValue(userInfo["etaAt"]),
              let etaAt = parseOffsetAwareISO8601(rawEta) else {
            return .malformed
        }

        guard let rawExpires = stringValue(userInfo["expiresAt"]),
              let expiresAt = parseOffsetAwareISO8601(rawExpires) else {
            return .malformed
        }

        guard let rawDeepLink = stringValue(userInfo["deepLink"]),
              let deepLink = BusAlertDeepLink.parse(rawDeepLink),
              deepLink.stopId == rawStopId,
              deepLink.route == rawRoute,
              deepLink.direction == rawDir,
              deepLink.serviceType == serviceType,
              deepLink.stopSequence == stopSequence,
              deepLink.alertId == alertId else {
            return .malformed
        }

        if expiresAt <= now {
            return .expired(alertId: alertId)
        }

        return .valid(BusAlertNotificationPayload(
            version: version,
            type: type,
            route: rawRoute,
            stopId: rawStopId,
            direction: rawDir,
            serviceType: serviceType,
            stopSequence: stopSequence,
            alertId: alertId,
            etaAt: etaAt,
            stopName: stopName,
            expiresAt: expiresAt,
            deepLink: deepLink))
    }

    private static func stringValue(_ raw: Any?) -> String? {
        guard let s = raw as? String else { return nil }
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Accepts only JSON positive integers (rejects strings, booleans, fractional numbers, and <= 0).
    private static func strictPositiveIntValue(_ raw: Any?) -> Int? {
        if let i = raw as? Int {
            return i > 0 ? i : nil
        }
        if let n = raw as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() {
            let d = n.doubleValue
            guard d.isFinite, floor(d) == d, d >= 1, d <= Double(Int.max) else { return nil }
            let i = n.intValue
            return i > 0 ? i : nil
        }
        return nil
    }
}
