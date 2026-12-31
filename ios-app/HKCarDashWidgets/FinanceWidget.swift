// 財經 widget — HSI + FX from the App Group cache (FinanceService).
import SwiftUI
import WidgetKit

struct FinanceEntry: TimelineEntry {
    let date: Date
    let hsi: FinanceService.HSISnapshot?
    let fx: [UInt8: UInt32]
    let hsiAt: Date?
}

struct FinanceProvider: TimelineProvider {
    private func entry() -> FinanceEntry {
        let svc = FinanceService()
        return FinanceEntry(date: Date(), hsi: svc.hsi, fx: svc.fxRates,
                            hsiAt: svc.hsiFetchedAt)
    }

    func placeholder(in context: Context) -> FinanceEntry {
        FinanceEntry(date: Date(),
                     hsi: .init(levelX100: 2_450_000, changeBp: 85, marketOpen: true),
                     fx: [1: 78394, 2: 86316, 5: 48335], hsiAt: Date())
    }

    func getSnapshot(in context: Context, completion: @escaping (FinanceEntry) -> Void) {
        completion(context.isPreview ? placeholder(in: context) : entry())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<FinanceEntry>) -> Void) {
        Task {
            let svc = FinanceService()
            _ = await svc.refreshHSIIfStale()
            _ = await svc.refreshFXIfStale()
            let e = FinanceEntry(date: Date(), hsi: svc.hsi, fx: svc.fxRates,
                                 hsiAt: svc.hsiFetchedAt)
            let next = FinanceService.isMarketHours()
                ? Date().addingTimeInterval(900) : Date().addingTimeInterval(3600)
            completion(Timeline(entries: [e], policy: .after(next)))
        }
    }
}

struct FinanceWidgetView: View {
    @Environment(\.widgetFamily) var family
    let entry: FinanceEntry
    private let fxOrder: [(code: UInt8, name: String)] = [(1, "USD"), (2, "CNY"), (5, "JPY")]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("恒指", systemImage: "chart.line.uptrend.xyaxis")
                .font(.caption2.weight(.semibold)).foregroundStyle(Brand.teal)
            if let h = entry.hsi {
                let up = h.changeBp >= 0
                Text(CityFormat.hsiLevelText(h.levelX100))
                    .font(.system(size: 26, weight: .bold, design: .rounded)).monospacedDigit()
                Text(String(format: "%@%.2f%%", up ? "+" : "", Double(h.changeBp) / 100))
                    .font(.subheadline.weight(.semibold)).monospacedDigit()
                    .foregroundStyle(up ? Brand.green : Brand.red)
            } else {
                Text("恒指暫時攞唔到").font(.caption).foregroundStyle(.secondary)
            }
            if family != .systemSmall, !entry.fx.isEmpty {
                Divider()
                HStack(spacing: 12) {
                    ForEach(fxOrder, id: \.code) { p in
                        VStack(spacing: 1) {
                            Text(p.name).font(.system(size: 9)).foregroundStyle(.secondary)
                            Text(CityFormat.fxRateText(entry.fx[p.code]))
                                .font(.caption.weight(.semibold)).monospacedDigit()
                        }
                    }
                    Spacer(minLength: 0)
                }
            }
            Spacer(minLength: 0)
            Text(WidgetFormat.ageText(entry.hsiAt)).font(.system(size: 9))
                .foregroundStyle(.secondary)
        }
    }
}

struct FinanceWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "FinanceWidget", provider: FinanceProvider()) { entry in
            FinanceWidgetView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
                .widgetURL(URL(string: "hkcardash://tab/dashboard"))
        }
        .configurationDisplayName("財經")
        .description("恒生指數升跌，加美元／人民幣／日圓匯率。")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}
