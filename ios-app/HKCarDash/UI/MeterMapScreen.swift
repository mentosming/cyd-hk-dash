// 咪錶地圖 — HK Lands Department basemap (CSDI XYZ tiles) with a pin per metered
// parking space, coloured by live occupancy.
//
// Two design constraints drive this file:
//  • 20k+ spaces: only the ones inside the visible rect are turned into
//    annotations, and MapKit's native clustering collapses them when zoomed out.
//  • Occupancy is a ~700 KB CSV: fetched once, cached, refreshed on demand /
//    every 60 s while the tab is visible — never per-pin.
import CoreLocation
import MapKit
import SwiftUI

// MARK: - Tile overlays (Lands Department, via CSDI)

enum HKBasemap {
    // Verified live: standard web-mercator XYZ, no API key, zoom 10–20.
    static let basemapURL = "https://mapapi.geodata.gov.hk/gs/api/v1.0.0/xyz/basemap/WGS84/{z}/{x}/{y}.png"
    static let labelURL = "https://mapapi.geodata.gov.hk/gs/api/v1.0.0/xyz/label/hk/tc/WGS84/{z}/{x}/{y}.png"

    static func overlays() -> [MKTileOverlay] {
        let base = MKTileOverlay(urlTemplate: basemapURL)
        base.canReplaceMapContent = true          // hide Apple's basemap underneath
        base.minimumZ = 10
        base.maximumZ = 20

        let label = MKTileOverlay(urlTemplate: labelURL)
        label.canReplaceMapContent = false        // transparent street-name layer
        label.minimumZ = 10
        label.maximumZ = 20

        return [base, label]
    }
}

// MARK: - Annotation

final class MeterAnnotation: NSObject, MKAnnotation {
    let space: MeterStore.Space
    var occupancy: MeterQueryService.Occupancy?

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: space.lat, longitude: space.lon)
    }
    var title: String? { space.street }
    var subtitle: String? {
        guard let o = occupancy else { return "冇即時資料" }
        if !o.working { return "暫停使用" }
        return (o.vacant ? "有空位" : "已被使用") + " · 最長泊 \(space.lpp) 分鐘"
    }

    enum State { case vacant, occupied, unknown }
    var state: State {
        guard let o = occupancy, o.working else { return .unknown }
        return o.vacant ? .vacant : .occupied
    }

    init(space: MeterStore.Space) { self.space = space }
}

/// What the map shows. Persisted via @AppStorage so it sticks between visits.
enum MapLayer: String, CaseIterable {
    case both, meters, carparks, ev
    var showsMeters: Bool { self == .meters || self == .both }
    var showsCarparks: Bool { self == .carparks || self == .both }
    var showsEV: Bool { self == .ev || self == .both }
    var title: String {
        switch self {
        case .both: return "全部"
        case .meters: return "咪錶"
        case .carparks: return "停車場"
        case .ev: return "充電"
        }
    }
}

final class CarparkAnnotation: NSObject, MKAnnotation {
    let info: CarparkService.Info
    var vacancy: CarparkService.Vacancy?

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: info.lat, longitude: info.lon)
    }
    var title: String? { info.name }
    var subtitle: String? {
        let fee = info.hourlyRate > 0 ? " · $\(info.hourlyRate)/時" : ""
        guard let v = vacancy else { return "冇即時空位資料" + fee }
        if v.closed { return "已滿 / 暫停" + fee }
        if v.vacant == 0xFFFF { return "共 \(info.totalSpaces) 個車位" + fee }
        return "空位 \(v.vacant)" + (info.totalSpaces > 0 ? " / \(info.totalSpaces)" : "") + fee
    }

    enum State { case vacant, full, unknown }
    var state: State {
        guard let v = vacancy, !v.closed, v.vacant != 0xFFFF else {
            return vacancy?.closed == true ? .full : .unknown
        }
        return v.vacant > 0 ? .vacant : .full
    }

    init(info: CarparkService.Info) { self.info = info }
}

final class EVAnnotation: NSObject, MKAnnotation {
    var charger: EVChargerService.Charger

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: charger.lat, longitude: charger.lng)
    }
    var title: String? { charger.nameTc }
    var subtitle: String? {
        charger.availabilityText + (charger.typesTc.isEmpty ? "" : " · \(charger.typesTc)")
    }

    init(charger: EVChargerService.Charger) { self.charger = charger }
}

// MARK: - Navigation hand-off

/// A tapped location the user can open in an external navigation app.
struct NavTarget: Identifiable {
    let id = UUID()
    let name: String
    let coord: CLLocationCoordinate2D
}

/// A place to recentre the map on (from search). The token makes each request
/// distinct so the map re-focuses even on the same coordinate.
struct MapFocus: Equatable {
    var lat: Double
    var lng: Double
    var token = UUID()
}

/// One search result — an Apple place, or one of our own charger/carpark sites.
struct SearchHit: Identifiable {
    let id = UUID()
    let name: String
    let subtitle: String
    let coord: CLLocationCoordinate2D
    var icon: String = "mappin.circle.fill"
    var layer: MapLayer? = nil   // switch to this layer on focus (our own data)
}

/// Builds driving-directions URLs for the installed navigation apps. HK sits
/// outside the mainland GCJ-02 offset zone, so raw WGS-84 works for all three.
enum NavApps {
    static func appleMaps(_ t: NavTarget) {
        let item = MKMapItem(placemark: MKPlacemark(coordinate: t.coord))
        item.name = t.name
        item.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeDriving])
    }

    static var googleInstalled: Bool {
        URL(string: "comgooglemaps://").map { UIApplication.shared.canOpenURL($0) } ?? false
    }
    static func googleURL(_ t: NavTarget) -> URL {
        let d = "\(t.coord.latitude),\(t.coord.longitude)"
        if googleInstalled,
           let u = URL(string: "comgooglemaps://?daddr=\(d)&directionsmode=driving") { return u }
        return URL(string: "https://www.google.com/maps/dir/?api=1&destination=\(d)&travelmode=driving")!
    }

    static var amapInstalled: Bool {
        URL(string: "iosamap://").map { UIApplication.shared.canOpenURL($0) } ?? false
    }
    static func amapURL(_ t: NavTarget) -> URL? {
        guard amapInstalled else { return nil }
        let name = t.name.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        return URL(string: "iosamap://navi?sourceApplication=HKCarDash"
            + "&lat=\(t.coord.latitude)&lon=\(t.coord.longitude)&poiname=\(name)&dev=1&style=2")
    }
}

/// High-contrast navigation-app chooser (replaces the low-contrast action sheet
/// where teal button text washed out on the translucent background).
struct NavChooserSheet: View {
    let target: NavTarget
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    row("Apple 地圖", "map.fill", .blue) {
                        NavApps.appleMaps(target); dismiss()
                    }
                    row(NavApps.googleInstalled ? "Google Maps" : "Google Maps（網頁）",
                        "mappin.and.ellipse", Color(red: 0.26, green: 0.52, blue: 0.96)) {
                        openURL(NavApps.googleURL(target)); dismiss()
                    }
                    if let amap = NavApps.amapURL(target) {
                        row("高德地圖", "location.north.fill", .orange) {
                            openURL(amap); dismiss()
                        }
                    }
                } header: {
                    Text("導航去 \(target.name)")
                }
            }
            .navigationTitle("揀導航 App")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        }
        .presentationDetents([.height(NavApps.amapURL(target) != nil ? 320 : 260)])
        .presentationDragIndicator(.visible)
    }

    private func row(_ name: String, _ icon: String, _ tint: Color,
                     _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(tint).frame(width: 38, height: 38)
                    .overlay(Image(systemName: icon).font(.system(size: 18)).foregroundStyle(.white))
                Text(name).font(.body.weight(.medium)).foregroundStyle(.primary)
                Spacer()
                Image(systemName: "arrow.up.forward.app.fill")
                    .foregroundStyle(.tertiary)
            }
            .padding(.vertical, 4)
        }
    }
}

// MARK: - Screen

struct MeterMapScreen: View {
    @EnvironmentObject var coordinator: DashCoordinator
    @Environment(\.openURL) private var openURL
    @StateObject private var model = MeterMapModel()
    // @AppStorage (not DemoMode.isEnabled directly) so SwiftUI actually observes
    // the flip and we can re-source the occupancy snapshot.
    @AppStorage(DemoMode.key) private var demoEnabled = false
    @AppStorage("mapLayer") private var layerRaw = MapLayer.both.rawValue
    @State private var searchText = ""
    @State private var searchResults: [SearchHit] = []
    @State private var searching = false
    @FocusState private var searchFocused: Bool

    var body: some View {
        NavigationStack {
            ZStack(alignment: .bottom) {
                MeterMapView(model: model, store: coordinator.meterStore)
                    .ignoresSafeArea(edges: .top)

                // Lands Department attribution — required by the CSDI map API terms
                HStack {
                    Text("© 地圖資料由地政總署提供")
                        .font(.system(size: 10))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(.black.opacity(0.55), in: Capsule())
                    Spacer()
                    legend
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
            }
            .overlay(alignment: .top) {
                VStack(spacing: 8) {
                    searchBar
                    layerPicker
                    if !searchResults.isEmpty { searchResultsList }
                }
                .environment(\.colorScheme, .light)
                .padding(.horizontal, 12).padding(.top, 8)
            }
            .overlay(alignment: .topTrailing) { statusPill.padding(.horizontal, 12).padding(.top, 102) }
            .overlay(alignment: .center) {
                if model.tooZoomedOut && model.layer.showsMeters {
                    Label("放大睇咪錶", systemImage: "plus.magnifyingglass")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14).padding(.vertical, 9)
                        .background(.black.opacity(0.65), in: Capsule())
                        .transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: 0.2), value: model.tooZoomedOut)
            .navigationTitle("泊車與充電")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task {
                            await model.refreshOccupancy(force: true)
                            await model.refreshCarparks(force: true)
                            await model.refreshEV(force: true)
                        }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .foregroundStyle(Brand.hkTeal)
                    }
                    .disabled(model.isLoading)
                }
            }
            .task {
                model.layer = MapLayer(rawValue: layerRaw) ?? .both
                // The restructure dropped the old ContentView.onAppear that asked
                // for this — without it the map never shows the user's location
                // and the 掃一掃 meter flow silently fails.
                coordinator.meterQuery.requestPermissions()

                await coordinator.meterStore.loadOrRefresh()
                model.storeReady = coordinator.meterStore.count > 0
                // Populate unconditionally: demo mode can be switched on later.
                model.allSpaceIDs = coordinator.meterStore.allIDs
                await model.refreshOccupancy(force: true)
                await model.refreshCarparks(force: true)
                await model.refreshEV(force: true)

                // Keep the feeds fresh while the tab is on screen.
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(60))
                    if Task.isCancelled { break }
                    await model.refreshOccupancy(force: true)
                    await model.refreshCarparks(force: true)
                    await model.refreshEV(force: true)
                }
            }
            .onChange(of: demoEnabled) { _, _ in
                Task { await model.refreshOccupancy(force: true) }
            }
            .onChange(of: layerRaw) { _, new in
                model.layer = MapLayer(rawValue: new) ?? .both
            }
            .sheet(item: Binding(get: { model.navTarget },
                                 set: { model.navTarget = $0 })) { t in
                NavChooserSheet(target: t)
            }
        }
    }

    private var layerPicker: some View {
        HStack(spacing: 6) {
            ForEach(MapLayer.allCases, id: \.rawValue) { l in
                let selected = layerRaw == l.rawValue
                Button {
                    layerRaw = l.rawValue
                } label: {
                    Text(l.title)
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(selected ? Brand.ivoryCard : Brand.ink)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .background(selected ? Brand.hkTeal : Brand.ivoryCard.opacity(0.95),
                                    in: Capsule())
                        .overlay(
                            Capsule().strokeBorder(
                                selected ? Brand.hkTeal : Brand.inkBorder.opacity(0.35),
                                lineWidth: 1.2)
                        )
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? [.isSelected] : [])
            }
        }
        .shadow(color: Brand.ink.opacity(0.08), radius: 3, x: 0, y: 1)
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(Brand.ink)
            TextField("搜尋地點 / 地址", text: $searchText)
                .textFieldStyle(.plain)
                .foregroundStyle(Brand.ink)
                .submitLabel(.search)
                .focused($searchFocused)
                .onSubmit { Task { await runSearch() } }
            if searching {
                ProgressView().controlSize(.mini)
            } else if !searchText.isEmpty {
                Button {
                    searchText = ""; searchResults = []
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Brand.inkMuted)
                }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(Brand.ivoryCard.opacity(0.96), in: Capsule())
        .overlay(Capsule().strokeBorder(Brand.inkBorder.opacity(0.75), lineWidth: 1.3))
        .shadow(color: Brand.ink.opacity(0.08), radius: 4, x: 0, y: 2)
    }

    private var searchResultsList: some View {
        VStack(spacing: 0) {
            ForEach(searchResults) { hit in
                Button { focus(hit) } label: {
                    HStack(spacing: 8) {
                        Image(systemName: hit.icon).foregroundStyle(Brand.hkTeal).frame(width: 20)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(hit.name).font(.subheadline.weight(.semibold))
                                .foregroundStyle(Brand.ink).lineLimit(1)
                            if !hit.subtitle.isEmpty {
                                Text(hit.subtitle).font(.caption2)
                                    .foregroundStyle(Brand.inkMuted).lineLimit(1)
                            }
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 12).padding(.vertical, 9)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if hit.id != searchResults.last?.id { Divider() }
            }
        }
        .background(Brand.ivoryCard.opacity(0.97),
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Brand.inkBorder.opacity(0.5), lineWidth: 1.2)
        )
    }

    /// Search our own charger + carpark names first, then Apple's place database
    /// (biased to Hong Kong) to fill in general locations/addresses.
    private func runSearch() async {
        let q = searchText.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { searchResults = []; return }
        searching = true; defer { searching = false }
        var hits: [SearchHit] = []

        // Our EV chargers (name / address).
        for c in model.evChargers
        where c.nameTc.localizedCaseInsensitiveContains(q)
            || c.addressTc.localizedCaseInsensitiveContains(q)
            || c.nameEn.localizedCaseInsensitiveContains(q) {
            hits.append(SearchHit(name: c.nameTc, subtitle: "充電站 · \(c.addressTc)",
                                  coord: CLLocationCoordinate2D(latitude: c.lat, longitude: c.lng),
                                  icon: "bolt.fill", layer: .ev))
            if hits.count >= 4 { break }
        }
        // Our carparks (name).
        for p in model.carparkInfos where p.name.localizedCaseInsensitiveContains(q) {
            hits.append(SearchHit(name: p.name, subtitle: "停車場",
                                  coord: CLLocationCoordinate2D(latitude: p.lat, longitude: p.lon),
                                  icon: "p.square.fill", layer: .carparks))
            if hits.count >= 8 { break }
        }

        // Apple places fill the rest.
        let req = MKLocalSearch.Request()
        req.naturalLanguageQuery = q
        req.region = MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: 22.32, longitude: 114.17),
            latitudinalMeters: 45_000, longitudinalMeters: 45_000)
        if let resp = try? await MKLocalSearch(request: req).start() {
            for item in resp.mapItems.prefix(6) {
                let p = item.placemark
                let sub = [p.thoroughfare, p.locality, p.subLocality]
                    .compactMap { $0 }.joined(separator: " ")
                hits.append(SearchHit(name: item.name ?? p.name ?? q,
                                      subtitle: sub, coord: p.coordinate))
                if hits.count >= 10 { break }
            }
        }
        searchResults = hits
    }

    private func focus(_ hit: SearchHit) {
        if let l = hit.layer, model.layer != .both { layerRaw = l.rawValue }   // reveal pins without leaving All
        model.focusRequest = MapFocus(lat: hit.coord.latitude, lng: hit.coord.longitude)
        searchResults = []
        searchText = hit.name
        searchFocused = false
    }

    private var legend: some View {
        HStack(spacing: 8) {
            ForEach([("有空位", Brand.green), ("滿", Brand.red), ("未知", Color.gray)], id: \.0) { l in
                HStack(spacing: 3) {
                    Circle().fill(l.1).frame(width: 7, height: 7)
                    Text(l.0).font(.system(size: 10)).foregroundStyle(.white)
                }
            }
            if model.layer == .both {
                Divider().frame(height: 10).overlay(.white.opacity(0.4))
                HStack(spacing: 3) {
                    Image(systemName: "p.square.fill").font(.system(size: 9)).foregroundStyle(.white)
                    Text("停車場").font(.system(size: 10)).foregroundStyle(.white)
                }
                Text("⚡充電").font(.system(size: 10)).foregroundStyle(.white)
            }
            if model.layer == .ev {
                Divider().frame(height: 10).overlay(.white.opacity(0.4))
                Text("⚡ 充電 · 環保署").font(.system(size: 10)).foregroundStyle(.white)
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(.black.opacity(0.55), in: Capsule())
    }

    @ViewBuilder private var statusPill: some View {
        if model.isLoading {
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini).tint(.white)
                Text("更新緊…").font(.caption2).foregroundStyle(.white)
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(.black.opacity(0.6), in: Capsule())
        } else if let at = model.occupancyAt {
            Text(WidgetFormat.ageText(at))
                .font(.caption2).foregroundStyle(.white)
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(.black.opacity(0.6), in: Capsule())
        }
    }
}

// MARK: - Model

@MainActor
final class MeterMapModel: ObservableObject {
    @Published var occupancy: [String: MeterQueryService.Occupancy] = [:]
    @Published var occupancyAt: Date?
    @Published var isLoading = false
    @Published var storeReady = false
    @Published var tooZoomedOut = false
    /// Bumped whenever occupancy changes so the map view re-colours its pins.
    @Published var occupancyRevision = 0
    /// Which layers to show (meters / carparks / both).
    @Published var layer: MapLayer = .both
    /// Set when a pin's navigation button is tapped → drives the app chooser.
    @Published var navTarget: NavTarget?
    /// Recentre the map here (set by search); applied then left in place.
    @Published var focusRequest: MapFocus?

    // Carparks (government feed carries coordinates + live vacancy).
    @Published var carparkInfos: [CarparkService.Info] = []
    @Published var carparkVacancy: [String: CarparkService.Vacancy] = [:]
    @Published var carparkRevision = 0
    private let carparkSvc = CarparkService()
    private var carparkAt: Date?

    /// Set by the view once the space DB is loaded — demo mode needs the ids.
    var allSpaceIDs: [String] = []

    func refreshCarparks(force: Bool = false) async {
        if !force, let at = carparkAt, -at.timeIntervalSinceNow < 60 { return }
        _ = await carparkSvc.refreshInfoIfStale()
        if carparkInfos.isEmpty {
            carparkInfos = carparkSvc.infos.filter { $0.hasCoord }
        }
        let vac = await carparkSvc.refreshAllVacancy()
        carparkVacancy = vac
        carparkAt = Date()
        carparkRevision += 1
    }

    // EV chargers (single EPD feed: locations + live available count).
    @Published var evChargers: [EVChargerService.Charger] = []
    @Published var evRevision = 0
    private let evSvc = EVChargerService()
    private var evAt: Date?

    func refreshEV(force: Bool = false) async {
        if !force, let at = evAt, -at.timeIntervalSinceNow < 60 { return }
        _ = await evSvc.refreshIfStale()
        evChargers = evSvc.chargers
        evAt = Date()
        evRevision += 1
    }

    func refreshOccupancy(force: Bool = false) async {
        if !force, let at = occupancyAt, -at.timeIntervalSinceNow < 60 { return }
        isLoading = true
        defer { isLoading = false }

        if DemoMode.isEnabled {
            occupancy = DemoMode.occupancySnapshot(for: allSpaceIDs)
            occupancyAt = Date()
            occupancyRevision += 1
            return
        }
        if let occ = await MeterQueryService.fetchOccupancy() {
            occupancy = occ
            occupancyAt = Date()
            occupancyRevision += 1
        }
    }
}

// MARK: - MKMapView bridge

struct MeterMapView: UIViewRepresentable {
    /// Above this visible width we stop materialising pins — 20k annotations
    /// would be both useless and unusably slow. Measured in metres so it is
    /// independent of the screen's aspect ratio.
    static let maxVisibleWidthM: CLLocationDistance = 6_000

    @ObservedObject var model: MeterMapModel
    let store: MeterStore

    func makeCoordinator() -> Coord { Coord(model: model, store: store) }

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView()
        map.delegate = context.coordinator
        map.showsUserLocation = true
        map.pointOfInterestFilter = .excludingAll
        map.overrideUserInterfaceStyle = .light   // the gov basemap is a light design

        for o in HKBasemap.overlays() { map.addOverlay(o, level: .aboveRoads) }

        map.register(MeterPinView.self,
                     forAnnotationViewWithReuseIdentifier: MKMapViewDefaultAnnotationViewReuseIdentifier)
        map.register(MeterClusterView.self,
                     forAnnotationViewWithReuseIdentifier: MKMapViewDefaultClusterAnnotationViewReuseIdentifier)
        map.register(CarparkPinView.self,
                     forAnnotationViewWithReuseIdentifier: CarparkPinView.reuseID)
        map.register(EVPinView.self,
                     forAnnotationViewWithReuseIdentifier: EVPinView.reuseID)

        // Default: Victoria Harbour. Sized in METRES, not degrees — a square
        // degree span on a 2:1 portrait screen gets expanded by MapKit to a
        // latitudeDelta far bigger than asked, which used to push the initial
        // view past the "too zoomed out" gate so no pins ever appeared.
        map.setRegion(MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: 22.2975, longitude: 114.1722),
            latitudinalMeters: MeterMapView.maxVisibleWidthM * 0.6,
            longitudinalMeters: MeterMapView.maxVisibleWidthM * 0.6), animated: false)

        context.coordinator.locationManager.requestWhenInUseAuthorization()
        context.coordinator.map = map
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        context.coordinator.applyOccupancyIfChanged()
        context.coordinator.reloadIfStoreBecameReady()
        context.coordinator.applyLayerIfChanged()
        context.coordinator.applyCarparksIfChanged()
        context.coordinator.applyEVIfChanged()
        context.coordinator.applyFocusIfNeeded()
    }

    final class Coord: NSObject, MKMapViewDelegate {
        let model: MeterMapModel
        let store: MeterStore
        let locationManager = CLLocationManager()
        weak var map: MKMapView?

        private var shownIDs = Set<String>()
        private var lastRevision = -1
        private var didInitialLoad = false
        private var lastLayer: MapLayer?
        private var lastCarparkRevision = -1
        private var carparksShown = false
        private var lastEVRevision = -1
        private var evShown = false
        private var lastFocusToken: UUID?
        private var combinedLayout: CombinedPinLayout = .empty

        init(model: MeterMapModel, store: MeterStore) {
            self.model = model
            self.store = store
        }

        // Government XYZ tiles
        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if let tile = overlay as? MKTileOverlay {
                return MKTileOverlayRenderer(tileOverlay: tile)
            }
            return MKOverlayRenderer(overlay: overlay)
        }

        func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
            syncAnnotations(in: mapView)
            if refreshCombinedLayout(in: mapView) {
                applyCombinedLayoutToVisibleViews(in: mapView)
            }
        }

        func reloadIfStoreBecameReady() {
            guard !didInitialLoad, model.storeReady, let map else { return }
            didInitialLoad = true
            syncAnnotations(in: map)
        }

        /// Only materialise the spaces inside the visible rect; drop the rest.
        /// Zoomed out past `maxVisibleWidthM` we show none (and the UI says so),
        /// because 20k annotations are neither useful nor fast.
        private func syncAnnotations(in map: MKMapView) {
            guard store.count > 0 else { return }
            // Meters hidden by the layer toggle — clear any and bail.
            guard model.layer.showsMeters else {
                if !shownIDs.isEmpty {
                    map.removeAnnotations(map.annotations.compactMap { $0 as? MeterAnnotation })
                    shownIDs.removeAll()
                }
                return
            }
            let region = map.region

            let widthM = map.visibleMapRect.width
                * MKMetersPerMapPointAtLatitude(region.center.latitude)
            let tooWide = !widthM.isFinite || widthM > MeterMapView.maxVisibleWidthM
            if model.tooZoomedOut != tooWide { model.tooZoomedOut = tooWide }

            guard !tooWide else {
                if !shownIDs.isEmpty {
                    map.removeAnnotations(map.annotations.compactMap { $0 as? MeterAnnotation })
                    shownIDs.removeAll()
                }
                return
            }

            let visible = store.spaces(inRegion: region)
            let visibleIDs = Set(visible.map(\.id))

            let stale = map.annotations.compactMap { $0 as? MeterAnnotation }
                .filter { !visibleIDs.contains($0.space.id) }
            if !stale.isEmpty { map.removeAnnotations(stale) }

            let toAdd = visible.filter { !shownIDs.contains($0.id) }
            let anns = toAdd.map { space -> MeterAnnotation in
                let a = MeterAnnotation(space: space)
                a.occupancy = model.occupancy[space.id]
                return a
            }
            if !anns.isEmpty { map.addAnnotations(anns) }

            shownIDs = visibleIDs
        }

        /// Re-colour existing pins when a new occupancy snapshot lands.
        func applyOccupancyIfChanged() {
            guard model.occupancyRevision != lastRevision, let map else { return }
            lastRevision = model.occupancyRevision
            for case let a as MeterAnnotation in map.annotations {
                a.occupancy = model.occupancy[a.space.id]
                if let v = map.view(for: a) as? MeterPinView { v.apply(a) }
            }
            // Clustered members have no view of their own (map.view(for:) is nil),
            // and MKClusterAnnotation doesn't re-run didSet when its members
            // mutate — so the bubble's vacant count would stay stale. Refresh
            // the cluster views explicitly.
            for case let c as MKClusterAnnotation in map.annotations {
                (map.view(for: c) as? MeterClusterView)?.refresh()
            }
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            if let m = annotation as? MeterAnnotation {
                let v = mapView.dequeueReusableAnnotationView(
                    withIdentifier: MKMapViewDefaultAnnotationViewReuseIdentifier, for: m) as! MeterPinView
                v.apply(m)
                return v
            }
            if let c = annotation as? CarparkAnnotation {
                let v = mapView.dequeueReusableAnnotationView(
                    withIdentifier: CarparkPinView.reuseID, for: c) as! CarparkPinView
                v.apply(c, presentation: combinedLayout.carparkPresentation(id: c.info.id))
                return v
            }
            if let e = annotation as? EVAnnotation {
                let v = mapView.dequeueReusableAnnotationView(
                    withIdentifier: EVPinView.reuseID, for: e) as! EVPinView
                v.apply(e, presentation: combinedLayout.evPresentation(id: e.charger.id))
                return v
            }
            return nil
        }

        /// Callout navigation button → open the external-app chooser.
        func mapView(_ mapView: MKMapView, annotationView view: MKAnnotationView,
                     calloutAccessoryControlTapped control: UIControl) {
            let target: NavTarget?
            switch view.annotation {
            case let m as MeterAnnotation:
                target = NavTarget(name: m.space.street, coord: m.coordinate)
            case let c as CarparkAnnotation:
                target = NavTarget(name: c.info.name, coord: c.coordinate)
            case let e as EVAnnotation:
                target = NavTarget(name: e.charger.nameTc, coord: e.coordinate)
            default:
                target = nil
            }
            if let target { model.navTarget = target }
        }

        // MARK: carparks + layer + co-located combined layout

        private func visibleWidthM(in map: MKMapView) -> CLLocationDistance {
            let lat = map.region.center.latitude
            let rectW = map.visibleMapRect.width
            guard lat.isFinite, rectW.isFinite else { return .nan }
            return rectW * MKMetersPerMapPointAtLatitude(lat)
        }

        @discardableResult
        private func refreshCombinedLayout(in map: MKMapView) -> Bool {
            let widthM = visibleWidthM(in: map)
            let next: CombinedPinLayout
            if model.layer == .both,
               widthM.isFinite, widthM > 0, widthM <= CombinedPinLayout.localMaxWidthM,
               map.bounds.width > 0, map.bounds.height > 0 {
                let candidateRect = map.bounds.insetBy(dx: -60, dy: -60)
                let carparkPoints: [(id: String, point: CGPoint)] = model.carparkInfos.compactMap { info in
                    guard info.hasCoord, info.lat.isFinite, info.lon.isFinite else { return nil }
                    let pt = map.convert(
                        CLLocationCoordinate2D(latitude: info.lat, longitude: info.lon),
                        toPointTo: map)
                    guard pt.x.isFinite, pt.y.isFinite, candidateRect.contains(pt) else { return nil }
                    return (id: info.id, point: pt)
                }
                let evPoints: [(id: Int, point: CGPoint)] = model.evChargers.compactMap { charger in
                    guard charger.lat.isFinite, charger.lng.isFinite else { return nil }
                    let pt = map.convert(
                        CLLocationCoordinate2D(latitude: charger.lat, longitude: charger.lng),
                        toPointTo: map)
                    guard pt.x.isFinite, pt.y.isFinite, candidateRect.contains(pt) else { return nil }
                    return (id: charger.id, point: pt)
                }
                next = CombinedPinLayout.compute(carparkPoints: carparkPoints, evPoints: evPoints)
            } else {
                next = .empty
            }
            guard next != combinedLayout else { return false }
            combinedLayout = next
            return true
        }

        private func applyCombinedLayoutToVisibleViews(in map: MKMapView) {
            for ann in map.annotations {
                if let c = ann as? CarparkAnnotation,
                   let v = map.view(for: c) as? CarparkPinView {
                    v.apply(c, presentation: combinedLayout.carparkPresentation(id: c.info.id))
                } else if let e = ann as? EVAnnotation,
                          let v = map.view(for: e) as? EVPinView {
                    v.apply(e, presentation: combinedLayout.evPresentation(id: e.charger.id))
                }
            }
        }

        /// Layer toggle changed → re-evaluate all annotation sets and reset offsets/priorities.
        func applyLayerIfChanged() {
            guard lastLayer != model.layer, let map else { return }
            lastLayer = model.layer
            refreshCombinedLayout(in: map)
            syncAnnotations(in: map)          // adds or clears meters per layer
            syncCarparks(in: map)
            syncEV(in: map)
        }

        /// New carpark vacancy snapshot → (re)add pins and recolour.
        func applyCarparksIfChanged() {
            guard lastCarparkRevision != model.carparkRevision, let map else { return }
            lastCarparkRevision = model.carparkRevision
            let layoutChanged = refreshCombinedLayout(in: map)
            syncCarparks(in: map)
            if layoutChanged {
                applyCombinedLayoutToVisibleViews(in: map)
            }
        }

        private func syncCarparks(in map: MKMapView) {
            let existing = map.annotations.compactMap { $0 as? CarparkAnnotation }
            guard model.layer.showsCarparks else {
                if !existing.isEmpty { map.removeAnnotations(existing) }
                carparksShown = false
                return
            }
            if carparksShown {
                // Just recolour with the latest vacancy and keep combined layout in sync.
                for a in existing {
                    a.vacancy = model.carparkVacancy[a.info.id]
                    (map.view(for: a) as? CarparkPinView)?
                        .apply(a, presentation: combinedLayout.carparkPresentation(id: a.info.id))
                }
                return
            }
            // First show: materialise one pin per carpark that has coordinates.
            let anns = model.carparkInfos.map { info -> CarparkAnnotation in
                let a = CarparkAnnotation(info: info)
                a.vacancy = model.carparkVacancy[info.id]
                return a
            }
            if !anns.isEmpty { map.addAnnotations(anns); carparksShown = true }
        }

        // MARK: EV chargers

        func applyEVIfChanged() {
            guard lastEVRevision != model.evRevision, let map else { return }
            lastEVRevision = model.evRevision
            let layoutChanged = refreshCombinedLayout(in: map)
            syncEV(in: map)
            if layoutChanged {
                applyCombinedLayoutToVisibleViews(in: map)
            }
        }

        /// Recentre on a search result (zoom in enough to show pins).
        func applyFocusIfNeeded() {
            guard let f = model.focusRequest, f.token != lastFocusToken, let map else { return }
            lastFocusToken = f.token
            map.setRegion(MKCoordinateRegion(
                center: CLLocationCoordinate2D(latitude: f.lat, longitude: f.lng),
                latitudinalMeters: 1_200, longitudinalMeters: 1_200), animated: true)
        }

        private func syncEV(in map: MKMapView) {
            let existing = map.annotations.compactMap { $0 as? EVAnnotation }
            guard model.layer.showsEV else {
                if !existing.isEmpty { map.removeAnnotations(existing) }
                evShown = false
                return
            }
            if evShown {
                // Refresh availability + colour + combined layout on existing pins in place.
                let byId = Dictionary(model.evChargers.map { ($0.id, $0) }) { a, _ in a }
                for a in existing {
                    if let updated = byId[a.charger.id] {
                        a.charger = updated
                    }
                    (map.view(for: a) as? EVPinView)?
                        .apply(a, presentation: combinedLayout.evPresentation(id: a.charger.id))
                }
                return
            }
            let anns = model.evChargers.map { EVAnnotation(charger: $0) }
            if !anns.isEmpty { map.addAnnotations(anns); evShown = true }
        }
    }
}

// MARK: - Combined-mode overlapping pin layout

/// Computes deterministic screen-space offsets for overlapping carpark + EV
/// pins in combined (`MapLayer.both`) mode at local zoom without altering real
/// map coordinates. Non-overlapping pins, coarse zoom, and single-layer modes
/// keep `.zero` offset and `.defaultHigh` priority.
struct CombinedPinLayout: Equatable {
    struct Presentation: Equatable {
        let centerOffset: CGPoint
        let displayPriority: MKFeatureDisplayPriority

        static let standard = Presentation(centerOffset: .zero, displayPriority: .defaultHigh)
    }

    // Rendered badge dimensions (shared with CarparkPinView 26×20 and EVPinView 30×20).
    static let carparkPinSize = CGSize(width: 26, height: 20)
    static let evPinSize = CGSize(width: 30, height: 20)
    static let localMaxWidthM: CLLocationDistance = 2_500
    static let minGapPt: CGFloat = 6
    static let collisionPaddingPt: CGFloat = 4

    static let empty = CombinedPinLayout(carparkOffsets: [:], evOffsets: [:])

    let carparkOffsets: [String: CGPoint]
    let evOffsets: [Int: CGPoint]

    func carparkPresentation(id: String) -> Presentation {
        guard let offset = carparkOffsets[id] else { return .standard }
        return Presentation(centerOffset: offset, displayPriority: .required)
    }

    func evPresentation(id: Int) -> Presentation {
        guard let offset = evOffsets[id] else { return .standard }
        return Presentation(centerOffset: offset, displayPriority: .required)
    }

    static func compute(
        carparkPoints: [(id: String, point: CGPoint)],
        evPoints: [(id: Int, point: CGPoint)]
    ) -> CombinedPinLayout {
        guard !carparkPoints.isEmpty, !evPoints.isEmpty else { return .empty }

        let overlapX = (carparkPinSize.width + evPinSize.width) * 0.5 + collisionPaddingPt
        let overlapY = (carparkPinSize.height + evPinSize.height) * 0.5 + collisionPaddingPt
        let carparkOffsetX = carparkPinSize.width * 0.5 + minGapPt * 0.5
        let evOffsetX = evPinSize.width * 0.5 + minGapPt * 0.5
        let pinHalfHeights = (carparkPinSize.height + evPinSize.height) / 2
        let verticalOffsetY = (overlapY + pinHalfHeights + minGapPt) / 2

        var carparkHits = Array(repeating: 0, count: carparkPoints.count)
        var evHits = Array(repeating: 0, count: evPoints.count)
        var pairs: [(Int, Int)] = []

        for (ci, c) in carparkPoints.enumerated() {
            for (ei, e) in evPoints.enumerated() {
                if abs(c.point.x - e.point.x) < overlapX,
                   abs(c.point.y - e.point.y) < overlapY {
                    carparkHits[ci] += 1
                    evHits[ei] += 1
                    pairs.append((ci, ei))
                }
            }
        }
        guard !pairs.isEmpty else { return .empty }

        var carparkOffsets: [String: CGPoint] = [:]
        var evOffsets: [Int: CGPoint] = [:]
        for (ci, ei) in pairs {
            let c = carparkPoints[ci]
            let e = evPoints[ei]
            if carparkHits[ci] == 1 && evHits[ei] == 1 {
                let carparkRight = c.point.x > e.point.x
                carparkOffsets[c.id] = CGPoint(x: carparkRight ? carparkOffsetX : -carparkOffsetX, y: 0)
                evOffsets[e.id] = CGPoint(x: carparkRight ? -evOffsetX : evOffsetX, y: 0)
            } else {
                carparkOffsets[c.id] = CGPoint(x: 0, y: -verticalOffsetY)
                evOffsets[e.id] = CGPoint(x: 0, y: verticalOffsetY)
            }
        }
        return CombinedPinLayout(carparkOffsets: carparkOffsets, evOffsets: evOffsets)
    }
}

// MARK: - Pin views

final class MeterPinView: MKAnnotationView {
    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        clusteringIdentifier = "meter"
        canShowCallout = true
        rightCalloutAccessoryView = Self.navButton()
        frame = CGRect(x: 0, y: 0, width: 14, height: 14)
        layer.cornerRadius = 7
        layer.borderWidth = 1.5
        layer.borderColor = UIColor.white.cgColor
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.25
        layer.shadowRadius = 2
        layer.shadowOffset = CGSize(width: 0, height: 1)
        displayPriority = .defaultLow
    }

    required init?(coder: NSCoder) { fatalError() }

    func apply(_ m: MeterAnnotation) {
        annotation = m
        clusteringIdentifier = "meter"
        backgroundColor = Self.colour(for: m.state)
    }

    static func colour(for s: MeterAnnotation.State) -> UIColor {
        switch s {
        case .vacant: return UIColor(Brand.green)
        case .occupied: return UIColor(Brand.red)
        case .unknown: return .systemGray
        }
    }

    /// Teal "navigate" button for the callout (shared shape for both pin types).
    static func navButton() -> UIButton {
        let b = UIButton(type: .system)
        b.setImage(UIImage(systemName: "car.fill"), for: .normal)
        b.tintColor = UIColor(Brand.teal)
        b.frame = CGRect(x: 0, y: 0, width: 30, height: 30)
        return b
    }
}

/// Carpark badge — a rounded "P" tag showing the live vacant count, coloured
/// like the meter pins (green free / red full / grey unknown). Deliberately a
/// different shape from the round meter dots so the two layers read apart.
final class CarparkPinView: MKAnnotationView {
    static let reuseID = "carpark"
    private let label = UILabel()

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        canShowCallout = true
        rightCalloutAccessoryView = MeterPinView.navButton()
        frame = CGRect(origin: .zero, size: CombinedPinLayout.carparkPinSize)
        layer.cornerRadius = 5
        layer.borderWidth = 1.5
        layer.borderColor = UIColor.white.cgColor
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.3
        layer.shadowRadius = 2
        layer.shadowOffset = CGSize(width: 0, height: 1)
        label.font = .systemFont(ofSize: 11, weight: .bold)
        label.textColor = .white
        label.textAlignment = .center
        label.frame = bounds
        addSubview(label)
        collisionMode = .rectangle
        displayPriority = .defaultHigh
    }

    required init?(coder: NSCoder) { fatalError() }

    override func prepareForReuse() {
        super.prepareForReuse()
        centerOffset = .zero
        displayPriority = .defaultHigh
    }

    func apply(_ a: CarparkAnnotation,
               presentation: CombinedPinLayout.Presentation = .standard) {
        annotation = a
        switch a.state {
        case .vacant:
            label.text = a.vacancy?.vacant == 0xFFFF ? "P" : "\(a.vacancy?.vacant ?? 0)"
            backgroundColor = UIColor(Brand.green)
        case .full:
            label.text = "滿"
            backgroundColor = UIColor(Brand.red)
        case .unknown:
            label.text = "P"
            backgroundColor = .systemGray
        }
        if centerOffset != presentation.centerOffset {
            centerOffset = presentation.centerOffset
        }
        if displayPriority != presentation.displayPriority {
            displayPriority = presentation.displayPriority
        }
    }
}

/// EV charger badge — a ⚡ tag with the live available count, green (free) /
/// red (full) / grey (no data). A different shape again from meters + carparks.
final class EVPinView: MKAnnotationView {
    static let reuseID = "ev"
    private let label = UILabel()

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        canShowCallout = true
        rightCalloutAccessoryView = MeterPinView.navButton()
        frame = CGRect(origin: .zero, size: CombinedPinLayout.evPinSize)
        layer.cornerRadius = 5
        layer.borderWidth = 1.5
        layer.borderColor = UIColor.white.cgColor
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.3
        layer.shadowRadius = 2
        layer.shadowOffset = CGSize(width: 0, height: 1)
        label.font = .systemFont(ofSize: 11, weight: .bold)
        label.textColor = .white
        label.textAlignment = .center
        label.frame = bounds
        addSubview(label)
        collisionMode = .rectangle
        displayPriority = .defaultHigh
    }

    required init?(coder: NSCoder) { fatalError() }

    override func prepareForReuse() {
        super.prepareForReuse()
        centerOffset = .zero
        displayPriority = .defaultHigh
    }

    func apply(_ a: EVAnnotation,
               presentation: CombinedPinLayout.Presentation = .standard) {
        annotation = a
        switch a.charger.state {
        case .free:
            label.text = a.charger.available.map { "⚡\($0)" } ?? "⚡"
            backgroundColor = UIColor(Brand.hkTeal)
        case .full:
            label.text = "⚡滿"
            backgroundColor = UIColor(Brand.vermilion)
        case .unknown:
            label.text = "⚡"
            backgroundColor = .systemGray
        }
        if centerOffset != presentation.centerOffset {
            centerOffset = presentation.centerOffset
        }
        if displayPriority != presentation.displayPriority {
            displayPriority = presentation.displayPriority
        }
    }
}

/// Cluster bubble: shows the vacant count, and goes green as soon as one space
/// inside it is free — that is the only number a driver cares about.
final class MeterClusterView: MKAnnotationView {
    private let label = UILabel()

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        frame = CGRect(x: 0, y: 0, width: 34, height: 34)
        layer.cornerRadius = 17
        layer.borderWidth = 2
        layer.borderColor = UIColor.white.cgColor
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.3
        layer.shadowRadius = 3
        layer.shadowOffset = CGSize(width: 0, height: 1)
        collisionMode = .circle

        label.font = .systemFont(ofSize: 13, weight: .bold)
        label.textColor = .white
        label.textAlignment = .center
        label.frame = bounds
        addSubview(label)
        displayPriority = .defaultHigh
    }

    required init?(coder: NSCoder) { fatalError() }

    override var annotation: MKAnnotation? {
        didSet { refresh() }
    }

    /// Also called from the map coordinator when a new occupancy snapshot lands
    /// (member mutations do not re-trigger `annotation.didSet`).
    func refresh() {
        guard let c = annotation as? MKClusterAnnotation else { return }
        let members = c.memberAnnotations.compactMap { $0 as? MeterAnnotation }
        let vacant = members.filter { $0.state == .vacant }.count
        label.text = vacant > 0 ? "\(vacant)" : "\(members.count)"
        backgroundColor = vacant > 0 ? UIColor(Brand.green) : UIColor(Brand.red)
    }
}
