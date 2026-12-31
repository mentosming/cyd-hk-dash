// 城市一覽 widget — weather + air + tide + next holiday, all from App Group
// caches, zero configuration. medium / large.
import SwiftUI
import WidgetKit

struct CityEntry: TimelineEntry {
    let date: Date
    let weather: WeatherService.Snapshot?
    let aqhi: AQHIService.Snapshot?
    let tide: [TideService.Event]
    let holiday: (daysUntil: UInt8, month: UInt8, day: UInt8, name: String)?
    let fetchedAt: Date?
}

struct CityProvider: TimelineProvider {
    private func snapshot() -> CityEntry {
        let w = WeatherService()
        let a = AQHIService()
        let tide = TideService.cachedEvents(station: "QUB")?.events ?? []
        let holiday = HolidayService().nextHoliday()
        return CityEntry(date: Date(), weather: w.snapshot, aqhi: a.snapshot,
                         tide: tide, holiday: holiday, fetchedAt: w.fetchedAt)
    }

    func placeholder(in context: Context) -> CityEntry {
        CityEntry(date: Date(),
                  weather: .init(tempC: 28, rhPct: 78, icon: 51, warnMask: 0, uvX10: 55, tmax: 31, tmin: 26),
                  aqhi: .init(generalBand: 3, roadsideBand: 5, risk: 2),
                  tide: [.init(kind: 0, minOfDay: 512, heightDm: 21)],
                  holiday: (12, 12, 25, "聖誕節"), fetchedAt: Date())
    }

    func getSnapshot(in context: Context, completion: @escaping (CityEntry) -> Void) {
        completion(context.isPreview ? placeholder(in: context) : snapshot())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<CityEntry>) -> Void) {
        Task {
            let w = WeatherService(); _ = await w.refreshIfStale()
            let a = AQHIService(); _ = await a.refreshIfStale()
            let tide = await TideService().nextEvents(station: "QUB")
            await HolidayService().refreshIfStale()
            let holiday = HolidayService().nextHoliday()
            let e = CityEntry(date: Date(), weather: w.snapshot, aqhi: a.snapshot,
                              tide: tide, holiday: holiday, fetchedAt: w.fetchedAt)
            completion(Timeline(entries: [e], policy: .after(Date().addingTimeInterval(1800))))
        }
    }
}

struct CityWidgetView: View {
    @Environment(\.widgetFamily) var family
    let entry: CityEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("香港一覽", systemImage: "building.2.fill")
                .font(.caption2.weight(.semibold)).foregroundStyle(Brand.teal)

            HStack(spacing: 16) {
                if let w = entry.weather {
                    HStack(spacing: 8) {
                        Image(systemName: CityFormat.weatherSymbol(w.icon))
                            .font(.system(size: 26)).symbolRenderingMode(.multicolor)
                        VStack(alignment: .leading, spacing: 0) {
                            Text("\(Int(w.tempC))°")
                                .font(.system(size: 26, weight: .bold, design: .rounded))
                                .monospacedDigit()
                            Text("\(Int(w.tmax))°/\(Int(w.tmin))°")
                                .font(.system(size: 9)).foregroundStyle(.secondary)
                        }
                    }
                }
                Spacer()
                if let a = entry.aqhi {
                    VStack(spacing: 0) {
                        Text("空氣").font(.system(size: 9)).foregroundStyle(.secondary)
                        Text(CityFormat.aqhiBandText(max(a.generalBand, a.roadsideBand)))
                            .font(.system(size: 24, weight: .bold, design: .rounded))
                            .foregroundStyle(CityFormat.aqhiColour(max(a.generalBand, a.roadsideBand)))
                    }
                }
            }

            if let w = entry.weather, let warn = CityFormat.weatherWarnings(w.warnMask).first {
                Text(warn).font(.caption2.weight(.semibold)).foregroundStyle(Brand.amber)
            }

            Divider()

            HStack {
                if let t = entry.tide.first {
                    Label("\(t.kind == 0 ? "高潮" : "低潮") \(CityFormat.tideTimeText(t.minOfDay))",
                          systemImage: "water.waves")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if let h = entry.holiday {
                    Label(h.daysUntil == 0 ? "今日 \(h.name)" : "\(h.name) \(h.daysUntil)日後",
                          systemImage: "calendar")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            if family == .systemLarge { Spacer(minLength: 0) }
        }
    }
}

struct CityWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "CityWidget", provider: CityProvider()) { entry in
            CityWidgetView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
                .widgetURL(URL(string: "hkcardash://tab/dashboard"))
        }
        .configurationDisplayName("香港一覽")
        .description("天氣、空氣質素、潮汐、下個公眾假期，一眼睇晒。")
        .supportedFamilies([.systemMedium, .systemLarge])
    }
}
