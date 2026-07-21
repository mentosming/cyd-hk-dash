// Widgets for the newer HK open-data sources: 特別交通消息 / 壽司郎排隊 /
// 日出日落 / 閃電. All zero-config (HK-wide), classic StaticConfiguration.
import SwiftUI
import WidgetKit

// MARK: - 特別交通消息

struct TrafficNewsEntry: TimelineEntry {
    let date: Date
    let incidents: [TrafficNewsService.Incident]
    let fetchedAt: Date?
}

struct TrafficNewsProvider: TimelineProvider {
    func placeholder(in context: Context) -> TrafficNewsEntry {
        .init(date: Date(), incidents: [], fetchedAt: Date())
    }
    func getSnapshot(in context: Context, completion: @escaping (TrafficNewsEntry) -> Void) {
        let svc = TrafficNewsService()
        completion(.init(date: Date(), incidents: svc.incidents, fetchedAt: svc.fetchedAt))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<TrafficNewsEntry>) -> Void) {
        Task {
            let svc = TrafficNewsService()
            _ = await svc.refreshIfStale()
            let e = TrafficNewsEntry(date: Date(), incidents: svc.incidents, fetchedAt: svc.fetchedAt)
            completion(Timeline(entries: [e], policy: .after(Date().addingTimeInterval(600))))
        }
    }
}

struct TrafficNewsWidgetView: View {
    @Environment(\.widgetFamily) var family
    let entry: TrafficNewsEntry

    var body: some View {
        let active = entry.incidents.filter { $0.status != 2 }
        VStack(alignment: .leading, spacing: 5) {
            Label("特別交通消息", systemImage: "exclamationmark.triangle.fill")
                .font(.caption2.weight(.semibold)).foregroundStyle(Brand.amber)
            if active.isEmpty {
                Label("暫無特別交通消息", systemImage: "checkmark.circle.fill")
                    .font(.caption).foregroundStyle(Brand.green)
                Spacer(minLength: 0)
            } else {
                ForEach(active.prefix(family == .systemSmall ? 2 : 4), id: \.msgID) { inc in
                    Text("• \(inc.textCht)")
                        .font(.caption2).lineLimit(family == .systemSmall ? 2 : 2)
                }
                Spacer(minLength: 0)
                Text("運輸署 · \(WidgetFormat.ageText(entry.fetchedAt))")
                    .font(.system(size: 9)).foregroundStyle(.secondary)
            }
        }
    }
}

struct TrafficNewsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "TrafficNewsWidget", provider: TrafficNewsProvider()) { entry in
            TrafficNewsWidgetView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
                .widgetURL(URL(string: "hkcardash://tab/dashboard"))
        }
        .configurationDisplayName("特別交通消息")
        .description("運輸署即時交通事故／封路／改道消息。")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

// MARK: - 壽司郎排隊

struct SushiroEntry: TimelineEntry {
    let date: Date
    let stores: [SushiroService.Store]
    let fetchedAt: Date?
}

struct SushiroProvider: TimelineProvider {
    func placeholder(in context: Context) -> SushiroEntry {
        .init(date: Date(), stores: [], fetchedAt: Date())
    }
    func getSnapshot(in context: Context, completion: @escaping (SushiroEntry) -> Void) {
        let svc = SushiroService()
        completion(.init(date: Date(), stores: svc.stores, fetchedAt: svc.fetchedAt))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<SushiroEntry>) -> Void) {
        Task {
            let svc = SushiroService()
            _ = await svc.refreshIfStale()
            let e = SushiroEntry(date: Date(), stores: svc.stores, fetchedAt: svc.fetchedAt)
            completion(Timeline(entries: [e], policy: .after(Date().addingTimeInterval(600))))
        }
    }
}

struct SushiroWidgetView: View {
    @Environment(\.widgetFamily) var family
    let entry: SushiroEntry

    var body: some View {
        let open = entry.stores.filter { $0.isOpen }.sorted { $0.waitMinutes < $1.waitMinutes }
        VStack(alignment: .leading, spacing: 5) {
            Label("壽司郎排隊", systemImage: "fork.knife")
                .font(.caption2.weight(.semibold)).foregroundStyle(Brand.teal)
            if open.isEmpty {
                Text(entry.stores.isEmpty ? "開一次 App 攞排隊" : "全部分店休息")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 0)
            } else {
                ForEach(open.prefix(family == .systemSmall ? 3 : 4)) { s in
                    HStack {
                        Text(s.name).font(.caption).lineLimit(1)
                        Spacer(minLength: 4)
                        Text(s.waitMinutes == 0 ? "即座" : "\(s.waitMinutes)分")
                            .font(.caption.weight(.bold)).monospacedDigit()
                            .foregroundStyle(waitColour(s.waitMinutes))
                    }
                }
                Spacer(minLength: 0)
            }
        }
    }

    private func waitColour(_ m: Int) -> Color {
        m == 0 ? Brand.green : (m < 30 ? Brand.teal : (m < 60 ? Brand.amber : Brand.red))
    }
}

struct SushiroWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "SushiroWidget", provider: SushiroProvider()) { entry in
            SushiroWidgetView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
                .widgetURL(URL(string: "hkcardash://tab/dashboard"))
        }
        .configurationDisplayName("壽司郎排隊")
        .description("香港壽司郎各分店即時等候時間，最少人開緊嘅排先。")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

// MARK: - 日出日落

struct AstronomyEntry: TimelineEntry {
    let date: Date
    let snapshot: AstronomyService.Snapshot?
}

struct AstronomyProvider: TimelineProvider {
    func placeholder(in context: Context) -> AstronomyEntry {
        .init(date: Date(), snapshot: .init(date: "", sunrise: "05:50", sunset: "19:05",
                                            moonrise: "21:30", moonset: "09:12"))
    }
    func getSnapshot(in context: Context, completion: @escaping (AstronomyEntry) -> Void) {
        completion(.init(date: Date(), snapshot: AstronomyService().snapshot))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<AstronomyEntry>) -> Void) {
        Task {
            let svc = AstronomyService()
            _ = await svc.refreshIfStale()
            let e = AstronomyEntry(date: Date(), snapshot: svc.snapshot)
            completion(Timeline(entries: [e], policy: .after(Date().addingTimeInterval(3600))))
        }
    }
}

struct AstronomyWidgetView: View {
    let entry: AstronomyEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("日出日落", systemImage: "sunrise.fill")
                .font(.caption2.weight(.semibold)).foregroundStyle(Brand.amber)
            if let s = entry.snapshot {
                row("日出", "sunrise.fill", s.sunrise, Brand.amber)
                row("日落", "sunset.fill", s.sunset, Brand.red)
                row("月出", "moon.stars.fill", s.moonrise, Brand.teal)
                row("月落", "moon.fill", s.moonset, .secondary)
            } else {
                Text("開一次 App 攞數據").font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
    }

    private func row(_ label: String, _ icon: String, _ time: String, _ colour: Color) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon).font(.caption2).foregroundStyle(colour).frame(width: 16)
            Text(label).font(.caption2).foregroundStyle(.secondary)
            Spacer()
            Text(time.isEmpty ? "—" : time).font(.caption.weight(.semibold)).monospacedDigit()
        }
    }
}

struct AstronomyWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "AstronomyWidget", provider: AstronomyProvider()) { entry in
            AstronomyWidgetView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
                .widgetURL(URL(string: "hkcardash://tab/dashboard"))
        }
        .configurationDisplayName("日出日落")
        .description("天文台今日日出日落、月出月落時間。")
        .supportedFamilies([.systemSmall])
    }
}

// MARK: - 閃電

struct LightningEntry: TimelineEntry {
    let date: Date
    let snapshot: LightningService.Snapshot?
}

struct LightningProvider: TimelineProvider {
    func placeholder(in context: Context) -> LightningEntry {
        .init(date: Date(), snapshot: .init(window: "", totalCount: 0, activeRegions: []))
    }
    func getSnapshot(in context: Context, completion: @escaping (LightningEntry) -> Void) {
        completion(.init(date: Date(), snapshot: LightningService().snapshot))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<LightningEntry>) -> Void) {
        Task {
            let svc = LightningService()
            _ = await svc.refreshIfStale()
            let e = LightningEntry(date: Date(), snapshot: svc.snapshot)
            completion(Timeline(entries: [e], policy: .after(Date().addingTimeInterval(900))))
        }
    }
}

struct LightningWidgetView: View {
    let entry: LightningEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Label("閃電", systemImage: "bolt.fill")
                .font(.caption2.weight(.semibold)).foregroundStyle(Brand.amber)
            if let s = entry.snapshot {
                if s.totalCount == 0 {
                    Label("過去一小時無閃電", systemImage: "checkmark.circle.fill")
                        .font(.caption).foregroundStyle(Brand.green)
                } else {
                    Text("\(s.totalCount)")
                        .font(.system(size: 40, weight: .bold, design: .rounded))
                        .monospacedDigit().foregroundStyle(Brand.amber)
                    Text("次 · 過去一小時").font(.caption2).foregroundStyle(.secondary)
                    if !s.activeRegions.isEmpty {
                        Text(s.activeRegions.joined(separator: "、"))
                            .font(.caption2).lineLimit(2)
                    }
                }
            } else {
                Text("開一次 App 攞數據").font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
    }
}

struct LightningWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "LightningWidget", provider: LightningProvider()) { entry in
            LightningWidgetView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
                .widgetURL(URL(string: "hkcardash://tab/dashboard"))
        }
        .configurationDisplayName("閃電")
        .description("天文台過去一小時本港閃電次數同地區。")
        .supportedFamilies([.systemSmall])
    }
}
