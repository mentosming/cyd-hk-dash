// A user's Sushiro queue watch: which store they picked, their ticket number,
// and how close (in tickets) to notify. Persisted in the App Group so the card,
// the watcher and any background refresh all read the same thing.
import Foundation

struct SushiroWatch: Codable, Equatable {
    var storeId: Int
    var storeName: String
    var myNumber: Int = 0          // 0 = just tracking the store's wait, no ticket
    var threshold: Int = 3         // notify when (myNumber − called) ≤ this
    var notifyEnabled: Bool = false
    var notified: Bool = false     // already fired for this ticket (avoid repeats)

    var isTracking: Bool { myNumber > 0 }

    private static let key = "sushiroWatch"

    static var current: SushiroWatch? {
        guard let d = AppGroup.defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(SushiroWatch.self, from: d)
    }
    func save() {
        if let d = try? JSONEncoder().encode(self) { AppGroup.defaults.set(d, forKey: Self.key) }
    }
    static func clear() { AppGroup.defaults.removeObject(forKey: key) }
}
