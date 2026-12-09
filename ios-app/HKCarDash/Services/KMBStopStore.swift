// Local cache + spatial/search index for KMB stops (`/v1/transport/kmb/stop`).
// Fetched once and cached in the app's Caches directory (never committed to git,
// never fetched per pin). Supports bounded visible-region annotation queries and
// same-name-pair-safe lookups by exact KMB stop ID.
import CoreLocation
import Foundation
import MapKit

@MainActor
final class KMBStopStore: ObservableObject {
    typealias Fetcher = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    @Published private(set) var stops: [TransitCatalog.KMBStop] = []
    @Published private(set) var isLoading = false
    @Published private(set) var loadError: String?
    @Published private(set) var lastSyncedAt: Date?
    @Published private(set) var stopsRevision = 0

    private(set) var stopsById: [String: TransitCatalog.KMBStop] = [:]

    private static let endpoint = URL(string: "https://data.etabus.gov.hk/v1/transport/kmb/stop")!
    private static let cacheTTL: TimeInterval = 7 * 24 * 3600
    private var inFlightTask: Task<Void, Never>?
    private let fetcher: Fetcher?
    private let persistToDisk: Bool

    private struct CacheEnvelope: Codable {
        let savedAt: Date
        let stops: [TransitCatalog.KMBStop]
    }

    private var cacheFileURL: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("kmb_stops_v1.json")
    }

    init(fetcher: Fetcher? = nil, persistToDisk: Bool = true) {
        self.fetcher = fetcher
        self.persistToDisk = persistToDisk
        if persistToDisk {
            hydrateFromDisk()
        }
    }

    /// Loads KMB stops from disk cache or network (coalesces concurrent callers).
    func loadIfNeeded(force: Bool = false) async {
        if !force, !stops.isEmpty,
           let synced = lastSyncedAt, Date().timeIntervalSince(synced) < Self.cacheTTL {
            return
        }
        if let existing = inFlightTask {
            await existing.value
            return
        }
        let task = Task { [weak self] in
            guard let self else { return }
            self.isLoading = true
            self.loadError = nil
            defer {
                self.isLoading = false
                self.inFlightTask = nil
            }
            var req = URLRequest(url: Self.endpoint)
            req.timeoutInterval = 20
            do {
                let (data, response): (Data, URLResponse)
                if let fetcher = self.fetcher {
                    (data, response) = try await fetcher(req)
                } else {
                    (data, response) = try await URLSession.shared.data(for: req)
                }
                if Task.isCancelled { return }
                if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                    if self.stops.isEmpty { self.loadError = "無法載入九巴車站名單（HTTP \(http.statusCode)）" }
                    return
                }
                let parsed = TransitCatalog.parseKMBStops(data)
                guard !parsed.isEmpty else {
                    if self.stops.isEmpty { self.loadError = "未能解析九巴車站資料" }
                    return
                }
                self.apply(parsed, syncedAt: Date())
                if self.persistToDisk {
                    self.saveToDisk(parsed)
                }
            } catch {
                if Task.isCancelled { return }
                if self.stops.isEmpty {
                    self.loadError = "暫時未能載入九巴車站名單，請稍後重試"
                }
            }
        }
        inFlightTask = task
        await task.value
    }

    func stop(id: String) -> TransitCatalog.KMBStop? {
        stopsById[id]
    }

    /// Bounded visible-region query for MapKit annotations. Survives degenerate
    /// regions safely and always includes `selectedId` if present in the catalog.
    func stops(
        in region: MKCoordinateRegion,
        maxCount: Int = 220,
        alwaysInclude selectedId: String? = nil
    ) -> [TransitCatalog.KMBStop] {
        guard !stops.isEmpty else { return [] }
        let cLat = region.center.latitude
        let cLng = region.center.longitude
        let dLat = region.span.latitudeDelta
        let dLng = region.span.longitudeDelta
        guard cLat.isFinite, cLng.isFinite, dLat.isFinite, dLng.isFinite,
              dLat > 0, dLng > 0, dLat < 10, dLng < 10 else {
            return []
        }

        let minLat = cLat - dLat * 0.55
        let maxLat = cLat + dLat * 0.55
        let minLng = cLng - dLng * 0.55
        let maxLng = cLng + dLng * 0.55

        var visible: [TransitCatalog.KMBStop] = []
        visible.reserveCapacity(min(maxCount, 256))
        for s in stops {
            if s.lat >= minLat, s.lat <= maxLat, s.long >= minLng, s.long <= maxLng {
                visible.append(s)
            }
        }

        if visible.count > maxCount {
            visible.sort { a, b in
                let da = (a.lat - cLat) * (a.lat - cLat) + (a.long - cLng) * (a.long - cLng)
                let db = (b.lat - cLat) * (b.lat - cLat) + (b.long - cLng) * (b.long - cLng)
                return da < db
            }
            visible = Array(visible.prefix(maxCount))
        }

        if let selectedId,
           let selected = stopsById[selectedId],
           !visible.contains(where: { $0.id == selectedId }) {
            visible.append(selected)
        }
        return visible
    }

    /// Searches KMB stops by Chinese/English/Simplified name or stop ID,
    /// preserving same-name stop pairs as distinct results.
    func searchStops(query: String, limit: Int = 24, excluding excludedIDs: Set<String> = []) -> [TransitCatalog.KMBStop] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return [] }
        var prefixHits: [TransitCatalog.KMBStop] = []
        var containsHits: [TransitCatalog.KMBStop] = []
        for s in stops where !excludedIDs.contains(s.id) {
            if s.nameTc.hasPrefix(q) || s.nameEn.localizedCaseInsensitiveHasPrefix(q) {
                prefixHits.append(s)
            } else if s.nameTc.localizedCaseInsensitiveContains(q)
                || s.nameEn.localizedCaseInsensitiveContains(q)
                || s.nameSc.localizedCaseInsensitiveContains(q)
                || s.id.localizedCaseInsensitiveContains(q) {
                containsHits.append(s)
            }
        }
        let sortRule: (TransitCatalog.KMBStop, TransitCatalog.KMBStop) -> Bool = { a, b in
            if a.nameTc != b.nameTc { return a.nameTc < b.nameTc }
            return a.id < b.id
        }
        prefixHits.sort(by: sortRule)
        containsHits.sort(by: sortRule)
        return Array((prefixHits + containsHits).prefix(limit))
    }

    /// Counts how many stops share the exact same Chinese name (to surface
    /// disambiguating hints for same-name pairs).
    func sameNameCount(for nameTc: String) -> Int {
        stops.reduce(0) { $0 + ($1.nameTc == nameTc ? 1 : 0) }
    }

    /// Injects stops directly (useful for previews and unit tests).
    func apply(_ newStops: [TransitCatalog.KMBStop], syncedAt: Date? = Date()) {
        stops = newStops
        stopsById = Dictionary(uniqueKeysWithValues: newStops.map { ($0.id, $0) })
        lastSyncedAt = syncedAt
        if !newStops.isEmpty {
            loadError = nil
        }
        stopsRevision += 1
    }

    private func hydrateFromDisk() {
        guard let url = cacheFileURL,
              let data = try? Data(contentsOf: url),
              let env = try? JSONDecoder().decode(CacheEnvelope.self, from: data),
              !env.stops.isEmpty else { return }
        apply(env.stops, syncedAt: env.savedAt)
    }

    private func saveToDisk(_ newStops: [TransitCatalog.KMBStop]) {
        guard let url = cacheFileURL else { return }
        let env = CacheEnvelope(savedAt: Date(), stops: newStops)
        guard let data = try? JSONEncoder().encode(env) else { return }
        try? data.write(to: url, options: .atomic)
    }
}

private extension String {
    func localizedCaseInsensitiveHasPrefix(_ prefix: String) -> Bool {
        range(of: prefix, options: [.anchored, .caseInsensitive]) != nil
    }
}
