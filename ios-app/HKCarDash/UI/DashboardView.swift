// 今日 — the standalone heart of the app, now a user-arranged card feed.
// Cards come from DashboardConfig (App Group). Driving cards read LiveDataStore;
// the city cards read CityDataStore. Everything works with no display connected.
import SwiftUI
import WidgetKit

struct DashboardView: View {
    @EnvironmentObject var coordinator: DashCoordinator
    @EnvironmentObject var router: Router
    @State private var now = Date()
    @State private var config = DashboardConfig.current
    @State private var showEditor = false

    private let clock = Timer.publish(every: 20, on: .main, in: .common).autoconnect()

    private var live: LiveDataStore { coordinator.live }
    private var city: CityDataStore { coordinator.cityData }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: 14) {
                    ForEach(config.cards) { card in
                        cardView(card)
                    }
                    AttributionFooter()
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("今日")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showEditor = true } label: {
                        Image(systemName: "slider.horizontal.3")
                    }
                }
            }
            .refreshable {
                await live.refreshAll(force: true)
                await city.refresh(config: config, force: true)
            }
            .task {
                await live.refreshAll()
                await city.refresh(config: config)
            }
            .onReceive(clock) { t in
                now = t
                Task {
                    await live.refreshJourney()            // throttled to 110 s inside
                    await city.refresh(config: config)     // per-service staleness inside
                }
            }
            .sheet(isPresented: $showEditor, onDismiss: reloadConfig) {
                DashboardEditorView().environmentObject(coordinator)
            }
        }
    }

    private func reloadConfig() {
        config = DashboardConfig.current
        Task { await city.refresh(config: config, force: true) }
    }

    // Observe both stores so @Published changes re-render the whole feed.
    @ViewBuilder
    private func cardView(_ card: DashCard) -> some View {
        let _ = live.journeyFetchedAt   // touch to keep the view subscribed
        let _ = city.lastRefresh
        switch card.kind {
        case .toll: TollCard(now: now, holidays: live.holidays)
        case .harbour: HarbourCard(live: live)
        case .routes: RoutesCard(live: live)
        case .fuel: FuelCard(live: live)
        case .meters: MetersCard { router.tab = .map }
        case .weather: WeatherCardView(snapshot: city.weather)
        case .aqhi: AQHICardView(snapshot: city.aqhi)
        case .tide:
            let station = card.params["station"] ?? "QUB"
            TideCardView(stationName: TideService.stations.first { $0.code == station }?.name ?? station,
                         events: city.tideEvents(station: station))
        case .holiday: HolidayCardView(next: city.nextHoliday)
        case .hsi: HSICardView(snapshot: city.hsi)
        case .fx: FXCardView(rates: city.fx)
        case .hospital:
            HospitalCardView(name: card.label.isEmpty ? (card.params["hospital"] ?? "") : card.label,
                             band: city.hospitalBand(for: card.params["hospital"] ?? ""))
        case .transit:
            let lines = card.transitLines.map {
                (label: $0.label, etas: city.transitETAs[$0.etaKey])
            }
            TransitCardView(lines: lines)
        case .trafficNews: TrafficNewsCardView(incidents: city.trafficIncidents)
        case .sushiro: SushiroCardView(stores: city.sushiroStores)
        case .astronomy: AstronomyCardView(snapshot: city.astronomy)
        case .lightning: LightningCardView(snapshot: city.lightning)
        case .carpark:
            let id = card.params["parkId"] ?? ""
            let info = city.carparkInfo(id: id)
            CarparkCardView(name: card.label, vacancy: city.carparkVacancy[id],
                            total: info?.totalSpaces ?? 0, hourlyRate: info?.hourlyRate ?? 0)
        }
    }
}

// MARK: - 共用卡片容器

struct Card<Content: View>: View {
    let title: String
    let icon: String
    var trailing: String?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(title, systemImage: icon)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Brand.teal)
                Spacer()
                if let t = trailing {
                    Text(t).font(.caption2).foregroundStyle(.secondary)
                }
            }
            content
        }
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: 16))
    }
}

struct AttributionFooter: View {
    var body: some View {
        Text("行車時間、咪錶、泊車：運輸署／data.gov.hk · 天氣、潮汐：天文台 · 空氣：環保署 · 急症室：醫管局 · 油價：消委會 · 假期：1823\n本 App 與政府機構無關，資料僅供參考。")
            .font(.caption2)
            .foregroundStyle(.tertiary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.top, 6)
    }
}
