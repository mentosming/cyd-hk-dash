// Render-crash regression tests: host the new v3 screens in a
// UIHostingController and force layout — reproduces "tap → instant crash"
// bugs (missing environment objects, force unwraps, index crashes) without
// a UI test target.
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
}
