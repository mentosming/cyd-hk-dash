// App-side fetch hub for the new HK city data (weather, air, tide, finance,
// hospital, carpark, transit) — the phone equivalent of LiveDataStore, which
// only covers journey + fuel. Until now these services ran ONLY inside
// WidgetPusher when a board was connected; the dashboard needs them on its own
// schedule so the app is useful with no display.
//
// Each service keeps its own staleness gate (App Group cached), so calling
// refresh() often is cheap. Only instances the dashboard config references are
// fetched. Both this store and WidgetPusher hit the same App Group cache, so
// the worst case of running both is one extra network call.
import Foundation
import SwiftUI
import WidgetKit

@MainActor
final class CityDataStore: ObservableObject {
    // HK-wide snapshots
    @Published private(set) var weather: WeatherService.Snapshot?
    @Published private(set) var aqhi: AQHIService.Snapshot?
    @Published private(set) var hsi: FinanceService.HSISnapshot?
    @Published private(set) var fx: [UInt8: UInt32] = [:]
    @Published private(set) var nextHoliday: (daysUntil: UInt8, month: UInt8, day: UInt8, name: String)?
    @Published private(set) var trafficIncidents: [TrafficNewsService.Incident] = []
    @Published private(set) var sushiroStores: [SushiroService.Store] = []
    @Published private(set) var sushiroFetchedAt: Date?
    @Published private(set) var astronomy: AstronomyService.Snapshot?
    @Published private(set) var lightning: LightningService.Snapshot?

    // Instanced results (keyed to a card's picked instance)
    @Published private(set) var hospitalBands: [String: UInt8] = [:]
    @Published private(set) var tideByStation: [String: [TideService.Event]] = [:]
    @Published private(set) var carparkVacancy: [String: CarparkService.Vacancy] = [:]
    @Published private(set) var transitETAs: [String: TransitService.ETAs] = [:]
    @Published private(set) var transitFetchedAt: [String: Date] = [:]
    @Published private(set) var transitFallbackCache: Set<String> = []
    @Published private(set) var transitLoadAttempted: Set<String> = []

    @Published private(set) var isRefreshing = false
    @Published private(set) var lastRefresh: Date?

    private let weatherSvc = WeatherService()
    private let aqhiSvc = AQHIService()
    private let hospitalSvc = HospitalService()
    private let financeSvc = FinanceService()
    private let tideSvc = TideService()
    private let carparkSvc = CarparkService()
    private let transitSvc = TransitService()
    private let trafficSvc = TrafficNewsService()
    private let sushiroSvc = SushiroService()
    private let astroSvc = AstronomyService()
    private let lightningSvc = LightningService()
    private let holidays: HolidayService

    // Own staleness gates for the two stateless services (no internal cache)
    private var transitLast: [String: Date] = [:]
    private var carparkLast = Date.distantPast
    private var tideLast: [String: Date] = [:]

    init(holidays: HolidayService) {
        self.holidays = holidays
        // Hydrate from each service's App Group cache for instant first paint.
        weather = weatherSvc.snapshot
        aqhi = aqhiSvc.snapshot
        hsi = financeSvc.hsi
        fx = financeSvc.fxRates
        carparkVacancy = carparkSvc.vacancies
        hospitalBands = hospitalSvc.bands
        trafficIncidents = trafficSvc.incidents
        sushiroStores = sushiroSvc.stores
        sushiroFetchedAt = sushiroSvc.fetchedAt
        astronomy = astroSvc.snapshot
        lightning = lightningSvc.snapshot
    }

    // MARK: refresh

    /// Fetch everything the given dashboard config needs, respecting each
    /// service's staleness. `force` ignores gates (pull-to-refresh).
    func refresh(config: DashboardConfig, force: Bool = false) async {
        isRefreshing = true
        defer { isRefreshing = false; lastRefresh = Date() }

        let kinds = Set(config.cards.map(\.kind))

        if kinds.contains(.weather) {
            if force || weatherSvc.snapshot == nil || weatherSvc.ageMinutes > 10 {
                _ = await weatherSvc.refreshIfStale()
            }
            weather = weatherSvc.snapshot
        }
        if kinds.contains(.aqhi) {
            if force || aqhiSvc.snapshot == nil || aqhiSvc.ageMinutes > 20 {
                _ = await aqhiSvc.refreshIfStale()
            }
            aqhi = aqhiSvc.snapshot
        }
        if kinds.contains(.hsi) {
            _ = await financeSvc.refreshHSIIfStale()
            hsi = financeSvc.hsi
        }
        if kinds.contains(.fx) {
            _ = await financeSvc.refreshFXIfStale()
            fx = financeSvc.fxRates
        }
        if kinds.contains(.holiday) {
            await holidays.refreshIfStale()
            nextHoliday = holidays.nextHoliday()
        }
        if kinds.contains(.hospital) {
            _ = await hospitalSvc.refreshIfStale()
            hospitalBands = hospitalSvc.bands
        }
        if kinds.contains(.trafficNews) {
            _ = await trafficSvc.refreshIfStale()
            trafficIncidents = trafficSvc.incidents
        }
        if kinds.contains(.sushiro) {
            _ = await sushiroSvc.refreshIfStale(force: force)
            sushiroStores = sushiroSvc.stores
            sushiroFetchedAt = sushiroSvc.fetchedAt
        }
        if kinds.contains(.astronomy) {
            _ = await astroSvc.refreshIfStale()
            astronomy = astroSvc.snapshot
        }
        if kinds.contains(.lightning) {
            _ = await lightningSvc.refreshIfStale()
            lightning = lightningSvc.snapshot
        }

        // Tide — per configured station (default QUB), month-cached, cheap.
        for card in config.cards(of: .tide) {
            let station = card.params["station"] ?? "QUB"
            let due = force || -(tideLast[station] ?? .distantPast).timeIntervalSinceNow > 900
            if due || tideByStation[station] == nil {
                let events = await tideSvc.nextEvents(station: station)
                if !events.isEmpty { tideByStation[station] = events; tideLast[station] = Date() }
            }
        }

        // Carpark — one batched vacancy request for all configured ids.
        let carparkIDs = config.cards(of: .carpark).compactMap { $0.params["parkId"] }
        if !carparkIDs.isEmpty {
            _ = await carparkSvc.refreshInfoIfStale()
            let due = force || -carparkLast.timeIntervalSinceNow > 90
            if due {
                await carparkSvc.refreshVacancy(ids: carparkIDs)
                carparkLast = Date()
            }
            carparkVacancy = carparkSvc.vacancies
        }

        // Transit — one live fetch per line of each configured card (a card can
        // hold several routes/modes, like a bus-pole display). ETAs short-lived.
        for card in config.cards(of: .transit) {
            for line in card.transitLines {
                let k = line.etaKey
                if transitETAs[k] == nil,
                   let cached = TransitService.cachedETAs(params: line.params, stopSeq: line.stopSeq) {
                    transitETAs[k] = cached.etas
                    transitFetchedAt[k] = cached.at
                    transitFallbackCache.insert(k)
                }
                let due = force || -(transitLast[k] ?? .distantPast).timeIntervalSinceNow > 60
                guard due else { continue }
                transitLoadAttempted.insert(k)
                if let etas = await transitSvc.fetchAndCache(params: line.params, stopSeq: line.stopSeq) {
                    let now = Date()
                    transitETAs[k] = etas
                    transitFetchedAt[k] = etas.dataTimestamp ?? now
                    transitFallbackCache.remove(k)
                    transitLast[k] = now
                } else if let cached = TransitService.cachedETAs(params: line.params, stopSeq: line.stopSeq) {
                    transitETAs[k] = cached.etas
                    transitFetchedAt[k] = cached.etas.dataTimestamp ?? cached.at
                    transitFallbackCache.insert(k)
                }
            }
        }
    }

    // MARK: read accessors for card views

    func carparkInfo(id: String) -> CarparkService.Info? { carparkSvc.info(for: id) }
    func hospitalBand(for name: String) -> UInt8 { hospitalBands[name] ?? 0 }
    func tideEvents(station: String) -> [TideService.Event] { tideByStation[station] ?? [] }

    func transitFreshness(for key: String) -> TransitFreshness {
        TransitFreshness(
            fetchedAt: transitFetchedAt[key],
            isFallbackCache: transitFallbackCache.contains(key),
            loadAttempted: transitLoadAttempted.contains(key))
    }
}
