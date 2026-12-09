// 九巴巴士站地圖 + 站牌面板（香港有格 Phase A）
// - Native MapKit + existing LandsD CSDI tiles & attribution
// - Bounded visible KMB stop pins (cached `/v1/transport/kmb/stop`, zero per-pin network)
// - Per-selected `/v1/transport/kmb/stop-eta/{id}` with cancellable loading
// - Routes grouped strictly by route + direction + serviceType + stop seq/ID
// - Ordered route stops via `/route-stop/{route}/{outbound|inbound}/{serviceType}` (no fake road polyline)
// - Responsive layout: iPad regular landscape side-by-side, narrow/portrait map above station panel
import CoreLocation
import MapKit
import SwiftUI
import WidgetKit

extension Notification.Name {
    static let dashboardConfigDidChange = Notification.Name("hkYauGakDashboardConfigDidChange")
}

// MARK: - Bus Map Screen

struct BusMapScreen: View {
    @EnvironmentObject var coordinator: DashCoordinator
    @EnvironmentObject var router: Router
    @EnvironmentObject var busAlerts: BusAlertManager
    @ObservedObject var stopStore: KMBStopStore
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @StateObject private var model = BusMapModel()
    @State private var searchText = ""
    @State private var routeVariants: [TransitCatalog.KMBRouteVariant] = []
    @State private var longWinOnlyStopIDs = Set<String>()
    @State private var routesLoaded = false
    @State private var activeRouteSheet: RouteStopsSheetTarget?
    @State private var activeAlertTarget: BusAlertTarget?
    @State private var dashboardConfig = DashboardConfig.current
    @State private var toastMessage: String?
    @State private var now = Date()
    @FocusState private var searchFocused: Bool

    private var etaTaskKey: String {
        "\(model.selectedStop?.id ?? "")#\(model.etaReloadNonce)"
    }

    var body: some View {
        NavigationStack {
            GeometryReader { geo in
                let isSideBySide = horizontalSizeClass == .regular && geo.size.width > geo.size.height
                Group {
                    if isSideBySide {
                        HStack(spacing: 0) {
                            mapPane
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                            Divider().overlay(Brand.inkBorder.opacity(0.25))
                            stationPanel
                                .frame(width: min(max(360, geo.size.width * 0.40), 440))
                                .frame(maxHeight: .infinity)
                        }
                    } else {
                        VStack(spacing: 0) {
                            mapPane
                                .frame(height: max(230, geo.size.height * 0.44))
                            Divider().overlay(Brand.inkBorder.opacity(0.25))
                            stationPanel
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                }
            }
            .background(Brand.ivory)
            .environment(\.colorScheme, .light)
            .navigationTitle("九巴巴士站")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Text("九巴巴士站")
                        .font(Brand.displayExtraBold(17, relativeTo: .headline))
                        .foregroundStyle(Brand.inkNavy)
                        .lineLimit(1)
                        .accessibilityAddTraits(.isHeader)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        if model.selectedStop != nil {
                            model.etaReloadNonce += 1
                        } else {
                            Task { await reloadStops(force: true) }
                        }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .foregroundStyle(Brand.kmbRed)
                    }
                    .disabled(model.isLoadingETA || stopStore.isLoading)
                    .accessibilityLabel("重新整理巴士到站時間")
                }
            }
            .overlay(alignment: .bottom) {
                if let toastMessage {
                    Text(toastMessage)
                        .font(Brand.textMedium(13, relativeTo: .footnote))
                        .foregroundStyle(Brand.ivoryCard)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Brand.inkNavy, in: Capsule())
                        .shadow(color: Brand.ink.opacity(0.18), radius: 6, x: 0, y: 2)
                        .padding(.bottom, 14)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .task {
                dashboardConfig = DashboardConfig.current
                await reloadStops(force: false)
                if !routesLoaded {
                    routeVariants = await TransitCatalog.kmbRouteVariants()
                    routesLoaded = true
                }
            }
            .task(id: etaTaskKey) {
                await loadSelectedStopETAsLoop()
            }
            .task {
                guard let stops = try? await OperatorBusDirectory.shared.load(), !Task.isCancelled else { return }
                let kmb = Set(stops.lazy.filter { $0.op == .kmb }.map(\.providerID))
                let longWin = Set(stops.lazy.filter { $0.op == .lwb }.map(\.providerID))
                longWinOnlyStopIDs = longWin.subtracting(kmb)
            }
            .onChange(of: router.busFocusRequest) { _, _ in
                applyPendingBusFocusIfReady()
            }
            .onChange(of: stopStore.stopsRevision) { _, newRevision in
                model.stopsRevision = max(model.stopsRevision + 1, newRevision)
                applyPendingBusFocusIfReady()
            }
            .onAppear {
                dashboardConfig = DashboardConfig.current
                applyPendingBusFocusIfReady()
            }
            .sheet(item: $activeRouteSheet) { target in
                KMBRouteStopsSheet(
                    target: target,
                    stopsById: stopStore.stopsById
                ) { pickedStop in
                    activeRouteSheet = nil
                    selectAndFocusStop(pickedStop, highlightRoute: target.route)
                }
            }
            .sheet(item: $activeAlertTarget) { target in
                BusAlertSheet(target: target, manager: busAlerts)
            }
        }
    }

    // MARK: - Map Pane

    private var mapPane: some View {
        ZStack(alignment: .bottomLeading) {
            BusStopMapView(model: model, stopStore: stopStore, excludedStopIDs: longWinOnlyStopIDs)

            // Lands Department attribution — required by CSDI map API terms
            HStack {
                Text("© 地圖資料由地政總署提供")
                    .font(.system(size: 10))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background(.black.opacity(0.55), in: Capsule())
                Spacer()
                if stopStore.isLoading {
                    HStack(spacing: 5) {
                        ProgressView().controlSize(.mini).tint(.white)
                        Text("載入車站中…").font(.system(size: 10)).foregroundStyle(.white)
                    }
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(.black.opacity(0.6), in: Capsule())
                }
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 8)
        }
        .overlay(alignment: .top) {
            VStack(spacing: 6) {
                searchBar
                if shouldShowSearchDropdown {
                    searchDropdown
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, 8)
        }
        .overlay(alignment: .center) {
            if model.tooZoomedOut && !shouldShowSearchDropdown {
                Label("放大地圖睇九巴巴士站", systemImage: "plus.magnifyingglass")
                    .font(Brand.textMedium(12, relativeTo: .footnote))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .background(.black.opacity(0.65), in: Capsule())
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.18), value: model.tooZoomedOut)
    }

    // MARK: - Search Bar & Results (KMB Stop Names + Routes)

    private var trimmedQuery: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var matchingRoutes: [TransitCatalog.KMBRouteVariant] {
        let q = trimmedQuery.uppercased()
        guard !q.isEmpty else { return [] }
        var prefix: [TransitCatalog.KMBRouteVariant] = []
        var contains: [TransitCatalog.KMBRouteVariant] = []
        for v in routeVariants where !BusOperator.isLongWinRoute(v.route) {
            if v.route == q || v.route.hasPrefix(q) {
                prefix.append(v)
            } else if v.destTC.localizedCaseInsensitiveContains(trimmedQuery)
                || v.origTC.localizedCaseInsensitiveContains(trimmedQuery) {
                contains.append(v)
            }
        }
        return Array((prefix + contains).prefix(8))
    }

    private var matchingStops: [TransitCatalog.KMBStop] {
        guard !trimmedQuery.isEmpty else { return [] }
        return stopStore.searchStops(query: trimmedQuery, limit: 12, excluding: longWinOnlyStopIDs)
    }

    private var shouldShowSearchDropdown: Bool {
        !trimmedQuery.isEmpty && (searchFocused || !matchingRoutes.isEmpty || !matchingStops.isEmpty)
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(Brand.kmbRed)
            TextField("搜尋九巴站名或路線（如 1A、尖沙咀）", text: $searchText)
                .font(Brand.textRegular(14, relativeTo: .subheadline))
                .textFieldStyle(.plain)
                .foregroundStyle(Brand.ink)
                .submitLabel(.search)
                .focused($searchFocused)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.characters)
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                    searchFocused = false
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(Brand.inkMuted)
                }
                .accessibilityLabel("清除搜尋")
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(Brand.ivoryCard.opacity(0.97), in: Capsule())
        .overlay(Capsule().strokeBorder(Brand.inkBorder.opacity(0.75), lineWidth: 1.3))
        .shadow(color: Brand.ink.opacity(0.08), radius: 4, x: 0, y: 2)
    }

    private var searchDropdown: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if matchingRoutes.isEmpty && matchingStops.isEmpty {
                    Text(stopStore.isLoading ? "載入車站資料中…" : "搵唔到相關九巴路線或車站")
                        .font(Brand.textRegular(13, relativeTo: .footnote))
                        .foregroundStyle(Brand.inkMuted)
                        .padding(12)
                } else {
                    if !matchingRoutes.isEmpty {
                        sectionHeader("九巴路線（點選睇途經車站）")
                        ForEach(matchingRoutes) { v in
                            Button {
                                searchFocused = false
                                activeRouteSheet = RouteStopsSheetTarget(
                                    route: v.route,
                                    dir: v.bound,
                                    serviceType: v.serviceType,
                                    destTc: v.destTC,
                                    highlightStopId: model.selectedStop?.id,
                                    highlightSeq: nil)
                            } label: {
                                HStack(spacing: 8) {
                                    Text(v.route)
                                        .font(Brand.displayHeavy(14, relativeTo: .subheadline))
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 8).padding(.vertical, 3)
                                        .background(Brand.kmbRed, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text("往 \(v.destTC)")
                                            .font(Brand.textMedium(13, relativeTo: .subheadline))
                                            .foregroundStyle(Brand.ink)
                                            .lineLimit(1)
                                        Text("\(v.origTC) → \(v.destTC)" + (v.serviceType != "1" ? " · 特別班 \(v.serviceType)" : ""))
                                            .font(Brand.textRegular(11, relativeTo: .caption2))
                                            .foregroundStyle(Brand.inkMuted)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    Image(systemName: "list.bullet")
                                        .font(.caption)
                                        .foregroundStyle(Brand.inkMuted)
                                }
                                .padding(.horizontal, 12).padding(.vertical, 8)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            Divider().padding(.leading, 12)
                        }
                    }

                    if !matchingStops.isEmpty {
                        sectionHeader("九巴車站（同名站會以編號區分）")
                        ForEach(matchingStops) { s in
                            let dupCount = stopStore.sameNameCount(for: s.nameTc)
                            Button {
                                searchFocused = false
                                searchText = ""
                                selectAndFocusStop(s)
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "mappin.circle.fill")
                                        .foregroundStyle(Brand.kmbRed)
                                    VStack(alignment: .leading, spacing: 1) {
                                        HStack(spacing: 5) {
                                            Text(s.nameTc)
                                                .font(Brand.textMedium(13, relativeTo: .subheadline))
                                                .foregroundStyle(Brand.ink)
                                                .lineLimit(1)
                                            if dupCount > 1 {
                                                Text("#\(s.shortCode)")
                                                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                                                    .foregroundStyle(Brand.kmbRed)
                                                    .padding(.horizontal, 5).padding(.vertical, 1)
                                                    .background(Brand.stationPink, in: Capsule())
                                            }
                                        }
                                        Text(s.nameEn.isEmpty
                                             ? String(format: "%.4f, %.4f", s.lat, s.long)
                                             : s.nameEn)
                                            .font(Brand.textRegular(11, relativeTo: .caption2))
                                            .foregroundStyle(Brand.inkMuted)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                }
                                .padding(.horizontal, 12).padding(.vertical, 8)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            Divider().padding(.leading, 12)
                        }
                    }
                }
            }
        }
        .frame(maxHeight: 240)
        .background(Brand.ivoryCard.opacity(0.98), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Brand.inkBorder.opacity(0.55), lineWidth: 1.2)
        )
        .shadow(color: Brand.ink.opacity(0.12), radius: 6, x: 0, y: 3)
    }

    private func sectionHeader(_ text: String) -> some View {
        Text(text)
            .font(Brand.textMedium(11, relativeTo: .caption2))
            .foregroundStyle(Brand.inkMuted)
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .padding(.bottom, 4)
    }

    // MARK: - Station Board Panel

    private var stationPanel: some View {
        VStack(spacing: 0) {
            if let stop = model.selectedStop {
                selectedStopHeader(stop)
                Divider().overlay(Brand.stationPinkBorder.opacity(0.4))
                selectedStopRoutesBody(stop)
            } else {
                emptySelectionPanel
            }
        }
        .background(Brand.stationPink.opacity(0.55))
    }

    private func selectedStopHeader(_ stop: TransitCatalog.KMBStop) -> some View {
        let freshness = currentStopFreshness
        let isStale = freshness.isStale(now: now)
        let dupCount = stopStore.sameNameCount(for: stop.nameTc)

        return HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Image(systemName: "bus.fill")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Brand.kmbRed)
                    Text(stop.nameTc)
                        .font(Brand.displayExtraBold(18, relativeTo: .headline))
                        .foregroundStyle(Brand.ink)
                        .lineLimit(2)
                }
                HStack(spacing: 6) {
                    if !stop.nameEn.isEmpty {
                        Text(stop.nameEn)
                            .font(Brand.textRegular(11, relativeTo: .caption2))
                            .foregroundStyle(Brand.inkMuted)
                            .lineLimit(1)
                    }
                    if dupCount > 1 {
                        Text("站碼 \(stop.shortCode)")
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Brand.kmbRed)
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(Brand.ivoryCard, in: Capsule())
                    }
                }
            }

            Spacer(minLength: 4)

            VStack(alignment: .trailing, spacing: 4) {
                if model.isLoadingETA {
                    HStack(spacing: 4) {
                        ProgressView().controlSize(.mini)
                        Text("更新中")
                            .font(Brand.textMedium(11, relativeTo: .caption2))
                            .foregroundStyle(Brand.inkMuted)
                    }
                } else {
                    Text(freshness.appStatusText(now: now))
                        .font(Brand.textMedium(11, relativeTo: .caption2))
                        .foregroundStyle(isStale ? Brand.ink : Brand.inkMuted)
                        .padding(.horizontal, isStale ? 7 : 0)
                        .padding(.vertical, isStale ? 2 : 0)
                        .background(isStale ? Brand.sunTop : Color.clear, in: Capsule())
                }

                Button {
                    model.etaReloadNonce += 1
                } label: {
                    Label("更新", systemImage: "arrow.clockwise")
                        .font(Brand.textMedium(11, relativeTo: .caption2))
                        .foregroundStyle(Brand.kmbRed)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(Brand.stationPink)
    }

    @ViewBuilder
    private func selectedStopRoutesBody(_ stop: TransitCatalog.KMBStop) -> some View {
        if model.isLoadingETA && model.stopBoard == nil {
            VStack(spacing: 10) {
                ProgressView()
                Text("載入此站九巴路線與到站時間…")
                    .font(Brand.textRegular(13, relativeTo: .subheadline))
                    .foregroundStyle(Brand.inkMuted)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let board = model.stopBoard, !board.routes.isEmpty {
            let dupRoutes = duplicateRouteCounts(board.routes)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(board.routes) { item in
                            let membershipKey = BusMapModel.membershipKey(stopId: stop.id, branch: item.branch)
                            routeBoardRow(
                                stop: stop,
                                item: item,
                                showBranchDisambiguator: (dupRoutes[item.branch.route] ?? 0) > 1,
                                isUniqueAtStop: model.isProvenUniqueAtStop(stopId: stop.id, branch: item.branch),
                                isResolvingMembership: model.resolvingMembershipKeys.contains(membershipKey),
                                isHighlighted: model.matchesHighlight(item.branch))
                            .id(item.id)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                }
                .onChange(of: board.routes.map(\.id)) { _, _ in
                    if let matched = board.routes.first(where: { model.matchesHighlight($0.branch) }) {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            proxy.scrollTo(matched.id, anchor: .top)
                        }
                    }
                }
                .onAppear {
                    if let matched = board.routes.first(where: { model.matchesHighlight($0.branch) }) {
                        proxy.scrollTo(matched.id, anchor: .top)
                    }
                }
            }
        } else {
            VStack(spacing: 8) {
                Image(systemName: "bus")
                    .font(.title2)
                    .foregroundStyle(Brand.inkMuted)
                Text(model.etaLoadFailed ? "暫時未能讀取此站到站資料" : "此站暫時未有九巴班次資料")
                    .font(Brand.textMedium(14, relativeTo: .subheadline))
                    .foregroundStyle(Brand.ink)
                Text("可能正值非服務時段或網絡暫時不穩，可點右上角重試。")
                    .font(Brand.textRegular(12, relativeTo: .caption))
                    .foregroundStyle(Brand.inkMuted)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func duplicateRouteCounts(_ routes: [KMBStopBoardRoute]) -> [String: Int] {
        var counts: [String: Int] = [:]
        for r in routes { counts[r.branch.route, default: 0] += 1 }
        return counts
    }

    private func routeBoardRow(
        stop: TransitCatalog.KMBStop,
        item: KMBStopBoardRoute,
        showBranchDisambiguator: Bool,
        isUniqueAtStop: Bool,
        isResolvingMembership: Bool,
        isHighlighted: Bool
    ) -> some View {
        let alreadyAdded = dashboardConfig.containsKMBChoice(
            stopId: stop.id,
            route: item.branch.route,
            dir: item.branch.dir,
            serviceType: item.branch.serviceType,
            seq: item.branch.seq > 0 ? item.branch.seq : nil,
            isUniqueAtStop: isUniqueAtStop)

        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 10) {
                // Tap route header to inspect ordered stops via /route-stop/{route}/{dir}/{serviceType}
                Button {
                    activeRouteSheet = RouteStopsSheetTarget(
                        route: item.branch.route,
                        dir: item.branch.dir,
                        serviceType: item.branch.serviceType,
                        destTc: item.destTc,
                        highlightStopId: stop.id,
                        highlightSeq: item.branch.seq > 0 ? item.branch.seq : nil)
                } label: {
                    HStack(alignment: .center, spacing: 9) {
                        Text(item.branch.route)
                            .font(Brand.displayHeavy(18, relativeTo: .headline))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .background(Brand.kmbRed, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(Brand.inkBorder.opacity(0.45), lineWidth: 1)
                            )

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 4) {
                                Text(item.destTc.isEmpty ? "目的地待定" : "往 \(item.destTc)")
                                    .font(Brand.displayExtraBold(15, relativeTo: .subheadline))
                                    .foregroundStyle(Brand.ink)
                                    .lineLimit(1)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(Brand.inkMuted)
                            }
                            HStack(spacing: 5) {
                                if item.branch.serviceType != "1" {
                                    branchChip("特別班 \(item.branch.serviceType)")
                                }
                                if showBranchDisambiguator {
                                    branchChip(item.branch.dir == "I" ? "回程" : "去程")
                                    if item.branch.seq > 0 {
                                        branchChip("第 \(item.branch.seq) 站")
                                    }
                                }
                            }
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("點選查看此路線所有途經車站")

                Spacer(minLength: 4)

                etaSummaryColumn(item)
            }

            HStack(spacing: 8) {
                Button {
                    activeRouteSheet = RouteStopsSheetTarget(
                        route: item.branch.route,
                        dir: item.branch.dir,
                        serviceType: item.branch.serviceType,
                        destTc: item.destTc,
                        highlightStopId: stop.id,
                        highlightSeq: item.branch.seq > 0 ? item.branch.seq : nil)
                } label: {
                    Label("途經車站", systemImage: "list.number")
                        .font(Brand.textMedium(12, relativeTo: .caption))
                        .foregroundStyle(Brand.ink)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(Brand.ivoryWarm, in: Capsule())
                        .overlay(Capsule().strokeBorder(Brand.inkBorder.opacity(0.28), lineWidth: 1))
                }
                .buttonStyle(.plain)

                Spacer()

                if let alertTarget = BusAlertTarget.from(stop: stop, item: item) {
                    BusAlertBellButton(target: alertTarget, manager: busAlerts) {
                        activeAlertTarget = alertTarget
                    }
                }

                Button {
                    handleAddRouteTap(stop: stop, item: item)
                } label: {
                    Label(alreadyAdded ? "已在今日" : "加到今日",
                          systemImage: alreadyAdded ? "checkmark.circle.fill" : "plus.circle.fill")
                        .font(Brand.textMedium(12, relativeTo: .caption))
                        .foregroundStyle(alreadyAdded ? Brand.hkTeal : .white)
                        .padding(.horizontal, 11).padding(.vertical, 5)
                        .background(alreadyAdded ? Brand.hkTealLight : Brand.kmbRed, in: Capsule())
                        .overlay(
                            Capsule().strokeBorder(
                                alreadyAdded ? Brand.hkTeal.opacity(0.5) : Brand.inkBorder.opacity(0.35),
                                lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
                .disabled(isResolvingMembership)
                .accessibilityLabel(alreadyAdded
                    ? "\(item.branch.route)往\(item.destTc)已經喺今日首頁"
                    : "將\(item.branch.route)往\(item.destTc)加到今日首頁")
            }
        }
        .padding(12)
        .background(Brand.ivoryCard, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(isHighlighted ? Brand.kmbRed : Brand.inkBorder.opacity(0.55),
                              lineWidth: isHighlighted ? 2 : 1.2)
        )
    }

    private func branchChip(_ text: String) -> some View {
        Text(text)
            .font(Brand.textMedium(10, relativeTo: .caption2))
            .foregroundStyle(Brand.kmbRed)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(Brand.stationPink, in: Capsule())
    }

    @ViewBuilder
    private func etaSummaryColumn(_ item: KMBStopBoardRoute) -> some View {
        VStack(alignment: .trailing, spacing: 3) {
            if let first = item.etas.first {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    if first.isScheduled {
                        Text("原定")
                            .font(Brand.textMedium(10, relativeTo: .caption2))
                            .foregroundStyle(Brand.ink)
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(Brand.sunTop, in: Capsule())
                    }
                    primaryETAText(first)
                }

                let rest = Array(item.etas.dropFirst().prefix(2))
                if !rest.isEmpty {
                    Text(rest.map(secondaryETAPhrase).joined(separator: " · "))
                        .font(Brand.textRegular(11, relativeTo: .caption2))
                        .foregroundStyle(Brand.inkMuted)
                        .lineLimit(1)
                } else if !first.remarkTc.isEmpty && !first.isScheduled {
                    Text(first.remarkTc)
                        .font(Brand.textRegular(10, relativeTo: .caption2))
                        .foregroundStyle(Brand.inkMuted)
                        .lineLimit(1)
                }
            } else if item.hadExpiredOnly {
                Text("班次資料已過期")
                    .font(Brand.textMedium(12, relativeTo: .caption))
                    .foregroundStyle(Brand.inkMuted)
            } else {
                Text("暫無資料")
                    .font(Brand.textMedium(13, relativeTo: .caption))
                    .foregroundStyle(Brand.inkMuted)
            }
        }
    }

    @ViewBuilder
    private func primaryETAText(_ eta: KMBETAItem) -> some View {
        switch eta.minutes {
        case DashProtocol.etaArriving:
            Text("即將到達")
                .font(Brand.displayHeavy(16, relativeTo: .subheadline))
                .foregroundStyle(Brand.kmbRed)
        case DashProtocol.etaNoService:
            Text(eta.remarkTc.isEmpty ? "尾班已開" : eta.remarkTc)
                .font(Brand.textMedium(13, relativeTo: .caption))
                .foregroundStyle(Brand.inkMuted)
                .lineLimit(1)
        case DashProtocol.etaNA:
            Text(eta.isScheduled ? "原定班次" : (eta.remarkTc.isEmpty ? "暫無資料" : eta.remarkTc))
                .font(Brand.textMedium(13, relativeTo: .caption))
                .foregroundStyle(Brand.inkMuted)
                .lineLimit(1)
        default:
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text("\(eta.minutes)")
                    .font(Brand.displayHeavy(24, relativeTo: .title3))
                    .monospacedDigit()
                    .foregroundStyle(eta.isScheduled ? Brand.inkMuted : Brand.ink)
                Text("分")
                    .font(Brand.textMedium(12, relativeTo: .caption))
                    .foregroundStyle(Brand.inkMuted)
            }
        }
    }

    private func secondaryETAPhrase(_ eta: KMBETAItem) -> String {
        let prefix = eta.isScheduled ? "原定" : ""
        switch eta.minutes {
        case DashProtocol.etaArriving: return "\(prefix)即到"
        case DashProtocol.etaNoService: return "尾班"
        case DashProtocol.etaNA: return eta.isScheduled ? "原定班次" : "--"
        default: return "\(prefix)\(eta.minutes)分"
        }
    }

    private var emptySelectionPanel: some View {
        VStack(spacing: 10) {
            Image("ArrivalBus")
                .resizable()
                .scaledToFit()
                .frame(height: 54)
                .accessibilityHidden(true)
            Text("點選地圖上嘅九巴車站")
                .font(Brand.displayExtraBold(17, relativeTo: .headline))
                .foregroundStyle(Brand.ink)
            Text("或喺上方搜尋站名／路線編號，即可查看該站所有路線、方向與實時到站時間。")
                .font(Brand.textRegular(13, relativeTo: .footnote))
                .foregroundStyle(Brand.inkMuted)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 28)
            if let err = stopStore.loadError {
                Text(err)
                    .font(Brand.textMedium(12, relativeTo: .caption))
                    .foregroundStyle(Brand.vermilion)
                    .padding(.top, 4)
                Button("重試載入車站") {
                    Task { await reloadStops(force: true) }
                }
                .buttonStyle(.borderedProminent)
                .tint(Brand.kmbRed)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.vertical, 16)
    }

    // MARK: - Actions & Scoped Cancellable ETA Loading

    private var currentStopFreshness: TransitFreshness {
        TransitFreshness(
            fetchedAt: model.stopBoard?.sourceTimestamp ?? model.stopBoard?.fetchedAt,
            isFallbackCache: false,
            loadAttempted: !model.isLoadingETA)
    }

    private func reloadStops(force: Bool) async {
        await stopStore.loadIfNeeded(force: force)
        model.stopsRevision = max(model.stopsRevision + 1, stopStore.stopsRevision)
        applyPendingBusFocusIfReady()
    }

    private func selectAndFocusStop(
        _ stop: TransitCatalog.KMBStop,
        highlightRoute: String? = nil,
        highlightDir: String? = nil,
        highlightServiceType: String? = nil,
        highlightSeq: Int? = nil
    ) {
        model.selectedStop = stop
        model.highlightedRoute = highlightRoute?.uppercased()
        if let route = highlightRoute, !route.isEmpty {
            model.highlightedBranch = BusMapModel.HighlightedBranch(
                route: route.uppercased(),
                dir: highlightDir?.uppercased(),
                serviceType: highlightServiceType,
                seq: highlightSeq)
        } else {
            model.highlightedBranch = nil
        }
        model.focusRequest = MapFocus(lat: stop.lat, lng: stop.long)
    }

    private func applyPendingBusFocusIfReady() {
        guard let req = router.busFocusRequest, req.token != router.handledBusFocusToken else { return }
        guard let stop = stopStore.stop(id: req.stopId) else { return }
        router.handledBusFocusToken = req.token
        selectAndFocusStop(
            stop,
            highlightRoute: req.route,
            highlightDir: req.dir,
            highlightServiceType: req.serviceType,
            highlightSeq: req.stopSeq)
    }

    private func loadSelectedStopETAsLoop() async {
        guard let stop = model.selectedStop else {
            model.stopBoard = nil
            model.isLoadingETA = false
            model.etaLoadFailed = false
            return
        }
        let stopId = stop.id
        model.stopBoard = nil
        model.etaLoadFailed = false

        while !Task.isCancelled {
            model.isLoadingETA = true
            let currentNow = Date()
            let fetched = await TransitService.fetchKMBStopBoard(stopId: stopId, now: currentNow)
            if Task.isCancelled { return }
            now = Date()
            if let fetched {
                let routes = fetched.routes.filter { row in
                    !BusOperator.isLongWinRoute(row.branch.route) || model.matchesHighlight(row.branch)
                }
                model.stopBoard = KMBStopBoardSnapshot(
                    stopId: fetched.stopId, routes: routes, sourceTimestamp: fetched.sourceTimestamp,
                    fetchedAt: fetched.fetchedAt)
                model.etaLoadFailed = false
                model.isLoadingETA = false
                await resolveCandidateMemberships(stopId: stopId, routes: routes)
                if Task.isCancelled { return }
            } else {
                if model.stopBoard == nil {
                    model.etaLoadFailed = true
                }
                model.isLoadingETA = false
            }
            try? await Task.sleep(for: .seconds(30))
        }
    }

    /// Resolves official `/route-stop/` membership ONLY for board rows that have a saved
    /// renumbering candidate on Today (never prefetches every route on the board blindly).
    @MainActor
    private func resolveCandidateMemberships(stopId: String, routes: [KMBStopBoardRoute]) async {
        var checkedKeys = Set<String>()
        for item in routes {
            if Task.isCancelled || model.selectedStop?.id != stopId { return }
            let seq = item.branch.seq > 0 ? item.branch.seq : nil
            guard dashboardConfig.hasRenumberingCandidate(
                stopId: stopId,
                route: item.branch.route,
                dir: item.branch.dir,
                serviceType: item.branch.serviceType,
                seq: seq
            ) else { continue }

            let key = BusMapModel.membershipKey(stopId: stopId, branch: item.branch)
            guard checkedKeys.insert(key).inserted else { continue }
            if let existing = model.canonicalMemberships[key], existing != .unknown {
                continue
            }

            let membership = await TransitCatalog.kmbStopVisitMembership(
                stopId: stopId,
                route: item.branch.route,
                dir: item.branch.dir,
                serviceType: item.branch.serviceType)
            if Task.isCancelled || model.selectedStop?.id != stopId { return }
            if membership != .unknown {
                model.canonicalMemberships[key] = membership
            }
        }
    }

    private func handleAddRouteTap(stop: TransitCatalog.KMBStop, item: KMBStopBoardRoute) {
        let key = BusMapModel.membershipKey(stopId: stop.id, branch: item.branch)
        let seq = item.branch.seq > 0 ? item.branch.seq : nil
        let cfg = DashboardConfig.current
        let needsCanonicalCheck = cfg.hasRenumberingCandidate(
            stopId: stop.id,
            route: item.branch.route,
            dir: item.branch.dir,
            serviceType: item.branch.serviceType,
            seq: seq)
            && (model.canonicalMemberships[key] == nil || model.canonicalMemberships[key] == .unknown)

        guard needsCanonicalCheck else {
            addRouteToToday(
                stop: stop,
                item: item,
                isUniqueAtStop: model.isProvenUniqueAtStop(stopId: stop.id, branch: item.branch))
            return
        }

        guard !model.resolvingMembershipKeys.contains(key) else { return }
        model.resolvingMembershipKeys.insert(key)
        Task { @MainActor in
            defer { model.resolvingMembershipKeys.remove(key) }
            let membership = await TransitCatalog.kmbStopVisitMembership(
                stopId: stop.id,
                route: item.branch.route,
                dir: item.branch.dir,
                serviceType: item.branch.serviceType)
            if membership != .unknown {
                model.canonicalMemberships[key] = membership
            }
            addRouteToToday(
                stop: stop,
                item: item,
                isUniqueAtStop: model.isProvenUniqueAtStop(stopId: stop.id, branch: item.branch))
        }
    }

    private func addRouteToToday(stop: TransitCatalog.KMBStop,
                                 item: KMBStopBoardRoute,
                                 isUniqueAtStop: Bool) {
        var cfg = DashboardConfig.current
        let result = cfg.upsertKMBTransitCard(
            stopId: stop.id,
            stopName: stop.nameTc,
            route: item.branch.route,
            dir: item.branch.dir,
            serviceType: item.branch.serviceType,
            destTc: item.destTc,
            seq: item.branch.seq > 0 ? item.branch.seq : nil,
            isUniqueAtStop: isUniqueAtStop)
        cfg.save()
        dashboardConfig = cfg
        WidgetCenter.shared.reloadAllTimelines()
        NotificationCenter.default.post(name: .dashboardConfigDidChange, object: nil)
        Task { await coordinator.cityData.refresh(config: cfg, force: true) }

        let msg: String
        switch result {
        case .added:
            msg = "已將 \(item.branch.route)（\(stop.nameTc)）加到「今日」"
        case .updatedExisting:
            msg = "已更新「今日」現有嘅 \(item.branch.route) 站牌"
        case .alreadyExists:
            msg = "\(item.branch.route)（\(stop.nameTc)）已經喺「今日」"
        }
        showToast(msg)
    }

    private func showToast(_ text: String) {
        withAnimation(.easeInOut(duration: 0.2)) {
            toastMessage = text
        }
        Task {
            try? await Task.sleep(for: .seconds(2.2))
            if toastMessage == text {
                withAnimation(.easeInOut(duration: 0.2)) {
                    toastMessage = nil
                }
            }
        }
    }
}

// MARK: - Ordered Route Stops Sheet (`/route-stop/{route}/{outbound|inbound}/{serviceType}`)

private struct RouteStopsSheetTarget: Identifiable {
    let route: String
    let dir: String
    let serviceType: String
    let destTc: String
    let highlightStopId: String?
    let highlightSeq: Int?

    var id: String { "\(route)|\(dir)|\(serviceType)|\(highlightStopId ?? "")" }
}

private struct KMBRouteStopsSheet: View {
    let target: RouteStopsSheetTarget
    let stopsById: [String: TransitCatalog.KMBStop]
    let onSelectStop: (TransitCatalog.KMBStop) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var stops: [TransitCatalog.KMBRouteStop] = []
    @State private var loading = true

    var body: some View {
        NavigationStack {
            Group {
                if loading && stops.isEmpty {
                    VStack(spacing: 10) {
                        ProgressView()
                        Text("載入途經車站…")
                            .font(Brand.textRegular(13, relativeTo: .subheadline))
                            .foregroundStyle(Brand.inkMuted)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if stops.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.title2)
                            .foregroundStyle(Brand.inkMuted)
                        Text("未能載入此路線車站名單")
                            .font(Brand.textMedium(14, relativeTo: .subheadline))
                            .foregroundStyle(Brand.ink)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        Section {
                            ForEach(stops) { item in
                                let isCurrent = isHighlighted(item)
                                Button {
                                    if let stop = item.stop {
                                        onSelectStop(stop)
                                    }
                                } label: {
                                    HStack(spacing: 12) {
                                        Text("\(item.seq)")
                                            .font(Brand.displayExtraBold(13, relativeTo: .caption))
                                            .monospacedDigit()
                                            .foregroundStyle(isCurrent ? .white : Brand.kmbRed)
                                            .frame(width: 28, height: 28)
                                            .background(isCurrent ? Brand.kmbRed : Brand.stationPink, in: Circle())

                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(item.displayName)
                                                .font(Brand.textMedium(15, relativeTo: .body))
                                                .foregroundStyle(Brand.ink)
                                            if let en = item.stop?.nameEn, !en.isEmpty {
                                                Text(en)
                                                    .font(Brand.textRegular(11, relativeTo: .caption2))
                                                    .foregroundStyle(Brand.inkMuted)
                                                    .lineLimit(1)
                                            }
                                        }

                                        Spacer()

                                        if isCurrent {
                                            Text("目前車站")
                                                .font(Brand.textMedium(11, relativeTo: .caption2))
                                                .foregroundStyle(Brand.kmbRed)
                                                .padding(.horizontal, 7).padding(.vertical, 3)
                                                .background(Brand.stationPink, in: Capsule())
                                        }
                                    }
                                    .padding(.vertical, 2)
                                }
                                .disabled(item.stop == nil)
                            }
                        } header: {
                            HStack(spacing: 8) {
                                Text(target.route)
                                    .font(Brand.displayHeavy(14, relativeTo: .subheadline))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 8).padding(.vertical, 2)
                                    .background(Brand.kmbRed, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                                Text("往 \(target.destTc)")
                                    .font(Brand.displayExtraBold(14, relativeTo: .subheadline))
                                    .foregroundStyle(Brand.ink)
                                if target.serviceType != "1" {
                                    Text("特別班 \(target.serviceType)")
                                        .font(Brand.textMedium(11, relativeTo: .caption2))
                                        .foregroundStyle(Brand.kmbRed)
                                }
                            }
                            .textCase(nil)
                        } footer: {
                            Text("點選任何車站即可跳轉至地圖並查看該站實時班次。")
                        }
                    }
                }
            }
            .navigationTitle("途經車站")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("完成") { dismiss() }
                }
            }
            .task {
                loading = true
                stops = await TransitCatalog.kmbRouteStops(
                    route: target.route,
                    dir: target.dir,
                    serviceType: target.serviceType,
                    stopsById: stopsById)
                loading = false
            }
        }
        .environment(\.colorScheme, .light)
    }

    private func isHighlighted(_ item: TransitCatalog.KMBRouteStop) -> Bool {
        if let seq = target.highlightSeq, seq > 0 {
            return item.stopId == target.highlightStopId && item.seq == seq
        }
        return item.stopId == target.highlightStopId
    }
}

// MARK: - Bus Map State Model

@MainActor
final class BusMapModel: ObservableObject {
    struct HighlightedBranch: Equatable {
        let route: String
        let dir: String?
        let serviceType: String?
        let seq: Int?
    }

    @Published var selectedStop: TransitCatalog.KMBStop?
    @Published var highlightedRoute: String?
    @Published var highlightedBranch: HighlightedBranch?
    @Published var stopBoard: KMBStopBoardSnapshot?
    @Published var isLoadingETA = false
    @Published var etaLoadFailed = false
    @Published var etaReloadNonce = 0
    @Published var tooZoomedOut = false
    @Published var stopsRevision = 0
    @Published var focusRequest: MapFocus?
    @Published var canonicalMemberships: [String: KMBStopVisitMembership] = [:]
    @Published var resolvingMembershipKeys: Set<String> = []

    func matchesHighlight(_ branch: KMBBranchKey) -> Bool {
        guard let target = highlightedBranch else {
            return highlightedRoute == branch.route
        }
        guard branch.route == target.route else { return false }
        if let dir = target.dir, !dir.isEmpty, branch.dir != dir { return false }
        if let st = target.serviceType, !st.isEmpty, branch.serviceType != st { return false }
        if let seq = target.seq, seq > 0, branch.seq > 0, branch.seq != seq { return false }
        return true
    }

    static func membershipKey(stopId: String, branch: KMBBranchKey) -> String {
        "\(stopId)|\(branch.route)|\(branch.dir)|\(branch.serviceType)"
    }

    /// True ONLY when official `TransitCatalog.kmbRouteStops(route:dir:serviceType:)`
    /// proved single-visit membership for this exact `stopId` and branch.
    func isProvenUniqueAtStop(stopId: String, branch: KMBBranchKey) -> Bool {
        guard let membership = canonicalMemberships[Self.membershipKey(stopId: stopId, branch: branch)],
              case .unique(let canonicalSeq) = membership else {
            return false
        }
        return branch.seq <= 0 || canonicalSeq == branch.seq
    }
}

// MARK: - MapKit Native Bridge (LandsD Tiles + Bounded Visible KMB Stop Annotations)

private final class KMBStopAnnotation: NSObject, MKAnnotation {
    let stop: TransitCatalog.KMBStop
    var isSelectedStop: Bool = false

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: stop.lat, longitude: stop.long)
    }
    var title: String? { stop.nameTc }
    var subtitle: String? { stop.nameEn.isEmpty ? nil : stop.nameEn }

    init(stop: TransitCatalog.KMBStop) {
        self.stop = stop
    }
}

private struct BusStopMapView: UIViewRepresentable {
    static let maxVisibleWidthM: CLLocationDistance = 4_500
    static let maxVisibleStops = 220

    @ObservedObject var model: BusMapModel
    @ObservedObject var stopStore: KMBStopStore
    var excludedStopIDs: Set<String>

    func makeCoordinator() -> Coord {
        Coord(model: model, stopStore: stopStore)
    }

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView()
        map.delegate = context.coordinator
        map.showsUserLocation = true
        map.pointOfInterestFilter = .excludingAll
        map.overrideUserInterfaceStyle = .light

        for overlay in HKBasemap.overlays() {
            map.addOverlay(overlay, level: .aboveRoads)
        }

        map.register(BusStopPinView.self, forAnnotationViewWithReuseIdentifier: BusStopPinView.reuseID)
        map.register(BusStopClusterView.self,
                     forAnnotationViewWithReuseIdentifier: MKMapViewDefaultClusterAnnotationViewReuseIdentifier)

        map.setRegion(MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: 22.3193, longitude: 114.1694),
            latitudinalMeters: 1_800,
            longitudinalMeters: 1_800), animated: false)

        context.coordinator.map = map
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        let exclusionsChanged = context.coordinator.excludedStopIDs != excludedStopIDs
        context.coordinator.excludedStopIDs = excludedStopIDs
        let focused = context.coordinator.applyFocusIfNeeded()
        context.coordinator.applyStopsIfChanged(skipSync: focused, force: exclusionsChanged)
        context.coordinator.applySelectionStyleIfChanged(skipSync: focused)
    }

    final class Coord: NSObject, MKMapViewDelegate {
        let model: BusMapModel
        let stopStore: KMBStopStore
        var excludedStopIDs = Set<String>()
        weak var map: MKMapView?

        private var shownIDs = Set<String>()
        private var lastStopsRevision = -1
        private var lastStoreRevision = -1
        private var lastSelectedStopID: String?
        private var lastFocusToken: UUID?

        init(model: BusMapModel, stopStore: KMBStopStore) {
            self.model = model
            self.stopStore = stopStore
        }

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if let tile = overlay as? MKTileOverlay {
                return MKTileOverlayRenderer(tileOverlay: tile)
            }
            return MKOverlayRenderer(overlay: overlay)
        }

        func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
            syncAnnotations(in: mapView)
        }

        func applyStopsIfChanged(skipSync: Bool = false, force: Bool = false) {
            let modelRev = model.stopsRevision
            let storeRev = stopStore.stopsRevision
            guard (force || lastStopsRevision != modelRev || lastStoreRevision != storeRev), let map else { return }
            lastStopsRevision = modelRev
            lastStoreRevision = storeRev
            if !skipSync {
                syncAnnotations(in: map)
            }
        }

        func applySelectionStyleIfChanged(skipSync: Bool = false) {
            let currentID = model.selectedStop?.id
            guard currentID != lastSelectedStopID, let map else { return }
            lastSelectedStopID = currentID
            if !skipSync {
                syncAnnotations(in: map)
            }
            for case let ann as KMBStopAnnotation in map.annotations {
                let isSelected = ann.stop.id == currentID
                ann.isSelectedStop = isSelected
                if let view = map.view(for: ann) as? BusStopPinView {
                    view.apply(ann)
                }
            }
        }

        @discardableResult
        func applyFocusIfNeeded() -> Bool {
            guard let f = model.focusRequest, f.token != lastFocusToken, let map else { return false }
            lastFocusToken = f.token
            let target = MKCoordinateRegion(
                center: CLLocationCoordinate2D(latitude: f.lat, longitude: f.lng),
                latitudinalMeters: 700,
                longitudinalMeters: 700)
            map.setRegion(target, animated: true)
            syncAnnotations(in: map, regionOverride: target)
            return true
        }

        private func syncAnnotations(in map: MKMapView, regionOverride: MKCoordinateRegion? = nil) {
            guard !stopStore.stops.isEmpty else { return }
            let region = regionOverride ?? map.region
            let widthM: CLLocationDistance
            if let override = regionOverride {
                widthM = override.span.longitudeDelta * 111_320 * cos(override.center.latitude * .pi / 180)
            } else {
                widthM = map.visibleMapRect.width
                    * MKMetersPerMapPointAtLatitude(region.center.latitude)
            }
            let tooWide = !widthM.isFinite || widthM > BusStopMapView.maxVisibleWidthM
            if model.tooZoomedOut != tooWide {
                let model = self.model
                Task { @MainActor in
                    if model.tooZoomedOut != tooWide {
                        model.tooZoomedOut = tooWide
                    }
                }
            }

            let selectedID = model.selectedStop?.id
            let targetStops: [TransitCatalog.KMBStop]
            if tooWide {
                if let selectedID, let s = stopStore.stop(id: selectedID) {
                    targetStops = [s]
                } else {
                    targetStops = []
                }
            } else {
                targetStops = stopStore.stops(
                    in: region,
                    maxCount: BusStopMapView.maxVisibleStops,
                    alwaysInclude: selectedID).filter { $0.id == selectedID || !excludedStopIDs.contains($0.id) }
            }

            let targetIDs = Set(targetStops.map(\.id))
            let existing = map.annotations.compactMap { $0 as? KMBStopAnnotation }
            let stale = existing.filter { !targetIDs.contains($0.stop.id) }
            if !stale.isEmpty { map.removeAnnotations(stale) }

            let toAdd = targetStops.filter { !shownIDs.contains($0.id) }
            if !toAdd.isEmpty {
                let anns = toAdd.map { stop -> KMBStopAnnotation in
                    let ann = KMBStopAnnotation(stop: stop)
                    ann.isSelectedStop = (stop.id == selectedID)
                    return ann
                }
                map.addAnnotations(anns)
            }
            shownIDs = targetIDs
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            if let stopAnn = annotation as? KMBStopAnnotation {
                let view = mapView.dequeueReusableAnnotationView(
                    withIdentifier: BusStopPinView.reuseID, for: stopAnn) as! BusStopPinView
                view.apply(stopAnn)
                return view
            }
            if let cluster = annotation as? MKClusterAnnotation {
                let view = mapView.dequeueReusableAnnotationView(
                    withIdentifier: MKMapViewDefaultClusterAnnotationViewReuseIdentifier,
                    for: cluster) as! BusStopClusterView
                view.apply(cluster)
                return view
            }
            return nil
        }

        func mapView(_ mapView: MKMapView, didSelect view: MKAnnotationView) {
            if let stopAnn = view.annotation as? KMBStopAnnotation {
                if model.selectedStop?.id != stopAnn.stop.id {
                    model.selectedStop = stopAnn.stop
                    model.highlightedRoute = nil
                    model.highlightedBranch = nil
                }
            } else if let cluster = view.annotation as? MKClusterAnnotation {
                mapView.showAnnotations(cluster.memberAnnotations, animated: true)
            }
        }
    }
}

private final class BusStopPinView: MKAnnotationView {
    static let reuseID = "kmbStop"
    private let iconView = UIImageView()

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        canShowCallout = false
        collisionMode = .circle
        iconView.contentMode = .scaleAspectFit
        iconView.image = UIImage(systemName: "bus.fill")
        iconView.tintColor = .white
        addSubview(iconView)
        layer.borderColor = UIColor.white.cgColor
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.28
        layer.shadowRadius = 2
        layer.shadowOffset = CGSize(width: 0, height: 1)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func prepareForReuse() {
        super.prepareForReuse()
        clusteringIdentifier = "kmbStop"
        displayPriority = .defaultHigh
    }

    func apply(_ ann: KMBStopAnnotation) {
        annotation = ann
        let selected = ann.isSelectedStop
        let size: CGFloat = selected ? 32 : 22
        frame = CGRect(x: 0, y: 0, width: size, height: size)
        layer.cornerRadius = size / 2
        layer.borderWidth = selected ? 2.5 : 1.5
        backgroundColor = selected ? UIColor(Brand.inkNavy) : UIColor(Brand.kmbRed)
        let inset: CGFloat = selected ? 6 : 4
        iconView.frame = bounds.insetBy(dx: inset, dy: inset)
        clusteringIdentifier = selected ? nil : "kmbStop"
        displayPriority = selected ? .required : .defaultHigh
        zPriority = selected ? .max : .defaultUnselected
    }
}

private final class BusStopClusterView: MKAnnotationView {
    private let label = UILabel()

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        frame = CGRect(x: 0, y: 0, width: 32, height: 32)
        layer.cornerRadius = 16
        layer.borderWidth = 2
        layer.borderColor = UIColor.white.cgColor
        backgroundColor = UIColor(Brand.kmbRed)
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.28
        layer.shadowRadius = 2
        layer.shadowOffset = CGSize(width: 0, height: 1)
        collisionMode = .circle
        label.font = .systemFont(ofSize: 12, weight: .heavy)
        label.textColor = .white
        label.textAlignment = .center
        label.frame = bounds
        addSubview(label)
        displayPriority = .defaultHigh
    }

    required init?(coder: NSCoder) { fatalError() }

    func apply(_ cluster: MKClusterAnnotation) {
        annotation = cluster
        label.text = "\(cluster.memberAnnotations.count)"
    }
}
