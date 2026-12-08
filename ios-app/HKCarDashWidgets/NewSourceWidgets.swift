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
    var watch: SushiroWatch?
    var remaining: Int?           // tickets before yours (when tracking)
}

struct SushiroProvider: TimelineProvider {
    func placeholder(in context: Context) -> SushiroEntry {
        .init(date: Date(), stores: [], fetchedAt: nil)
    }
    func getSnapshot(in context: Context, completion: @escaping (SushiroEntry) -> Void) {
        let svc = SushiroService()
        completion(.init(date: Date(), stores: svc.stores, fetchedAt: svc.fetchedAt,
                         watch: SushiroWatch.current))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<SushiroEntry>) -> Void) {
        Task {
            let svc = SushiroService()
            _ = await svc.refreshIfStale()
            let watch = SushiroWatch.current
            var remaining: Int?
            if let w = watch, w.isTracking, let called = await svc.fetchCalledNumber(storeId: w.storeId) {
                remaining = max(0, w.myNumber - called)
            }
            let e = SushiroEntry(date: Date(), stores: svc.stores, fetchedAt: svc.fetchedAt,
                                 watch: watch, remaining: remaining)
            // Refresh sooner while actively tracking a ticket.
            let secs: TimeInterval = (watch?.isTracking == true) ? 120 : 600
            completion(Timeline(entries: [e], policy: .after(Date().addingTimeInterval(secs))))
        }
    }
}

struct SushiroWidgetView: View {
    @Environment(\.widgetFamily) var family
    let entry: SushiroEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Image("SushiroNigiri")
                    .resizable()
                    .scaledToFit()
                    .frame(width: family == .systemSmall ? 18 : 22,
                           height: family == .systemSmall ? 18 : 22)
                    .accessibilityHidden(true)
                Text("壽司郎排隊")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Brand.teal)
                    .lineLimit(1)
                if family != .systemSmall {
                    Spacer(minLength: 4)
                    Text(SushiroService.updatedLabel(fetchedAt: entry.fetchedAt, now: entry.date))
                        .font(.system(size: 9))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            if let w = entry.watch {
                if let s = entry.stores.first(where: { $0.id == w.storeId }) {
                    watched(w, s)
                } else {
                    watchedMissing(w)
                }
            } else {
                leastCrowded
            }
            Spacer(minLength: 0)
            if family == .systemSmall {
                Text(SushiroService.updatedLabel(fetchedAt: entry.fetchedAt, now: entry.date))
                    .font(.system(size: 9))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    @ViewBuilder private func watched(_ w: SushiroWatch, _ s: SushiroService.Store) -> some View {
        Text(s.name).font(.subheadline.weight(.semibold)).lineLimit(1)
        HStack(spacing: 4) {
            switch s.waitDisplay {
            case .immediate, .minutes:
                Text("等候").font(.caption2).foregroundStyle(.secondary)
                Text(s.shortWaitText)
                    .font(.caption.weight(.bold)).monospacedDigit()
                    .foregroundStyle(waitColour(s.waitDisplay))
            case .closed:
                Text("休息中").font(.caption2).foregroundStyle(.secondary)
            case .unknown:
                Text(s.isOpen ? "等候未知" : "狀態未知").font(.caption2).foregroundStyle(.secondary)
            }
        }
        trackingBlock(w)
    }

    @ViewBuilder private func watchedMissing(_ w: SushiroWatch) -> some View {
        Text(w.storeName).font(.subheadline.weight(.semibold)).lineLimit(1)
        Text(entry.stores.isEmpty ? "暫未取得資料" : "暫未能取得狀態")
            .font(.caption2).foregroundStyle(.secondary)
            .lineLimit(1)
        trackingBlock(w)
    }

    @ViewBuilder private func trackingBlock(_ w: SushiroWatch) -> some View {
        if w.isTracking {
            Spacer(minLength: 2)
            Text("你嘅籌 \(w.myNumber)").font(.caption2).foregroundStyle(.secondary)
            if let r = entry.remaining {
                Text(r == 0 ? "就到你！" : "仲差 \(r) 個號")
                    .font(.title3.weight(.bold))
                    .foregroundStyle(r <= w.threshold ? Brand.red : Brand.teal)
            } else {
                Text("等緊叫號…").font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var leastCrowded: some View {
        switch SushiroService.listSummary(for: entry.stores) {
        case .noData:
            Text("暫未取得資料")
                .font(.caption).foregroundStyle(.secondary)
        case .allClosed:
            Text("全部分店休息")
                .font(.caption).foregroundStyle(.secondary)
        case .statusUnavailable:
            Text("暫未取得營業狀態")
                .font(.caption).foregroundStyle(.secondary)
        case .open(let open):
            ForEach(open.prefix(family == .systemSmall ? 3 : 4)) { s in
                HStack {
                    Text(s.name).font(.caption).lineLimit(1)
                    Spacer(minLength: 4)
                    Text(s.shortWaitText)
                        .font(.caption.weight(.bold)).monospacedDigit()
                        .foregroundStyle(waitColour(s.waitDisplay))
                }
            }
        }
    }

    private func waitColour(_ display: SushiroService.WaitDisplay) -> Color {
        switch display {
        case .immediate: return Brand.green
        case .minutes(let m):
            return m < 30 ? Brand.teal : (m < 60 ? Brand.amber : Brand.red)
        case .closed, .unknown:
            return .secondary
        }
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
