// 天氣 widget — HKO current weather from the App Group cache (WeatherService).
import SwiftUI
import WidgetKit

struct WeatherEntry: TimelineEntry {
    let date: Date
    let snapshot: WeatherService.Snapshot?
    let fetchedAt: Date?
}

struct WeatherProvider: TimelineProvider {
    private func entry() -> WeatherEntry {
        let svc = WeatherService()
        return WeatherEntry(date: Date(), snapshot: svc.snapshot, fetchedAt: svc.fetchedAt)
    }

    func placeholder(in context: Context) -> WeatherEntry {
        WeatherEntry(date: Date(),
                     snapshot: .init(tempC: 28, rhPct: 78, icon: 51, warnMask: 0,
                                     uvX10: 55, tmax: 31, tmin: 26),
                     fetchedAt: Date())
    }

    func getSnapshot(in context: Context, completion: @escaping (WeatherEntry) -> Void) {
        completion(context.isPreview ? placeholder(in: context) : entry())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<WeatherEntry>) -> Void) {
        Task {
            let svc = WeatherService()
            _ = await svc.refreshIfStale()
            let e = WeatherEntry(date: Date(), snapshot: svc.snapshot, fetchedAt: svc.fetchedAt)
            completion(Timeline(entries: [e], policy: .after(Date().addingTimeInterval(1800))))
        }
    }
}

struct WeatherWidgetView: View {
    @Environment(\.widgetFamily) var family
    let entry: WeatherEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("天氣", systemImage: "cloud.sun.fill")
                .font(.caption2.weight(.semibold)).foregroundStyle(Brand.teal)
            if let s = entry.snapshot {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text("\(Int(s.tempC))°")
                            .font(.system(size: 38, weight: .bold, design: .rounded))
                            .monospacedDigit()
                        Text("\(Int(s.tmax))° / \(Int(s.tmin))°")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: CityFormat.weatherSymbol(s.icon))
                        .font(.system(size: 30)).symbolRenderingMode(.multicolor)
                }
                if family != .systemSmall {
                    Text(CityFormat.weatherCondition(s.icon)).font(.caption)
                        .foregroundStyle(.secondary).lineLimit(1)
                }
                let warnings = CityFormat.weatherWarnings(s.warnMask)
                if let w = warnings.first {
                    Text(w).font(.caption2.weight(.semibold)).foregroundStyle(Brand.amber)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                Text("天文台 · \(WidgetFormat.ageText(entry.fetchedAt))")
                    .font(.system(size: 9)).foregroundStyle(.secondary)
            } else {
                Text("開一次 App 攞天氣").font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
        }
    }
}

struct WeatherWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "WeatherWidget", provider: WeatherProvider()) { entry in
            WeatherWidgetView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
                .widgetURL(URL(string: "hkcardash://tab/dashboard"))
        }
        .configurationDisplayName("天氣")
        .description("天文台實時天氣、最高/最低氣溫、天氣警告。")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}
