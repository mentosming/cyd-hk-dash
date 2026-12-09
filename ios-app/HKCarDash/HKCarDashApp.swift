import SwiftUI

@main
struct HKCarDashApp: App {
    @UIApplicationDelegateAdaptor(BusAlertAppDelegate.self) private var appDelegate
    @StateObject private var coordinator = DashCoordinator()
    @StateObject private var router = Router()
    @StateObject private var sushiroWatcher = SushiroWatcher()
    @ObservedObject private var busAlerts = BusAlertManager.shared
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("didOnboard") private var didOnboard = false

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(coordinator)
                .environmentObject(router)
                .environmentObject(sushiroWatcher)
                .environmentObject(busAlerts)
                .preferredColorScheme(.dark)
                .fullScreenCover(isPresented: .constant(!didOnboard)) {
                    OnboardingView { didOnboard = true }
                }
                .onAppear {
                    BusAlertAppDelegate.attachRouter(router)
                }
                .onOpenURL { url in
                    switch url.scheme?.lowercased() {
                    case "cyddash":                       // QR pairing deep link
                        coordinator.handlePairingURL(url)
                        router.tab = .device
                    case "hkcardash":                     // widget tap
                        router.open(url)
                    default: break
                    }
                }
                // Poll the watched Sushiro queue every 30s while the app is active.
                .task(id: scenePhase) {
                    guard scenePhase == .active else { return }
                    BusAlertAppDelegate.attachRouter(router)
                    await busAlerts.registerForRemoteNotificationsIfAlreadyAuthorized()
                    await busAlerts.reconcileAllAlerts()
                    while !Task.isCancelled {
                        await sushiroWatcher.poll()
                        try? await Task.sleep(nanoseconds: 30 * 1_000_000_000)
                    }
                }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .background { sushiroWatcher.scheduleBackgroundRefresh() }
                }
        }
        // Best-effort background poll (iOS decides the timing).
        .backgroundTask(.appRefresh(SushiroWatcher.bgTaskId)) {
            await sushiroWatcher.poll()
            await sushiroWatcher.scheduleBackgroundRefresh()
        }
    }
}

/// Which tab is showing, and typed internal navigation state.
final class Router: ObservableObject {
    enum Tab: String { case dashboard, map, device, settings }
    enum MapMode: String, CaseIterable {
        case parking
        case bus

        var title: String {
            switch self {
            case .parking: return "泊車與充電"
            case .bus: return "巴士站"
            }
        }
    }

    struct BusStopFocusRequest: Equatable {
        let stopId: String
        let route: String?
        let dir: String?
        let serviceType: String?
        let stopSeq: Int?
        let token: UUID

        init(stopId: String, route: String? = nil, dir: String? = nil,
             serviceType: String? = nil, stopSeq: Int? = nil, token: UUID = UUID()) {
            self.stopId = stopId
            self.route = route
            self.dir = dir
            self.serviceType = serviceType
            self.stopSeq = stopSeq
            self.token = token
        }
    }

    @Published var tab: Tab = .dashboard
    @Published var mapMode: MapMode = .parking
    @Published var busFocusRequest: BusStopFocusRequest?
    /// Survives MapHub recreation (tab changes, iPad size-class rebuilds).
    /// The focus request itself stays until the legacy map consumes it.
    var appliedBusFocusToken: UUID?
    var handledBusFocusToken: UUID?

    /// Validated public URL routes:
    /// - `hkcardash://tab/<name>` (widget tab tap)
    /// - `hkcardash://bus/stop?stopId=...&route=...&direction=...&serviceType=...&stopSequence=...&alertId=...`
    func open(_ url: URL) {
        guard url.scheme?.lowercased() == "hkcardash" else { return }
        if url.host?.lowercased() == "tab",
           let name = url.pathComponents.last,
           let t = Tab(rawValue: name) {
            tab = t
            return
        }
        if let busDeepLink = BusAlertDeepLink.parse(url) {
            openBusStop(request: busDeepLink.focusRequest)
            return
        }
    }

    /// Typed internal handoff from Today cards or push alerts to the exact KMB stop on the bus map.
    func openBusStop(stopId: String, route: String? = nil, dir: String? = nil,
                     serviceType: String? = nil, stopSeq: Int? = nil) {
        openBusStop(request: BusStopFocusRequest(
            stopId: stopId, route: route, dir: dir, serviceType: serviceType, stopSeq: stopSeq))
    }

    func openBusStop(request: BusStopFocusRequest) {
        guard !request.stopId.isEmpty else { return }
        mapMode = .bus
        busFocusRequest = request
        tab = .map
    }

    /// Typed internal handoff to the parking/meters/EV map.
    func openParkingMap() {
        mapMode = .parking
        tab = .map
    }
}

struct RootView: View {
    @EnvironmentObject var router: Router

    var body: some View {
        TabView(selection: $router.tab) {
            DashboardView()
                .tabItem { Label("今日", systemImage: "gauge.with.dots.needle.33percent") }
                .tag(Router.Tab.dashboard)

            MapHubScreen()
                .tabItem { Label("地圖", systemImage: "map.fill") }
                .tag(Router.Tab.map)

            DeviceView()
                .tabItem { Label("顯示屏", systemImage: "display") }
                .tag(Router.Tab.device)

            SettingsView()
                .tabItem { Label("設定", systemImage: "gearshape.fill") }
                .tag(Router.Tab.settings)
        }
        .tint(Brand.hkTeal)
    }
}
