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

    var targetKey: String {
        "\(stopId.uppercased())|\(route.uppercased())|\(direction.uppercased())|\(serviceType)|\(stopSequence ?? 0)"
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

// MARK: - Typed APNs Notification Payload Validation

struct BusAlertNotificationPayload: Equatable {
    let route: String
    let stopId: String
    let direction: String
    let serviceType: Int
    let stopSequence: Int?
    let alertId: String
    let etaAt: Date?
    let stopName: String?
    let expiresAt: Date

    enum ParseResult: Equatable {
        case valid(BusAlertNotificationPayload)
        case expired(alertId: String)
        case ignored
    }

    var etaClockText: String? {
        etaAt.map { WidgetFormat.clockTimeText($0) }
    }

    var focusRequest: Router.BusStopFocusRequest {
        Router.BusStopFocusRequest(
            stopId: stopId,
            route: route,
            dir: direction,
            serviceType: String(serviceType),
            stopSeq: stopSequence)
    }

    /// Validates an incoming APNs `userInfo` dictionary strictly against the
    /// one-shot bus alerts contract. Drops malformed or expired taps safely.
    static func parse(userInfo: [AnyHashable: Any], now: Date = Date()) -> ParseResult {
        guard let rawAlertId = stringValue(userInfo["alertId"]),
              let parsedUUID = UUID(uuidString: rawAlertId) else {
            return .ignored
        }
        let alertId = parsedUUID.uuidString.lowercased()

        guard let rawStopId = stringValue(userInfo["stopId"])?.uppercased(),
              BusAlertTarget.isValidKMBStopId(rawStopId) else {
            return .ignored
        }

        guard let rawRoute = stringValue(userInfo["route"])?.uppercased(),
              BusAlertTarget.isValidKMBRoute(rawRoute) else {
            return .ignored
        }

        guard let rawDir = stringValue(userInfo["direction"])?.uppercased(),
              rawDir == "O" || rawDir == "I" else {
            return .ignored
        }

        guard let serviceType = positiveIntValue(userInfo["serviceType"]) else {
            return .ignored
        }

        let stopSequence: Int?
        if let rawSeq = userInfo["stopSequence"], !(rawSeq is NSNull) {
            guard let parsedSeq = positiveIntValue(rawSeq) else {
                return .ignored
            }
            stopSequence = parsedSeq
        } else {
            stopSequence = nil
        }

        guard let rawExpires = stringValue(userInfo["expiresAt"]),
              let expiresAt = TransitService.parseISO8601(rawExpires) else {
            return .ignored
        }

        if expiresAt <= now {
            return .expired(alertId: alertId)
        }

        let etaAt: Date?
        if let rawEta = stringValue(userInfo["etaAt"]) {
            guard let parsedEta = TransitService.parseISO8601(rawEta) else {
                return .ignored
            }
            etaAt = parsedEta
        } else {
            etaAt = nil
        }

        let stopName = stringValue(userInfo["stopName"])

        return .valid(BusAlertNotificationPayload(
            route: rawRoute,
            stopId: rawStopId,
            direction: rawDir,
            serviceType: serviceType,
            stopSequence: stopSequence,
            alertId: alertId,
            etaAt: etaAt,
            stopName: stopName,
            expiresAt: expiresAt))
    }

    private static func stringValue(_ raw: Any?) -> String? {
        guard let s = raw as? String else { return nil }
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func positiveIntValue(_ raw: Any?) -> Int? {
        if let i = raw as? Int {
            return i > 0 ? i : nil
        }
        if let n = raw as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() {
            let d = n.doubleValue
            guard d.isFinite, floor(d) == d else { return nil }
            let i = n.intValue
            return i > 0 ? i : nil
        }
        if let s = raw as? String {
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, let i = Int(trimmed), i > 0 else { return nil }
            return i
        }
        return nil
    }
}
