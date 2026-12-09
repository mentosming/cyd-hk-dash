// 全部／非九巴巴士站地圖。車站目錄與到站時間走 OperatorBusDirectory，
// 地圖用現有 LandsD WGS84 tiles。冇釘「今日」、冇到站通知。
import CoreLocation
import MapKit
import SwiftUI

struct OperatorBusMapScreen: View {
    /// nil = 全部營辦商。
    var filter: BusOperator?

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var model = OperatorBusMapModel()
    @State private var searchText = ""
    @FocusState private var searchFocused: Bool
    @State private var now = Date()

    private var etaTaskKey: String {
        let op = filter?.rawValue ?? "all"
        return "\(op)|\(model.selected?.id ?? "")|\(model.reloadNonce)|\(scenePhase == .active)"
    }

    var body: some View {
        GeometryReader { geo in
            let sideBySide = horizontalSizeClass == .regular && geo.size.width > geo.size.height
            Group {
                if sideBySide {
                    HStack(spacing: 0) {
                        mapPane.frame(maxWidth: .infinity, maxHeight: .infinity)
                        Divider().overlay(Brand.inkBorder.opacity(0.25))
                        stationPanel
                            .frame(width: min(max(340, geo.size.width * 0.38), 440))
                    }
                } else {
                    VStack(spacing: 0) {
                        mapPane.frame(height: max(220, geo.size.height * 0.42))
                        Divider().overlay(Brand.inkBorder.opacity(0.25))
                        stationPanel
                    }
                }
            }
        }
        .background(Brand.ivory)
        .environment(\.colorScheme, .light)
        .task(id: filter) {
            model.directoryGeneration += 1
            await loadDirectory()
        }
        .task(id: etaTaskKey) {
            if scenePhase == .active { await loadArrivals() }
        }
        .onReceive(Timer.publish(every: 30, on: .main, in: .common).autoconnect()) { now = $0 }
        .onChange(of: filter) { _, _ in
            model.selected = nil
            model.arrivals = []
            model.arrivalError = nil
            model.loadingArrivals = false
            model.focus = nil
            model.focusToken = UUID()
        }
    }

    private var visibleStops: [OperatorBusStop] {
        model.stops.filter { stop in
            guard let filter else { return true }
            return stop.op == filter
        }
    }

    private var trimmedQuery: String { searchText.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var searchHits: [OperatorBusStop] {
        let q = trimmedQuery
        guard !q.isEmpty else { return [] }
        let routeQ = q.uppercased()
        var hits: [OperatorBusStop] = []
        for stop in visibleStops {
            let nameHit = stop.nameZh.localizedCaseInsensitiveContains(q)
                || stop.nameEn.localizedCaseInsensitiveContains(q)
            let routeHit = stop.visits.contains { visit in
                visit.route == routeQ || visit.route.uppercased().hasPrefix(routeQ)
                    || visit.route.localizedCaseInsensitiveContains(q)
                    || visit.destination.localizedCaseInsensitiveContains(q)
            }
            if nameHit || routeHit { hits.append(stop) }
            if hits.count >= 16 { break }
        }
        return hits
    }

    private var mapPane: some View {
        ZStack(alignment: .bottomLeading) {
            OperatorStopMapView(
                stops: visibleStops,
                selectedID: model.selected?.id,
                focus: model.focus,
                focusToken: model.focusToken
            ) { stop in
                select(stop)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("© 地圖資料由地政總署提供")
                    .font(.system(size: 10))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background(.black.opacity(0.55), in: Capsule())
                Link(destination: URL(string: "https://github.com/hkbus/hk-bus-crawling")!) {
                    Text("車站資料：HK Bus Crawling")
                        .font(.system(size: 10))
                        .underline()
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(.black.opacity(0.45), in: Capsule())
                }
            }
            .padding(8)
        }
        .overlay(alignment: .top) {
            VStack(spacing: 6) {
                searchBar
                if !trimmedQuery.isEmpty && (searchFocused || !searchHits.isEmpty) {
                    searchDropdown
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, 8)
        }
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(Brand.inkNavy)
            TextField("站名或路線", text: $searchText)
                .font(Brand.textRegular(14, relativeTo: .subheadline))
                .textFieldStyle(.plain)
                .focused($searchFocused)
                .autocorrectionDisabled()
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                    searchFocused = false
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Brand.inkMuted)
                }
                .accessibilityLabel("清除搜尋")
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(Brand.ivoryCard.opacity(0.97), in: Capsule())
        .overlay(Capsule().strokeBorder(Brand.inkBorder.opacity(0.75), lineWidth: 1.2))
    }

    private var searchDropdown: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if searchHits.isEmpty {
                    Text(model.loadError == nil ? "搵唔到相關車站" : "車站目錄未能載入")
                        .font(Brand.textRegular(13, relativeTo: .footnote))
                        .foregroundStyle(Brand.inkMuted)
                        .padding(12)
                } else {
                    ForEach(searchHits) { stop in
                        Button {
                            searchFocused = false
                            searchText = ""
                            select(stop, focus: true)
                        } label: {
                            HStack(spacing: 8) {
                                Text(stop.op.title)
                                    .font(Brand.textMedium(11, relativeTo: .caption2))
                                    .foregroundStyle(stop.op.identity.ink)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(stop.nameZh.isEmpty ? stop.nameEn : stop.nameZh)
                                        .font(Brand.textMedium(13, relativeTo: .subheadline))
                                        .foregroundStyle(Brand.ink)
                                        .lineLimit(1)
                                    Text(stop.nameEn)
                                        .font(Brand.textRegular(11, relativeTo: .caption2))
                                        .foregroundStyle(Brand.inkMuted)
                                        .lineLimit(1)
                                }
                                Spacer()
                            }
                            .padding(.horizontal, 12).padding(.vertical, 8)
                        }
                        .buttonStyle(.plain)
                        Divider().padding(.leading, 12)
                    }
                }
            }
        }
        .frame(maxHeight: 220)
        .background(Brand.ivoryCard.opacity(0.98), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var stationPanel: some View {
        let identity = (model.selected?.op ?? filter)?.identity
        return VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 10) {
                if let identity, let asset = identity.asset {
                    operatorArt(asset, identity: identity, side: 64)
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(panelTitle)
                        .font(Brand.displayExtraBold(16, relativeTo: .headline))
                        .foregroundStyle(identity?.ink ?? Brand.inkNavy)
                        .lineLimit(2)
                    Text(headerSubtitle)
                        .font(Brand.textMedium(12, relativeTo: .caption))
                        .foregroundStyle(identity?.ink ?? Brand.inkMuted)
                        .lineLimit(2)
                }
                Spacer(minLength: 8)
                Button {
                    if model.selected != nil {
                        model.reloadNonce += 1
                    } else {
                        Task { await loadDirectory(force: true) }
                    }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .foregroundStyle(identity?.ink ?? Brand.inkNavy)
                }
                .disabled(model.loadingDirectory || model.loadingArrivals)
                .accessibilityLabel("重新整理")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(identity?.background ?? Brand.ivoryCard)
            Divider()
            boardBody
            Text("到站時間來源：運輸署／營辦商")
                .font(Brand.textRegular(10, relativeTo: .caption2))
                .foregroundStyle(Brand.inkMuted)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
        }
        .background(Brand.ivoryCard)
    }

    private var panelTitle: String {
        if let stop = model.selected {
            let name = stop.nameZh.isEmpty ? stop.nameEn : stop.nameZh
            return name.isEmpty ? stop.op.title : name
        }
        return filter?.title ?? "全部巴士站"
    }

    private var headerSubtitle: String {
        if let stop = model.selected {
            let english = stop.nameEn
            if english.isEmpty || english == panelTitle { return stop.op.title }
            return "\(stop.op.title) · \(english)"
        }
        return "揀地圖上嘅車站"
    }

    @ViewBuilder
    private var boardBody: some View {
        if let error = model.loadError, model.stops.isEmpty {
            statusBlock(title: "車站目錄暫時載入唔到", detail: error, retry: { Task { await loadDirectory(force: true) } })
        } else if model.loadingDirectory && model.stops.isEmpty {
            ProgressView("載入車站…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.selected == nil {
            statusBlock(title: "揀地圖上嘅車站", detail: "附近可見車站會顯示喺地圖，搜尋站名或路線號都可以。", retry: nil)
        } else if model.loadingArrivals && model.arrivals.isEmpty {
            ProgressView("載入到站時間…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let error = model.arrivalError {
            statusBlock(title: "到站時間暫時讀取唔到", detail: error, retry: { model.reloadNonce += 1 })
        } else if model.arrivals.isEmpty {
            statusBlock(title: "此站暫時未有班次資料", detail: "可能非服務時間，或者呢個營辦商未有即時到站。", retry: { model.reloadNonce += 1 })
        } else {
            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(shownArrivals) { row in
                        arrivalRow(row)
                    }
                }
                .padding(12)
            }
        }
    }

    private var shownArrivals: [OperatorBusArrival] {
        model.arrivals
    }

    private func arrivalRow(_ row: OperatorBusArrival) -> some View {
        let op = model.selected?.op ?? filter ?? .ctb
        let identity = op.identity
        let times = row.eta.filter { $0.timeIntervalSince(now) >= -30 }.prefix(3).map(countdown)
        let primary = times.first
        let secondary = times.dropFirst().joined(separator: "  ·  ")
        let station = panelTitle
        return HStack(alignment: .top, spacing: 10) {
            if let asset = identity.asset {
                operatorArt(asset, identity: identity, side: 68)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(row.route)
                        .font(Brand.displayExtraBold(22, relativeTo: .title2))
                        .foregroundStyle(identity.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    Spacer(minLength: 8)
                    Text(primary ?? "未有時間")
                        .font(Brand.displayExtraBold(22, relativeTo: .title2))
                        .foregroundStyle(identity.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .accessibilityLabel(primary.map { "下一班 \($0)" } ?? "未有到站時間")
                }
                Text(row.destination.isEmpty ? station : row.destination)
                    .font(Brand.textMedium(15, relativeTo: .subheadline))
                    .foregroundStyle(identity.ink)
                    .fixedSize(horizontal: false, vertical: true)
                Text("\(op.title) · \(station)")
                    .font(Brand.textRegular(13, relativeTo: .footnote))
                    .foregroundStyle(identity.ink)
                    .lineLimit(2)
                if !secondary.isEmpty {
                    Text(secondary)
                        .font(Brand.textMedium(14, relativeTo: .subheadline))
                        .foregroundStyle(identity.ink.opacity(0.82))
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel("其後班次 \(secondary)")
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(identity.background, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func operatorArt(_ asset: String, identity: OperatorIdentity, side: CGFloat) -> some View {
        Image(asset)
            .resizable()
            .scaledToFit()
            .padding(6)
            .frame(width: side, height: side)
            .background(Brand.ivoryCard, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(identity.accent, lineWidth: 1.5)
            )
    }

    private func statusBlock(title: String, detail: String, retry: (() -> Void)?) -> some View {
        VStack(spacing: 8) {
            Text(title)
                .font(Brand.textMedium(14, relativeTo: .subheadline))
                .foregroundStyle(Brand.ink)
            Text(detail)
                .font(Brand.textRegular(12, relativeTo: .caption))
                .foregroundStyle(Brand.inkMuted)
                .multilineTextAlignment(.center)
            if let retry {
                Button("重試", action: retry)
                    .font(Brand.textMedium(13, relativeTo: .footnote))
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func select(_ stop: OperatorBusStop, focus: Bool = false) {
        if model.selected?.id != stop.id {
            model.arrivals = []
            model.arrivalError = nil
            model.loadingArrivals = true
            model.selected = stop
        }
        if focus {
            model.focus = CLLocationCoordinate2D(latitude: stop.latitude, longitude: stop.longitude)
            model.focusToken = UUID()
        }
    }

    private func loadDirectory(force: Bool = false) async {
        let generation = model.directoryGeneration
        model.loadingDirectory = true
        model.loadError = nil
        do {
            let loaded = try await OperatorBusDirectory.shared.load(force: force)
            guard !Task.isCancelled, generation == model.directoryGeneration else { return }
            model.stops = loaded
        } catch {
            guard !Task.isCancelled, generation == model.directoryGeneration else { return }
            model.loadError = "請稍後再試。"
        }
        guard !Task.isCancelled, generation == model.directoryGeneration else { return }
        model.loadingDirectory = false
    }

    private func loadArrivals() async {
        guard let stop = model.selected else {
            model.loadingArrivals = false
            return
        }
        let token = model.reloadNonce
        let stopID = stop.id
        let stillCurrent = {
            !Task.isCancelled && model.selected?.id == stopID && model.reloadNonce == token
        }
        model.loadingArrivals = true
        model.arrivalError = nil
        while stillCurrent() {
            do {
                let rows = try await OperatorBusDirectory.shared.fetchArrivals(stop: stop)
                guard stillCurrent() else { return }
                now = Date()
                model.arrivals = rows
                model.arrivalError = nil
            } catch {
                guard stillCurrent() else { return }
                model.arrivalError = "請稍後再試。"
                model.arrivals = []
            }
            model.loadingArrivals = false
            try? await Task.sleep(for: .seconds(30))
        }
    }

    private func countdown(_ date: Date) -> String {
        let minutes = Int(date.timeIntervalSince(now) / 60)
        if minutes <= 0 { return "即將" }
        if minutes >= 60 { return "\(minutes / 60)小時\(minutes % 60)分" }
        return "\(minutes)分鐘"
    }

}

struct OperatorIdentity {
    var background: Color
    var accent: Color
    var ink: Color
    var asset: String?
}

extension BusOperator {
    var identity: OperatorIdentity {
        switch self {
        case .kmb:
            return OperatorIdentity(background: Color(red: 1, green: 0.93, blue: 0.93), accent: Brand.kmbRed, ink: Color(red: 0.45, green: 0.05, blue: 0.07), asset: nil)
        case .ctb:
            return OperatorIdentity(background: Color(hex: 0xFFF2CC), accent: Color(hex: 0xD19603), ink: Color(hex: 0x553700), asset: "OperatorCitybus")
        case .lwb:
            return OperatorIdentity(background: Color(hex: 0xFFE6D3), accent: Color(hex: 0xD85A00), ink: Color(hex: 0x752900), asset: "OperatorLongWin")
        case .nlb:
            return OperatorIdentity(background: Color(hex: 0xDDF5F6), accent: Color(hex: 0x007783), ink: Color(hex: 0x00444B), asset: "OperatorLantao")
        case .mtrBus:
            return OperatorIdentity(background: Color(hex: 0xF4E5F0), accent: Color(hex: 0xA33D6F), ink: Color(hex: 0x622345), asset: "OperatorMtrBus")
        case .gmb:
            return OperatorIdentity(background: Color(hex: 0xDFF4E4), accent: Color(hex: 0x198348), ink: Color(hex: 0x125736), asset: "OperatorMinibus")
        }
    }
}

private extension Color {
    init(hex: UInt32) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255)
    }
}

private final class OperatorBusMapModel: ObservableObject {
    @Published var stops: [OperatorBusStop] = []
    @Published var selected: OperatorBusStop?
    @Published var arrivals: [OperatorBusArrival] = []
    @Published var loadingDirectory = false
    @Published var loadingArrivals = false
    @Published var loadError: String?
    @Published var arrivalError: String?
    @Published var reloadNonce = 0
    @Published var directoryGeneration = 0
    @Published var focus: CLLocationCoordinate2D?
    @Published var focusToken = UUID()
}

private struct OperatorStopMapView: UIViewRepresentable {
    var stops: [OperatorBusStop]
    var selectedID: String?
    var focus: CLLocationCoordinate2D?
    var focusToken: UUID
    var onSelect: (OperatorBusStop) -> Void

    func makeCoordinator() -> Coord {
        Coord(onSelect: onSelect)
    }

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView()
        map.delegate = context.coordinator
        map.pointOfInterestFilter = .excludingAll
        map.showsUserLocation = true
        for overlay in HKBasemap.overlays() {
            map.addOverlay(overlay, level: .aboveRoads)
        }
        map.setRegion(MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: 22.3193, longitude: 114.1694),
            latitudinalMeters: 1800,
            longitudinalMeters: 1800), animated: false)
        context.coordinator.map = map
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        context.coordinator.onSelect = onSelect
        context.coordinator.stops = stops
        context.coordinator.selectedID = selectedID
        if context.coordinator.lastFocus != focusToken {
            context.coordinator.lastFocus = focusToken
            if let focus {
                map.setRegion(MKCoordinateRegion(center: focus, latitudinalMeters: 700, longitudinalMeters: 700), animated: true)
            }
        }
        context.coordinator.sync(map)
        context.coordinator.refreshTints(map)
    }

    final class Coord: NSObject, MKMapViewDelegate {
        var onSelect: (OperatorBusStop) -> Void
        var stops: [OperatorBusStop] = []
        var selectedID: String?
        weak var map: MKMapView?
        var lastFocus: UUID?
        private var shown = Set<String>()

        init(onSelect: @escaping (OperatorBusStop) -> Void) {
            self.onSelect = onSelect
        }

        func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
            sync(mapView)
        }

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if let tile = overlay as? MKTileOverlay {
                return MKTileOverlayRenderer(tileOverlay: tile)
            }
            return MKOverlayRenderer(overlay: overlay)
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            guard let ann = annotation as? Pin else { return nil }
            let view = mapView.dequeueReusableAnnotationView(withIdentifier: "op-stop")
                ?? MKMarkerAnnotationView(annotation: ann, reuseIdentifier: "op-stop")
            view.annotation = ann
            if let marker = view as? MKMarkerAnnotationView {
                marker.glyphImage = UIImage(systemName: "bus.fill")
                marker.markerTintColor = tint(for: ann)
                marker.clusteringIdentifier = nil
            }
            return view
        }

        func mapView(_ mapView: MKMapView, didSelect view: MKAnnotationView) {
            guard let ann = view.annotation as? Pin else { return }
            onSelect(ann.stop)
            mapView.deselectAnnotation(ann, animated: false)
            refreshTints(mapView)
        }

        func refreshTints(_ map: MKMapView) {
            for case let ann as Pin in map.annotations {
                guard let marker = map.view(for: ann) as? MKMarkerAnnotationView else { continue }
                marker.markerTintColor = tint(for: ann)
            }
        }

        private func tint(for ann: Pin) -> UIColor {
            ann.stop.id == selectedID ? UIColor(Brand.inkNavy) : UIColor(ann.stop.op.identity.accent)
        }

        func sync(_ map: MKMapView) {
            let region = map.region
            let center = CLLocation(latitude: region.center.latitude, longitude: region.center.longitude)
            let latPad = region.span.latitudeDelta / 2
            let lonPad = region.span.longitudeDelta / 2
            var inside = stops.filter { stop in
                abs(stop.latitude - region.center.latitude) <= latPad
                    && abs(stop.longitude - region.center.longitude) <= lonPad
            }
            inside.sort {
                center.distance(from: CLLocation(latitude: $0.latitude, longitude: $0.longitude))
                    < center.distance(from: CLLocation(latitude: $1.latitude, longitude: $1.longitude))
            }
            if inside.count > 140 { inside = Array(inside.prefix(140)) }
            if let selectedID, let selected = stops.first(where: { $0.id == selectedID }),
               !inside.contains(where: { $0.id == selectedID }) {
                inside.append(selected)
            }
            let ids = Set(inside.map(\.id))
            let stale = map.annotations.compactMap { $0 as? Pin }.filter { !ids.contains($0.stop.id) }
            if !stale.isEmpty { map.removeAnnotations(stale) }
            let fresh = inside.filter { !shown.contains($0.id) }
            map.addAnnotations(fresh.map { Pin(stop: $0) })
            shown = ids
        }
    }

    final class Pin: NSObject, MKAnnotation {
        let stop: OperatorBusStop
        var coordinate: CLLocationCoordinate2D {
            CLLocationCoordinate2D(latitude: stop.latitude, longitude: stop.longitude)
        }
        var title: String? { stop.nameZh.isEmpty ? stop.nameEn : stop.nameZh }
        init(stop: OperatorBusStop) { self.stop = stop }
    }
}
