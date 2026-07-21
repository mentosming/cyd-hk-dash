// Polls a watched Sushiro store's queue and fires a local notification when the
// user's ticket is within `threshold` of being called. Polls while the app is
// active; a BGAppRefresh task (registered in HKCarDashApp) covers the background.
import Foundation
import BackgroundTasks
import UserNotifications

@MainActor
final class SushiroWatcher: ObservableObject {
    static let bgTaskId = "com.kmai.hkcardash.sushiro.refresh"

    @Published private(set) var watch: SushiroWatch?
    @Published private(set) var calledNumber: Int?   // latest number being called
    @Published private(set) var storeWait: Int?      // picked store's predicted wait

    private let svc = SushiroService()

    init() { watch = SushiroWatch.current }

    /// Tickets between the user and being seated (nil when not tracking a ticket).
    var remaining: Int? {
        guard let w = watch, w.isTracking, let c = calledNumber else { return nil }
        return max(0, w.myNumber - c)
    }

    func setWatch(_ w: SushiroWatch?) {
        if var w {
            w.notified = false            // re-arm on any change
            watch = w; w.save()
        } else {
            watch = nil; SushiroWatch.clear()
        }
        Task { await poll() }
    }

    /// One poll cycle: refresh the store wait, and if tracking a ticket, the
    /// called number → maybe notify. Safe to call from foreground or background.
    func poll() async {
        guard let w = watch else { return }
        await svc.refreshIfStale()
        storeWait = svc.store(id: w.storeId)?.waitMinutes

        guard w.isTracking else { return }
        let called = await svc.fetchCalledNumber(storeId: w.storeId)
        calledNumber = called
        guard w.notifyEnabled, !w.notified, let c = called else { return }
        let left = w.myNumber - c
        if left >= 0 && left <= w.threshold {
            fireNotification(remaining: left, store: w.storeName)
            var updated = w; updated.notified = true
            watch = updated; updated.save()
        }
    }

    private func fireNotification(remaining: Int, store: String) {
        let content = UNMutableNotificationContent()
        content.title = "壽司郎 · 就到你喇！"
        content.body = remaining == 0
            ? "\(store) 已經叫到你個號，快啲入座！"
            : "\(store) 仲差 \(remaining) 個號就到你，準備埋位。"
        content.sound = .default
        content.interruptionLevel = .timeSensitive
        let req = UNNotificationRequest(identifier: "sushiro-\(store)-\(remaining)",
                                        content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }

    static func requestNotifyPermission() {
        UNUserNotificationCenter.current()
            .requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    // MARK: background refresh

    /// Ask iOS to wake us in ~10 min to poll again (best-effort timing).
    func scheduleBackgroundRefresh() {
        guard watch?.notifyEnabled == true else { return }
        let req = BGAppRefreshTaskRequest(identifier: Self.bgTaskId)
        req.earliestBeginDate = Date(timeIntervalSinceNow: 10 * 60)
        try? BGTaskScheduler.shared.submit(req)
    }
}
