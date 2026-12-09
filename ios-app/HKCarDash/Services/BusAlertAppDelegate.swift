// UIApplicationDelegate + UNUserNotificationCenterDelegate bridge for APNs token
// registration, foreground presentation, and cold/warm notification tap routing.
// Preserves all existing deep links (cyddash://, hkcardash://) and Sushiro local notifications.
import UIKit
import UserNotifications

@MainActor
final class BusAlertRouteBuffer {
    private weak var attachedRouter: Router?
    private var pendingFocusRequest: Router.BusStopFocusRequest?

    func attachRouter(_ router: Router) {
        attachedRouter = router
        if let pending = pendingFocusRequest {
            pendingFocusRequest = nil
            router.openBusStop(request: pending)
        }
    }

    func enqueueOrDeliverFocus(_ request: Router.BusStopFocusRequest) {
        if let router = attachedRouter {
            router.openBusStop(request: request)
        } else {
            pendingFocusRequest = request
        }
    }
}

final class BusAlertAppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    @MainActor static let sharedRouteBuffer = BusAlertRouteBuffer()

    @MainActor
    static func attachRouter(_ router: Router) {
        sharedRouteBuffer.attachRouter(router)
    }

    @MainActor
    static func enqueueOrDeliverFocus(_ request: Router.BusStopFocusRequest) {
        sharedRouteBuffer.enqueueOrDeliverFocus(request)
    }

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        Task { @MainActor in
            await BusAlertManager.shared.registerForRemoteNotificationsIfAlreadyAuthorized()
        }
        return true
    }

    func application(
        _ application: UIApplication,
        didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
    ) {
        let tokenHex = deviceToken.map { String(format: "%02x", $0) }.joined()
        Task { @MainActor in
            BusAlertManager.shared.didReceiveAPNsDeviceToken(tokenHex)
        }
    }

    func application(
        _ application: UIApplication,
        didFailToRegisterForRemoteNotificationsWithError error: Error
    ) {
        Task { @MainActor in
            BusAlertManager.shared.didFailToRegisterForRemoteNotifications(error)
        }
    }

    // MARK: - UNUserNotificationCenterDelegate

    static func foregroundPresentationOptions(
        for parseResult: BusAlertNotificationPayload.ParseResult
    ) -> UNNotificationPresentationOptions {
        switch parseResult {
        case .valid, .ignored:
            return [.banner, .list, .sound]
        case .expired, .malformed:
            return []
        }
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        let userInfo = notification.request.content.userInfo
        let parseResult = BusAlertNotificationPayload.parse(userInfo: userInfo)
        switch parseResult {
        case .valid(let payload):
            Task { @MainActor in
                BusAlertManager.shared.markAlertSent(alertId: payload.alertId)
            }
        case .expired(let alertId):
            Task { @MainActor in
                BusAlertManager.shared.markAlertExpired(alertId: alertId)
            }
        case .malformed, .ignored:
            break
        }
        completionHandler(Self.foregroundPresentationOptions(for: parseResult))
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let userInfo = response.notification.request.content.userInfo
        switch BusAlertNotificationPayload.parse(userInfo: userInfo) {
        case .valid(let payload):
            let request = payload.focusRequest
            Task { @MainActor in
                BusAlertManager.shared.markAlertSent(alertId: payload.alertId)
                Self.enqueueOrDeliverFocus(request)
            }
        case .expired(let alertId):
            // Drop expired notification taps without navigating to stale state.
            Task { @MainActor in
                BusAlertManager.shared.markAlertExpired(alertId: alertId)
            }
        case .malformed, .ignored:
            break
        }
        completionHandler()
    }
}
