// Display helpers for the city data, shared by the app cards (DashCards.swift)
// and the widget extension so both render identically. Keep alongside Brand /
// WidgetFormat (also Shared). SwiftUI import is fine — Brand does the same.
import SwiftUI

enum CityFormat {
    // MARK: weather

    static func weatherSymbol(_ icon: UInt8) -> String {
        switch icon {
        case 50: return "sun.max.fill"
        case 51, 52: return "cloud.sun.fill"
        case 53, 54: return "cloud.sun.rain.fill"
        case 60: return "cloud.fill"
        case 61: return "smoke.fill"
        case 62: return "cloud.drizzle.fill"
        case 63: return "cloud.rain.fill"
        case 64: return "cloud.heavyrain.fill"
        case 65: return "cloud.bolt.rain.fill"
        case 70...75: return "moon.stars.fill"
        case 76: return "cloud.moon.fill"
        case 77, 83: return "cloud.fog.fill"
        case 90, 91: return "thermometer.sun.fill"
        case 92, 93: return "thermometer.snowflake"
        default: return "cloud.fill"
        }
    }

    static func weatherCondition(_ icon: UInt8) -> String {
        switch icon {
        case 50, 70...75: return "天晴"
        case 51, 52, 76: return "部分時間有陽光"
        case 53, 54: return "短暫時間有陽光有驟雨"
        case 60: return "多雲"
        case 61: return "密雲"
        case 62: return "微雨"
        case 63: return "有雨"
        case 64: return "大雨"
        case 65: return "雷暴"
        case 77: return "薄霧"
        case 83: return "有霧"
        case 90, 91: return "酷熱"
        case 92, 93: return "寒冷"
        default: return ""
        }
    }

    /// Active warnings, highest priority first (mirrors firmware card_weather).
    static func weatherWarnings(_ m: UInt16) -> [String] {
        var out: [String] = []
        if m & (1 << 4) != 0 { out.append("十號風球") }
        else if m & (1 << 3) != 0 { out.append("九號風球") }
        else if m & (1 << 2) != 0 { out.append("八號風球") }
        else if m & (1 << 1) != 0 { out.append("三號風球") }
        else if m & (1 << 0) != 0 { out.append("一號風球") }
        if m & (1 << 7) != 0 { out.append("黑色暴雨") }
        else if m & (1 << 6) != 0 { out.append("紅色暴雨") }
        else if m & (1 << 5) != 0 { out.append("黃色暴雨") }
        if m & (1 << 8) != 0 { out.append("雷暴警告") }
        if m & (1 << 11) != 0 { out.append("酷熱天氣") }
        if m & (1 << 10) != 0 { out.append("寒冷天氣") }
        if m & (1 << 14) != 0 { out.append("山泥傾瀉") }
        if m & (1 << 15) != 0 { out.append("地震") }
        return out
    }

    // MARK: AQHI

    static func aqhiColour(_ band: UInt8) -> Color {
        switch band {
        case 1...3: return Brand.green
        case 4...6: return Brand.amber
        case 7: return Brand.red
        case 8...11: return Color(red: 0.6, green: 0, blue: 0.1)
        default: return .secondary
        }
    }

    static func aqhiBandText(_ band: UInt8) -> String {
        band == 0 ? "--" : (band == 11 ? "10+" : "\(band)")
    }

    static func aqhiRiskText(_ risk: UInt8) -> String {
        switch risk {
        case 1: return "低"
        case 2: return "中"
        case 3: return "高"
        case 4: return "甚高"
        case 5: return "嚴重"
        default: return "--"
        }
    }

    // MARK: hospital

    static func hospitalBandText(_ b: UInt8) -> String {
        switch b {
        case 1: return "約1小時"
        case 2: return "逾1小時"
        case 3: return "逾2小時"
        case 4: return "逾3小時"
        case 5: return "逾4小時"
        case 6: return "逾6小時"
        case 7: return "逾8小時"
        default: return "--"
        }
    }

    static func hospitalBandColour(_ b: UInt8) -> Color {
        switch b {
        case 1...2: return Brand.green
        case 3...4: return Brand.amber
        case 5...7: return Brand.red
        default: return .secondary
        }
    }

    // MARK: tide / finance / transit

    static func tideTimeText(_ minOfDay: UInt16) -> String {
        let m = Int(minOfDay) % 1440
        let tomorrow = minOfDay >= 1440
        return String(format: "%@%02d:%02d", tomorrow ? "明 " : "", m / 60, m % 60)
    }

    static func hsiLevelText(_ x100: UInt32) -> String {
        let f = NumberFormatter(); f.numberStyle = .decimal; f.maximumFractionDigits = 0
        return f.string(from: NSNumber(value: x100 / 100)) ?? "\(x100 / 100)"
    }

    static func fxRateText(_ x10000: UInt32?) -> String {
        guard let v = x10000 else { return "--" }
        return String(format: "%.4f", Double(v) / 10000)
    }

    /// "296D往粉嶺站" → ("296D", "往粉嶺站").
    static func transitSplitLabel(_ label: String) -> (route: String, dest: String) {
        guard let idx = label.firstIndex(where: { !$0.isASCII }) else { return (label, "") }
        return (String(label[..<idx]), String(label[idx...]))
    }

    /// Format a single transit ETA minute value into a concise Chinese phrase.
    static func transitMinutesPhrase(_ minutes: UInt8) -> String {
        switch minutes {
        case DashProtocol.etaArriving: return "即將到達"
        case DashProtocol.etaNoService: return "尾班已開"
        case DashProtocol.etaNA: return "暫無資料"
        default: return "\(minutes) 分鐘"
        }
    }
}

/// Truthful freshness state for transit ETAs (shared by the Today hero card
/// and WidgetKit station-board snapshots — never fabricates live guarantees).
struct TransitFreshness: Equatable {
    static let staleThresholdSeconds: TimeInterval = 5 * 60

    let fetchedAt: Date?
    let isFallbackCache: Bool
    let loadAttempted: Bool
    let hasMissingSource: Bool

    init(fetchedAt: Date?, isFallbackCache: Bool = false, loadAttempted: Bool = true,
         hasMissingSource: Bool = false) {
        self.fetchedAt = fetchedAt
        self.isFallbackCache = isFallbackCache
        self.loadAttempted = loadAttempted
        self.hasMissingSource = hasMissingSource
    }

    func isStale(now: Date = Date()) -> Bool {
        if isFallbackCache { return true }
        guard let fetchedAt else { return false }
        return now.timeIntervalSince(fetchedAt) >= Self.staleThresholdSeconds
    }

    /// Concise status text for the in-app hero card footer.
    func appStatusText(now: Date = Date()) -> String {
        guard let fetchedAt else {
            return loadAttempted ? "暫無即時資料" : "載入中…"
        }
        let clock = WidgetFormat.clockTimeText(fetchedAt)
        if isStale(now: now) {
            return hasMissingSource ? "部分缺資料 · 舊資料 \(clock)" : "舊資料 · \(clock)"
        }
        return hasMissingSource ? "部分缺資料 · \(clock)" : "\(clock) 更新"
    }

    /// Truthful wall-clock snapshot status for WidgetKit (avoids relative "啱啱更新"
    /// strings that become false while a widget snapshot sits on the Home Screen).
    func widgetStatusText(now: Date = Date()) -> String {
        guard let fetchedAt else {
            return "暫無資料"
        }
        let clock = WidgetFormat.clockTimeText(fetchedAt)
        if isStale(now: now) {
            return hasMissingSource ? "部分缺資料 · 舊快照 \(clock)" : "舊快照 · \(clock)"
        }
        return hasMissingSource ? "部分缺資料 · \(clock)" : "\(clock) 更新"
    }
}

/// Order-independent freshness aggregation across multiple widget transit routes.
/// Always uses the oldest valid observation timestamp across live + cached sources
/// and tracks missing routes truthfully.
struct TransitObservationSummary: Equatable {
    let oldestObservedAt: Date?
    let hasFallbackCache: Bool
    let missingCount: Int
    let totalCount: Int

    var freshness: TransitFreshness {
        TransitFreshness(
            fetchedAt: oldestObservedAt,
            isFallbackCache: hasFallbackCache,
            loadAttempted: true,
            hasMissingSource: missingCount > 0 && oldestObservedAt != nil)
    }

    static func aggregate(
        _ observations: [(observedAt: Date?, isFallbackCache: Bool)]
    ) -> TransitObservationSummary {
        var oldest: Date?
        var anyFallback = false
        var missing = 0
        for obs in observations {
            if let at = obs.observedAt {
                oldest = oldest.map { min($0, at) } ?? at
                if obs.isFallbackCache { anyFallback = true }
            } else {
                missing += 1
            }
        }
        return TransitObservationSummary(
            oldestObservedAt: oldest,
            hasFallbackCache: anyFallback,
            missingCount: missing,
            totalCount: observations.count)
    }
}

/// Absolute HK local arrival readout for WidgetKit snapshots (never freezes a
/// relative "3 分" countdown across a 15-minute widget budget window).
struct TransitWidgetArrival: Equatable {
    enum Kind: Equatable {
        case absoluteTime(Date)
        case arriving
        case noService
        case scheduled
        case unknown
    }

    let kind: Kind
    let isElapsed: Bool
    let text: String

    /// Derives the display readout from a single route's successful observation date
    /// and the timeline entry's actual display date.
    static func resolve(
        minutes: UInt8,
        flags: UInt8 = 0,
        observedAt: Date?,
        displayDate: Date
    ) -> TransitWidgetArrival {
        switch minutes {
        case DashProtocol.etaNA:
            if (flags & 0x01) != 0 {
                return TransitWidgetArrival(kind: .scheduled, isElapsed: false, text: "預定")
            }
            return TransitWidgetArrival(kind: .unknown, isElapsed: false, text: "—")
        case DashProtocol.etaNoService:
            return TransitWidgetArrival(kind: .noService, isElapsed: false, text: "尾班")
        case DashProtocol.etaArriving:
            guard let observedAt else {
                return TransitWidgetArrival(kind: .unknown, isElapsed: false, text: "—")
            }
            let elapsed = displayDate.timeIntervalSince(observedAt) >= 120
            return TransitWidgetArrival(
                kind: .arriving,
                isElapsed: elapsed,
                text: elapsed ? "已過" : "即到")
        default:
            guard let observedAt else {
                return TransitWidgetArrival(kind: .unknown, isElapsed: false, text: "—")
            }
            let arrivalDate = observedAt.addingTimeInterval(TimeInterval(minutes) * 60)
            let elapsed = displayDate >= arrivalDate.addingTimeInterval(60)
            return TransitWidgetArrival(
                kind: .absoluteTime(arrivalDate),
                isElapsed: elapsed,
                text: WidgetFormat.clockTimeText(arrivalDate))
        }
    }

    /// Computes timeline entry display dates: the immediate snapshot at `now`, plus
    /// a stale-transition entry at `oldestObservedAt + staleThresholdSeconds` when
    /// it falls inside the WidgetKit refresh window so the widget flips to stale on time.
    static func timelineEntryDates(
        now: Date,
        freshness: TransitFreshness,
        refreshInterval: TimeInterval
    ) -> [Date] {
        var dates = [now]
        guard !freshness.isStale(now: now),
              let oldest = freshness.fetchedAt else {
            return dates
        }
        let staleAt = oldest.addingTimeInterval(TransitFreshness.staleThresholdSeconds)
        let reloadAt = now.addingTimeInterval(refreshInterval)
        if staleAt > now && staleAt < reloadAt {
            dates.append(staleAt)
        }
        return dates
    }
}

/// A single transit ETA readout — shared by the dashboard card and the widget
/// so they render identically (KMB-pole blue for the next arrival).
struct TransitETABadge: View {
    let minutes: UInt8
    var primary: Bool = true

    private var blue: Color { Brand.harbourBlue }

    var body: some View {
        let size: CGFloat = primary ? 24 : 15
        switch minutes {
        case DashProtocol.etaNA:
            if primary {
                Text("--").font(.system(size: size, weight: .bold, design: .rounded))
                    .foregroundStyle(Brand.inkMuted)
            }
        case DashProtocol.etaArriving:
            Text("即到").font(.system(size: primary ? 15 : 12, weight: .bold))
                .foregroundStyle(Brand.vermilion)
        case DashProtocol.etaNoService:
            Text("尾班").font(.caption2).foregroundStyle(Brand.inkMuted)
        default:
            HStack(alignment: .firstTextBaseline, spacing: 1) {
                Text("\(minutes)").font(.system(size: size, weight: .bold, design: .rounded))
                    .monospacedDigit().foregroundStyle(primary ? blue : Brand.inkMuted)
                if primary { Text("分").font(.caption2).foregroundStyle(Brand.inkMuted) }
            }
        }
    }
}
