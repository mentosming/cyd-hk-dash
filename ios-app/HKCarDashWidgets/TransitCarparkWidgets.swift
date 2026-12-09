// Configurable widgets — pick a saved favorite (a bus/MTR stop or a carpark)
// long-pressed on the widget. The choices are the user's in-app favorites from
// DashboardConfig, so they configure a stop/carpark once in the app and just
// pick it here. ETAs/vacancy fetch live in getTimeline, falling back to the
// App Group last-good cache.
import AppIntents
import SwiftUI
import WidgetKit

// MARK: - Transit favorite entity + query

struct TransitFavorite: AppEntity {
    let id: String        // DashCard.favoriteKey
    let label: String

    static var typeDisplayRepresentation: TypeDisplayRepresentation { "巴士/港鐵收藏" }
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(label)") }
    static var defaultQuery = TransitFavoriteQuery()
}

struct TransitFavoriteQuery: EntityQuery {
    private func all() -> [TransitFavorite] {
        DashboardConfig.current.cards(of: .transit)
            .filter { !$0.params.isEmpty }
            .map { card in
                let base = card.label.isEmpty ? card.favoriteKey : card.label
                if card.transitLines.count == 1,
                   let stopName = card.transitLines.first?.stopName,
                   !stopName.isEmpty,
                   !base.contains(stopName) {
                    return TransitFavorite(id: card.favoriteKey, label: "\(base)（\(stopName)）")
                }
                return TransitFavorite(id: card.favoriteKey, label: base)
            }
    }
    func entities(for identifiers: [String]) async throws -> [TransitFavorite] {
        all().filter { identifiers.contains($0.id) }
    }
    func suggestedEntities() async throws -> [TransitFavorite] { all() }
}

struct SelectTransitIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource { "揀巴士/港鐵收藏" }
    static var description: IntentDescription { "喺 App「首頁卡片」加咗嘅到站收藏度揀一個。" }

    @Parameter(title: "收藏") var favorite: TransitFavorite?
    @Parameter(title: "樣式", default: .classic) var style: WidgetSkinStyle
}

// MARK: - Carpark favorite entity + query

struct CarparkFavorite: AppEntity {
    let id: String
    let label: String

    static var typeDisplayRepresentation: TypeDisplayRepresentation { "停車場收藏" }
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(label)") }
    static var defaultQuery = CarparkFavoriteQuery()
}

struct CarparkFavoriteQuery: EntityQuery {
    private func all() -> [CarparkFavorite] {
        DashboardConfig.current.cards(of: .carpark)
            .filter { $0.params["parkId"] != nil }
            .map { CarparkFavorite(id: $0.favoriteKey, label: $0.label.isEmpty ? $0.favoriteKey : $0.label) }
    }
    func entities(for identifiers: [String]) async throws -> [CarparkFavorite] {
        all().filter { identifiers.contains($0.id) }
    }
    func suggestedEntities() async throws -> [CarparkFavorite] { all() }
}

struct SelectCarparkIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource { "揀停車場收藏" }
    static var description: IntentDescription { "喺 App「首頁卡片」加咗嘅停車場收藏度揀一個。" }

    @Parameter(title: "收藏") var favorite: CarparkFavorite?
}

// MARK: - Transit widget

struct TransitWidgetLine {
    let label: String
    let etas: TransitService.ETAs?
    let observedAt: Date?
    let isFallbackCache: Bool
}

struct TransitEntry: TimelineEntry {
    let date: Date
    let lines: [TransitWidgetLine]
    let configured: Bool
    var style: WidgetSkinStyle = .classic
    var freshness: TransitFreshness = TransitFreshness(fetchedAt: nil, isFallbackCache: false, loadAttempted: false)
}

struct TransitProvider: AppIntentTimelineProvider {
    /// WidgetKit budget-friendly interval (15 min), matching JourneyWidget;
    /// avoids fake live-countdown guarantees while scheduling a stale-transition entry.
    private static let refreshInterval: TimeInterval = 15 * 60

    func placeholder(in context: Context) -> TransitEntry {
        let now = Date()
        return TransitEntry(
            date: now,
            lines: [
                TransitWidgetLine(label: "1A往尖沙咀碼頭",
                                  etas: .init(minutes: [3, 11, 23], flags: 0),
                                  observedAt: now, isFallbackCache: false),
                TransitWidgetLine(label: "296D往尚德",
                                  etas: .init(minutes: [8, 20, DashProtocol.etaNA], flags: 0),
                                  observedAt: now, isFallbackCache: false),
            ],
            configured: true,
            freshness: TransitFreshness(fetchedAt: now, isFallbackCache: false, loadAttempted: true))
    }

    func snapshot(for configuration: SelectTransitIntent, in context: Context) async -> TransitEntry {
        if context.isPreview {
            var p = placeholder(in: context)
            p.style = configuration.style
            return p
        }
        return await fetchSnapshot(for: configuration, family: context.family).entries[0]
    }

    func timeline(for configuration: SelectTransitIntent, in context: Context) async -> Timeline<TransitEntry> {
        let built = await fetchSnapshot(for: configuration, family: context.family)
        return Timeline(entries: built.entries,
                        policy: .after(built.now.addingTimeInterval(Self.refreshInterval)))
    }

    private func fetchSnapshot(
        for configuration: SelectTransitIntent,
        family: WidgetFamily
    ) async -> (now: Date, entries: [TransitEntry]) {
        let now = Date()
        var fav = configuration.favorite
        if fav == nil { fav = try? await TransitFavoriteQuery().suggestedEntities().first }
        guard let fav, let card = DashboardConfig.current.card(favoriteKey: fav.id) else {
            let empty = TransitEntry(
                date: now, lines: [], configured: false, style: configuration.style,
                freshness: TransitFreshness(fetchedAt: nil, isFallbackCache: false, loadAttempted: true))
            return (now, [empty])
        }
        let svc = TransitService()
        let cap = family == .systemSmall ? 2 : 3
        var out: [TransitWidgetLine] = []

        for line in card.transitLines.prefix(cap) {
            if let live = await svc.fetchAndCache(params: line.params, stopSeq: line.stopSeq, now: now) {
                out.append(TransitWidgetLine(
                    label: line.label, etas: live,
                    observedAt: live.dataTimestamp ?? now, isFallbackCache: false))
            } else if let cached = TransitService.cachedETAs(params: line.params, stopSeq: line.stopSeq) {
                out.append(TransitWidgetLine(
                    label: line.label, etas: cached.etas,
                    observedAt: cached.etas.dataTimestamp ?? cached.at, isFallbackCache: true))
            } else {
                out.append(TransitWidgetLine(
                    label: line.label, etas: nil, observedAt: nil, isFallbackCache: false))
            }
        }

        let summary = TransitObservationSummary.aggregate(
            out.map { ($0.observedAt, $0.isFallbackCache) })
        let freshness = summary.freshness
        let entryDates = TransitWidgetArrival.timelineEntryDates(
            now: now, freshness: freshness, refreshInterval: Self.refreshInterval)
        let entries = entryDates.map { displayDate in
            TransitEntry(
                date: displayDate, lines: out, configured: true,
                style: configuration.style, freshness: freshness)
        }
        return (now, entries)
    }
}

struct TransitWidgetView: View {
    @Environment(\.widgetFamily) var family
    let entry: TransitEntry

    var body: some View {
        if entry.style == .skin {
            TransitSkinView(
                lines: entry.lines,
                configured: entry.configured,
                family: family,
                freshness: entry.freshness,
                entryDate: entry.date)
        } else {
            classic
        }
    }

    private var classic: some View {
        let isStale = entry.freshness.isStale(now: entry.date)
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 4) {
                Label("預計到站", systemImage: "bus.fill")
                    .font(Brand.displayExtraBold(11, relativeTo: .caption2))
                    .foregroundStyle(Brand.kmbRed)
                Spacer(minLength: 2)
                Image("ArrivalBus")
                    .resizable()
                    .scaledToFit()
                    .frame(height: 16)
                    .accessibilityHidden(true)
            }
            if !entry.configured || entry.lines.isEmpty {
                Text("長按 → 編輯，揀一個 App 內收藏嘅車站")
                    .font(.caption).foregroundStyle(Brand.inkMuted)
                Spacer(minLength: 0)
            } else {
                ForEach(Array(entry.lines.enumerated()), id: \.offset) { _, line in
                    let (route, dest) = CityFormat.transitSplitLabel(line.label)
                    let arrival = TransitWidgetArrival.resolve(
                        minutes: line.etas?.minutes.first ?? DashProtocol.etaNA,
                        flags: line.etas?.flags ?? 0,
                        observedAt: line.observedAt,
                        displayDate: entry.date)
                    HStack(spacing: 6) {
                        VStack(alignment: .leading, spacing: 0) {
                            Text(route.isEmpty ? line.label : route)
                                .font(Brand.displayHeavy(16, relativeTo: .headline))
                                .foregroundStyle(Brand.ink).lineLimit(1)
                            if !dest.isEmpty {
                                Text(dest).font(.system(size: 9))
                                    .foregroundStyle(Brand.inkMuted).lineLimit(1)
                            }
                        }
                        Spacer(minLength: 2)
                        arrivalBadge(arrival)
                    }
                }
                Spacer(minLength: 0)
                Text(entry.freshness.widgetStatusText(now: entry.date))
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(isStale || entry.freshness.hasMissingSource
                                     ? Brand.vermilion : Brand.inkMuted)
                    .lineLimit(1)
            }
        }
    }

    private func arrivalBadge(_ arrival: TransitWidgetArrival) -> some View {
        let colour: Color
        switch arrival.kind {
        case .arriving:
            colour = arrival.isElapsed ? Brand.inkMuted : Brand.vermilion
        case .absoluteTime:
            colour = arrival.isElapsed ? Brand.inkMuted : Brand.harbourBlue
        case .noService, .scheduled, .unknown:
            colour = Brand.inkMuted
        }
        return Text(arrival.text)
            .font(.system(size: 16, weight: .heavy, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(colour)
            .lineLimit(1)
    }
}

struct TransitWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "TransitWidget", intent: SelectTransitIntent.self,
                               provider: TransitProvider()) { entry in
            TransitWidgetView(entry: entry)
                .containerBackground(for: .widget) {
                    entry.style == .skin ? AnyView(TransitSkin.background)
                                         : AnyView(Brand.ivory)
                }
                .widgetURL(URL(string: "hkcardash://tab/dashboard"))
        }
        .configurationDisplayName("巴士/港鐵到站")
        .description("揀一個 App 收藏嘅車站，顯示下幾班車到站時間。")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

// MARK: - Carpark widget

struct CarparkEntry: TimelineEntry {
    let date: Date
    let label: String
    let vacancy: CarparkService.Vacancy?
    let total: UInt16
    let configured: Bool
}

struct CarparkProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> CarparkEntry {
        CarparkEntry(date: Date(), label: "淘大商場",
                     vacancy: .init(vacant: 42, closed: false), total: 389, configured: true)
    }

    func snapshot(for configuration: SelectCarparkIntent, in context: Context) async -> CarparkEntry {
        await entry(for: configuration)
    }

    func timeline(for configuration: SelectCarparkIntent, in context: Context) async -> Timeline<CarparkEntry> {
        let e = await entry(for: configuration)
        return Timeline(entries: [e], policy: .after(Date().addingTimeInterval(300)))
    }

    private func entry(for configuration: SelectCarparkIntent) async -> CarparkEntry {
        var fav = configuration.favorite
        if fav == nil { fav = try? await CarparkFavoriteQuery().suggestedEntities().first }
        guard let fav, let card = DashboardConfig.current.card(favoriteKey: fav.id),
              let id = card.params["parkId"] else {
            return CarparkEntry(date: Date(), label: "", vacancy: nil, total: 0, configured: false)
        }
        let svc = CarparkService()
        _ = await svc.refreshInfoIfStale()
        await svc.refreshVacancy(ids: [id])
        let vacancy = svc.vacancies[id] ?? CarparkService.cachedVacancy(id: id)
        return CarparkEntry(date: Date(), label: card.label, vacancy: vacancy,
                            total: svc.info(for: id)?.totalSpaces ?? 0, configured: true)
    }
}

struct CarparkWidgetView: View {
    let entry: CarparkEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("停車場", systemImage: "parkingsign")
                .font(.caption2.weight(.semibold)).foregroundStyle(Brand.teal)
            if !entry.configured {
                Text("長按 → 編輯，揀一個 App 內收藏嘅停車場")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 0)
            } else {
                Text(entry.label).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                Spacer(minLength: 0)
                if let v = entry.vacancy {
                    if v.closed {
                        Text("已滿/暫停").font(.title3).foregroundStyle(Brand.red)
                    } else if v.vacant == 0xFFFF {
                        Text("--").font(.system(size: 36, weight: .bold, design: .rounded))
                            .foregroundStyle(.secondary)
                    } else {
                        HStack(alignment: .firstTextBaseline, spacing: 2) {
                            Text("\(v.vacant)")
                                .font(.system(size: 36, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(v.vacant == 0 ? Brand.red : Brand.green)
                            if entry.total > 0 {
                                Text("/\(entry.total)").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    Text("空位").font(.system(size: 9)).foregroundStyle(.secondary)
                } else {
                    Text("載入中…").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

struct CarparkWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "CarparkWidget", intent: SelectCarparkIntent.self,
                               provider: CarparkProvider()) { entry in
            CarparkWidgetView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
                .widgetURL(URL(string: "hkcardash://tab/dashboard"))
        }
        .configurationDisplayName("停車場空位")
        .description("揀一個 App 收藏嘅停車場，顯示即時空位。")
        .supportedFamilies([.systemSmall])
    }
}
