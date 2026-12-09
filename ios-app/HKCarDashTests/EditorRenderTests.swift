// Render-crash regression tests: host the new v3 screens in a
// UIHostingController and force layout — reproduces "tap → instant crash"
// bugs (missing environment objects, force unwraps, index crashes) without
// a UI test target.
import MapKit
import SwiftUI
import XCTest
@testable import HKCarDash

@MainActor
final class EditorRenderTests: XCTestCase {

    /// The 6-page demo layout the board echoes (matches ble_sim --layout demo
    /// after a fresh-install adoption — params/labels empty).
    private func adoptedDemoLayout() -> ScreenLayout {
        ScreenLayout(pages: [
            .init(large: false, cards: [
                .init(kind: .tunnel, instance: 0),
                .init(kind: .route, instance: 7),
                .init(kind: .holiday, instance: 0),
            ]),
            .init(large: false, cards: [
                .init(kind: .weather, instance: 0),
                .init(kind: .aqhi, instance: 0),
                .init(kind: .hospital, instance: 0),
            ]),
            .init(large: false, cards: [
                .init(kind: .transit, instance: 0),
                .init(kind: .transit, instance: 1),
                .init(kind: .carpark, instance: 0),
            ]),
            .init(large: false, cards: [
                .init(kind: .tide, instance: 0),
                .init(kind: .hsi, instance: 0),
                .init(kind: .fx, instance: 0),
            ]),
            .init(large: true, cards: [.init(kind: .meters, instance: 0)]),
            .init(large: true, cards: [.init(kind: .fuel, instance: 0)]),
        ])
    }

    private func host<V: View>(_ view: V) {
        let hc = UIHostingController(rootView: view)
        hc.view.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        hc.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        XCTAssertNotNil(hc.view)
    }

    func testEditorRendersWithAdoptedDemoLayout() {
        adoptedDemoLayout().save()
        defer { ScreenLayout.clearStored() }
        let coordinator = DashCoordinator()
        host(NavigationStack { ScreenLayoutEditorView() }.environmentObject(coordinator))
    }

    func testEditorRendersWithDefaultLayout() {
        ScreenLayout.clearStored()
        let coordinator = DashCoordinator()
        host(NavigationStack { ScreenLayoutEditorView() }.environmentObject(coordinator))
    }

    func testPageEditorRendersEveryDemoPage() {
        let layout = adoptedDemoLayout()
        let coordinator = DashCoordinator()
        for page in layout.pages {
            host(NavigationStack {
                PageEditorView(layout: .constant(layout), pageID: page.id, commit: {})
            }.environmentObject(coordinator))
        }
    }

    func testDeviceAndWifiViewsRender() {
        let coordinator = DashCoordinator()
        host(DeviceView().environmentObject(coordinator))
        host(NavigationStack { WifiSetupView() }.environmentObject(coordinator))
    }

    func testBusMapScreenRetryClearsErrorAppliesPendingFocusAndPopulatesPinsWithoutGesture() async throws {
        let stopJSON = """
        {"type":"StopList","version":"1.0","data":[
          {"stop":"STOP_MK_1","name_tc":"旺角奶路臣街","name_en":"NELSON STREET MONG KOK","name_sc":"旺角奶路臣街","lat":"22.3193","long":"114.1694"},
          {"stop":"STOP_ST_1","name_tc":"沙田市中心","name_en":"SHA TIN CENTRAL","name_sc":"沙田市中心","lat":"22.3820","long":"114.1880"}
        ]}
        """.data(using: .utf8)!

        let fetcher = MockKMBStopFetcher(payload: stopJSON)
        let store = KMBStopStore(fetcher: { try await fetcher.fetch($0) }, persistToDisk: false)
        let coordinator = DashCoordinator()
        let router = Router()
        router.openBusStop(stopId: "STOP_ST_1", route: "81")

        // Initial load fails -> store exposes error and zero stops.
        await store.loadIfNeeded()
        XCTAssertTrue(store.stops.isEmpty)
        XCTAssertNotNil(store.loadError)
        XCTAssertEqual(store.stopsRevision, 0)

        let rootView = BusMapScreen(stopStore: store)
            .environmentObject(coordinator)
            .environmentObject(router)
        let hc = UIHostingController(rootView: rootView)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
        window.rootViewController = hc
        window.makeKeyAndVisible()
        hc.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))

        let mapView = try XCTUnwrap(findSubview(of: MKMapView.self, in: hc.view))
        let pinsBeforeRetry = mapView.annotations.filter { !($0 is MKUserLocation) }
        XCTAssertTrue(pinsBeforeRetry.isEmpty)

        // Retry succeeds -> observed store clears error, applies pending focus to STOP_ST_1,
        // and populates actual MKMapView stop pins without any map gesture.
        await fetcher.setShouldFail(false)
        await store.loadIfNeeded(force: true)
        XCTAssertNil(store.loadError)
        XCTAssertEqual(store.stops.count, 2)
        XCTAssertEqual(store.stopsRevision, 1)

        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        hc.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))

        let pinsAfterRetry = mapView.annotations.filter { !($0 is MKUserLocation) }
        XCTAssertTrue(
            pinsAfterRetry.contains { ($0.title ?? nil) == "沙田市中心" },
            "Expected pending focus target pin to appear on MKMapView after retry without gesture"
        )
    }

    private func findSubview<T: UIView>(of type: T.Type, in root: UIView) -> T? {
        if let match = root as? T { return match }
        for child in root.subviews {
            if let found = findSubview(of: type, in: child) { return found }
        }
        return nil
    }
}

private actor MockKMBStopFetcher {
    private var shouldFail = true
    private let payload: Data

    init(payload: Data) {
        self.payload = payload
    }

    func setShouldFail(_ value: Bool) {
        shouldFail = value
    }

    func fetch(_ request: URLRequest) async throws -> (Data, URLResponse) {
        let url = request.url ?? URL(string: "https://data.etabus.gov.hk/v1/transport/kmb/stop")!
        if shouldFail {
            throw URLError(.notConnectedToInternet)
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        return (payload, response)
    }
}
