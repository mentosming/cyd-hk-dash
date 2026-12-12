// 空氣質素 widget — EPD AQHI bands from the App Group cache (AQHIService).
import SwiftUI
import WidgetKit

struct AQHIEntry: TimelineEntry {
    let date: Date
    let snapshot: AQHIService.Snapshot?
    let fetchedAt: Date?
}

struct AQHIProvider: TimelineProvider {
    private func entry() -> AQHIEntry {
        let svc = AQHIService()
        return AQHIEntry(date: Date(), snapshot: svc.snapshot, fetchedAt: svc.fetchedAt)
    }

    func placeholder(in context: Context) -> AQHIEntry {
        AQHIEntry(date: Date(), snapshot: .init(generalBand: 3, roadsideBand: 5, risk: 2),
                  fetchedAt: Date())
    }

    func getSnapshot(in context: Context, completion: @escaping (AQHIEntry) -> Void) {
        completion(context.isPreview ? placeholder(in: context) : entry())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<AQHIEntry>) -> Void) {
        Task {
            let svc = AQHIService()
            _ = await svc.refreshIfStale()
            let e = AQHIEntry(date: Date(), snapshot: svc.snapshot, fetchedAt: svc.fetchedAt)
            completion(Timeline(entries: [e], policy: .after(Date().addingTimeInterval(1800))))
        }
    }
}

struct AQHIWidgetView: View {
    let entry: AQHIEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("空氣質素", systemImage: "aqi.medium")
                .font(.caption2.weight(.semibold)).foregroundStyle(Brand.teal)
            if let s = entry.snapshot {
                HStack(spacing: 14) {
                    band("一般", s.generalBand)
                    band("路邊", s.roadsideBand)
                    Spacer(minLength: 0)
                }
                Text("健康風險：\(CityFormat.aqhiRiskText(s.risk))")
                    .font(.caption2).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Text("環保署 · \(WidgetFormat.ageText(entry.fetchedAt))")
                    .font(.system(size: 9)).foregroundStyle(.secondary)
            } else {
                Text("開一次 App 攞數據").font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
        }
    }

    private func band(_ label: String, _ v: UInt8) -> some View {
        VStack(spacing: 1) {
            Text(label).font(.system(size: 9)).foregroundStyle(.secondary)
            Text(CityFormat.aqhiBandText(v))
                .font(.system(size: 26, weight: .bold, design: .rounded))
                .monospacedDigit().foregroundStyle(CityFormat.aqhiColour(v))
        }
    }
}

struct AQHIWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "AQHIWidget", provider: AQHIProvider()) { entry in
            AQHIWidgetView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
                .widgetURL(URL(string: "hkcardash://tab/dashboard"))
        }
        .configurationDisplayName("空氣質素")
        .description("環保署 AQHI 一般及路邊空氣質素健康指數。")
        .supportedFamilies([.systemSmall])
    }
}
