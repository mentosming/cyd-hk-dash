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
            .map { TransitFavorite(id: $0.favoriteKey, label: $0.label.isEmpty ? $0.favoriteKey : $0.label) }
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

struct TransitEntry: TimelineEntry {
    let date: Date
    let lines: [(label: String, etas: TransitService.ETAs?)]
    let configured: Bool
    var style: WidgetSkinStyle = .classic
}

struct TransitProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> TransitEntry {
        TransitEntry(date: Date(),
                     lines: [("296D往粉嶺站", .init(minutes: [3, 11, 23], flags: 0)),
                             ("270A往上水", .init(minutes: [8, 20, DashProtocol.etaNA], flags: 0))],
                     configured: true)
    }

    func snapshot(for configuration: SelectTransitIntent, in context: Context) async -> TransitEntry {
        await entry(for: configuration, family: context.family)
    }

    func timeline(for configuration: SelectTransitIntent, in context: Context) async -> Timeline<TransitEntry> {
        let e = await entry(for: configuration, family: context.family)
        return Timeline(entries: [e], policy: .after(Date().addingTimeInterval(120)))
    }

    private func entry(for configuration: SelectTransitIntent,
                       family: WidgetFamily) async -> TransitEntry {
        var fav = configuration.favorite
        if fav == nil { fav = try? await TransitFavoriteQuery().suggestedEntities().first }
        guard let fav, let card = DashboardConfig.current.card(favoriteKey: fav.id) else {
            return TransitEntry(date: Date(), lines: [], configured: false, style: configuration.style)
        }
        let svc = TransitService()
        let cap = family == .systemSmall ? 2 : 4
        var out: [(label: String, etas: TransitService.ETAs?)] = []
        for line in card.transitLines.prefix(cap) {
            let etas = await svc.fetchAndCache(params: line.params)
                ?? TransitService.cachedETAs(params: line.params)?.etas
            out.append((line.label, etas))
        }
        return TransitEntry(date: Date(), lines: out, configured: true, style: configuration.style)
    }
}

struct TransitWidgetView: View {
    @Environment(\.widgetFamily) var family
    let entry: TransitEntry

    var body: some View {
        if entry.style == .skin {
            TransitSkinView(lines: entry.lines, configured: entry.configured, family: family)
        } else {
            classic
        }
    }

    private var classic: some View {
        VStack(alignment: .leading, spacing: 5) {
            Label("到站時間", systemImage: "bus.fill")
                .font(.caption2.weight(.semibold)).foregroundStyle(Brand.teal)
            if !entry.configured || entry.lines.isEmpty {
                Text("長按 → 編輯，揀一個 App 內收藏嘅車站")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 0)
            } else {
                ForEach(Array(entry.lines.enumerated()), id: \.offset) { _, line in
                    let (route, dest) = CityFormat.transitSplitLabel(line.label)
                    HStack(spacing: 6) {
                        VStack(alignment: .leading, spacing: 0) {
                            Text(route.isEmpty ? line.label : route)
                                .font(.system(size: 17, weight: .bold, design: .rounded)).lineLimit(1)
                            if !dest.isEmpty {
                                Text(dest).font(.system(size: 9)).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        Spacer(minLength: 2)
                        TransitETABadge(minutes: line.etas?.minutes[0] ?? DashProtocol.etaNA, primary: true)
                    }
                }
                Spacer(minLength: 0)
            }
        }
    }
}

struct TransitWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "TransitWidget", intent: SelectTransitIntent.self,
                               provider: TransitProvider()) { entry in
            TransitWidgetView(entry: entry)
                .containerBackground(for: .widget) {
                    entry.style == .skin ? AnyView(TransitSkin.background)
                                         : AnyView(Color.clear.background(.fill.tertiary))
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
