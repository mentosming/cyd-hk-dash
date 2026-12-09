// 今日 — warm ivory Hong Kong editorial dashboard with a native two-column
// drag-to-reorder grid, persistent compact/wide sizing, direct edit controls,
// and accessible single-column / list rearrangement.
import Combine
import SwiftUI
import UniformTypeIdentifiers
import WidgetKit

struct DashboardView: View {
    @EnvironmentObject var coordinator: DashCoordinator
    @EnvironmentObject var router: Router
    @EnvironmentObject var busAlerts: BusAlertManager
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var now = Date()
    @State private var config = DashboardConfig.current
    @State private var isEditing = false
    @State private var showEditor = false
    @State private var configuringCardID: UUID?
    @State private var activeBusAlertTarget: BusAlertTarget?

    private let clock = Timer.publish(every: 20, on: .main, in: .common).autoconnect()

    private var live: LiveDataStore { coordinator.live }
    private var city: CityDataStore { coordinator.cityData }

    /// Fall back to single column for Accessibility Dynamic Type sizes so
    /// cards remain legible and rearrangement stays effortless.
    private var useSingleColumn: Bool {
        dynamicTypeSize.isAccessibilitySize
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    headerBar

                    if isEditing {
                        editControlsBar
                    }

                    if useSingleColumn {
                        singleColumnFeed
                    } else {
                        twoColumnGrid
                    }

                    AttributionFooter()
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 28)
            }
            .background(Brand.ivory.ignoresSafeArea())
            .environment(\.colorScheme, .light)
            .toolbar(.hidden, for: .navigationBar)
            .refreshable {
                await live.refreshAll(force: true)
                await city.refresh(config: config, force: true)
            }
            .task {
                await live.refreshAll()
                await city.refresh(config: config)
            }
            .onReceive(clock) { t in
                now = t
                Task {
                    await live.refreshJourney()            // throttled to 110 s inside
                    await city.refresh(config: config)     // per-service staleness inside
                }
            }
            .onAppear {
                let latest = DashboardConfig.current
                if latest != config {
                    config = latest
                    Task { await city.refresh(config: latest) }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .dashboardConfigDidChange)) { _ in
                let latest = DashboardConfig.current
                config = latest
                Task { await city.refresh(config: latest) }
            }
            .sheet(isPresented: $showEditor, onDismiss: reloadConfig) {
                DashboardEditorView().environmentObject(coordinator)
            }
            .sheet(item: configuringCardBinding) { card in
                CardQuickConfigureSheet(card: card) { updated in
                    applyCardUpdate(updated)
                }
                .environmentObject(coordinator)
            }
            .sheet(item: $activeBusAlertTarget) { target in
                BusAlertSheet(target: target, manager: busAlerts)
            }
        }
    }

    // MARK: - Header & direct edit controls

    private var headerBar: some View {
        HStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 1) {
                Text(Brand.appDisplayName)
                    .font(Brand.textMedium(12, relativeTo: .caption))
                    .foregroundStyle(Brand.inkMuted)
                Text("今日")
                    .font(Brand.displayHeavy(34, relativeTo: .largeTitle))
                    .foregroundStyle(Brand.ink)
            }
            Spacer()
            HStack(spacing: 10) {
                if isEditing {
                    Button {
                        showEditor = true
                    } label: {
                        Label("清單編排", systemImage: "list.bullet")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Brand.ink)
                            .padding(.horizontal, 12).padding(.vertical, 7)
                            .background(Brand.ivoryCard, in: Capsule())
                            .overlay(Capsule().strokeBorder(Brand.inkBorder.opacity(0.6), lineWidth: 1.2))
                    }
                    .accessibilityLabel("以單欄清單編排卡片")
                }

                Button {
                    withAnimation(.snappy(duration: 0.25)) {
                        isEditing.toggle()
                    }
                } label: {
                    Text(isEditing ? "完成" : "編排")
                        .font(.headline.weight(.bold))
                        .foregroundStyle(isEditing ? .white : Brand.hkTeal)
                        .padding(.horizontal, isEditing ? 14 : 6)
                        .padding(.vertical, 6)
                        .background(isEditing ? Brand.hkTeal : Color.clear, in: Capsule())
                }
                .accessibilityHint(isEditing ? "結束編排模式" : "拖拉排序、調整半寬全寬及新增卡片")
            }
        }
        .padding(.bottom, 2)
    }

    private var editControlsBar: some View {
        HStack(spacing: 10) {
            Menu {
                ForEach(DashKind.addable) { kind in
                    Button {
                        addCard(kind)
                    } label: {
                        Label(kind.displayName, systemImage: kind.systemIcon)
                    }
                }
            } label: {
                Label("加卡片", systemImage: "plus.circle.fill")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(Brand.hkTeal, in: Capsule())
            }

            Text("拖拉排序 · 點闊度切換")
                .font(.caption)
                .foregroundStyle(Brand.inkMuted)
                .lineLimit(1)
                .minimumScaleFactor(0.8)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(Brand.ivoryWarm, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Brand.inkBorder.opacity(0.25), lineWidth: 1)
        )
    }

    // MARK: - Grid & accessible single-column feed

    private var singleColumnFeed: some View {
        LazyVStack(spacing: 14) {
            ForEach(config.cards) { card in
                interactiveCard(card, isCompact: false)
            }
        }
    }

    private var twoColumnGrid: some View {
        let rows = config.gridRows()
        return LazyVStack(spacing: 12) {
            ForEach(rows) { row in
                switch row {
                case .full(let card):
                    interactiveCard(card, isCompact: false)
                case .pair(let left, let right):
                    HStack(alignment: .top, spacing: 12) {
                        interactiveCard(left, isCompact: true)
                            .frame(maxWidth: .infinity)
                        if let right {
                            interactiveCard(right, isCompact: true)
                                .frame(maxWidth: .infinity)
                        } else {
                            Color.clear
                                .frame(maxWidth: .infinity)
                                .accessibilityHidden(true)
                        }
                    }
                }
            }
        }
    }

    private func interactiveCard(_ card: DashCard, isCompact: Bool) -> some View {
        let index = config.cards.firstIndex { $0.id == card.id } ?? 0
        let count = config.cards.count

        return VStack(spacing: 6) {
            if isEditing {
                cardEditChrome(card, index: index, total: count)
            }
            cardView(card, isCompact: isCompact)
        }
        .modifier(EditModeCardModifier(
            isEditing: isEditing,
            cardID: card.id,
            widthDisplayName: card.effectiveWidth.displayName,
            onCommitDrop: { sourceID, targetID in
                withAnimation(.snappy(duration: 0.22)) {
                    if config.moveCard(fromID: sourceID, toID: targetID) {
                        commitConfig(reloadData: false)
                    }
                }
            },
            onMoveBackward: { shiftCard(card.id, by: -1) },
            onMoveForward: { shiftCard(card.id, by: 1) },
            onToggleWidth: { toggleCardWidth(card.id) }
        ))
        .accessibilityAction(named: Text("開啟清單編排")) {
            showEditor = true
        }
    }

    private func cardEditChrome(_ card: DashCard, index: Int, total: Int) -> some View {
        HStack(spacing: 6) {
            Button {
                removeCard(card.id)
            } label: {
                Image(systemName: "minus.circle.fill")
                    .font(.system(size: 16))
                    .foregroundStyle(Brand.vermilion)
            }
            .accessibilityLabel("移除\(card.kind.displayName)")

            Button {
                toggleCardWidth(card.id)
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: card.effectiveWidth == .wide
                          ? "rectangle.split.2x1" : "rectangle.expand.vertical")
                        .font(.system(size: 10, weight: .bold))
                    Text(card.effectiveWidth.displayName)
                        .font(.caption2.weight(.bold))
                }
                .foregroundStyle(Brand.ink)
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(Brand.ivoryCard, in: Capsule())
                .overlay(Capsule().strokeBorder(Brand.inkBorder.opacity(0.5), lineWidth: 1))
            }
            .accessibilityLabel("切換\(card.kind.displayName)闊度，目前\(card.effectiveWidth.displayName)")

            if isConfigurable(card.kind) {
                Button {
                    configuringCardID = card.id
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Brand.hkTeal)
                        .padding(5)
                        .background(Brand.ivoryCard, in: Circle())
                        .overlay(Circle().strokeBorder(Brand.hkTeal.opacity(0.5), lineWidth: 1))
                }
                .accessibilityLabel("設定\(card.kind.displayName)")
            }

            Spacer(minLength: 2)

            Button {
                shiftCard(card.id, by: -1)
            } label: {
                Image(systemName: "chevron.up")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(index > 0 ? Brand.ink : Brand.inkMuted.opacity(0.35))
                    .frame(width: 24, height: 24)
                    .background(Brand.ivoryCard, in: Circle())
            }
            .disabled(index == 0)
            .accessibilityLabel("將\(card.kind.displayName)向前移")

            Button {
                shiftCard(card.id, by: 1)
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(index < total - 1 ? Brand.ink : Brand.inkMuted.opacity(0.35))
                    .frame(width: 24, height: 24)
                    .background(Brand.ivoryCard, in: Circle())
            }
            .disabled(index >= total - 1)
            .accessibilityLabel("將\(card.kind.displayName)向後移")
        }
        .padding(.horizontal, 4)
    }

    // MARK: - Mutations

    private var configuringCardBinding: Binding<DashCard?> {
        Binding(
            get: {
                guard let id = configuringCardID else { return nil }
                return config.cards.first { $0.id == id }
            },
            set: { newValue in
                configuringCardID = newValue?.id
            }
        )
    }

    private func isConfigurable(_ kind: DashKind) -> Bool {
        switch kind {
        case .transit, .carpark, .hospital, .tide: return true
        default: return false
        }
    }

    private func addCard(_ kind: DashKind) {
        var card = DashCard(kind: kind)
        if kind == .tide { card.params["station"] = "QUB"; card.label = "鰂魚涌" }
        withAnimation(.snappy(duration: 0.22)) {
            config.cards.append(card)
            commitConfig(reloadData: true)
        }
        if kind.needsParams {
            configuringCardID = card.id
        }
    }

    private func removeCard(_ id: UUID) {
        withAnimation(.snappy(duration: 0.22)) {
            config.cards.removeAll { $0.id == id }
            commitConfig(reloadData: false)
        }
    }

    private func toggleCardWidth(_ id: UUID) {
        guard isEditing else { return }
        withAnimation(.snappy(duration: 0.22)) {
            if config.toggleWidth(forCardID: id) {
                commitConfig(reloadData: false)
            }
        }
    }

    private func shiftCard(_ id: UUID, by offset: Int) {
        guard isEditing else { return }
        withAnimation(.snappy(duration: 0.22)) {
            if config.moveCard(id: id, by: offset) {
                commitConfig(reloadData: false)
            }
        }
    }

    private func applyCardUpdate(_ updated: DashCard) {
        guard let idx = config.cards.firstIndex(where: { $0.id == updated.id }) else { return }
        config.cards[idx] = updated
        commitConfig(reloadData: true)
    }

    private func commitConfig(reloadData: Bool) {
        config.save()
        WidgetCenter.shared.reloadAllTimelines()
        if reloadData {
            Task { await city.refresh(config: config, force: true) }
        }
    }

    private func reloadConfig() {
        config = DashboardConfig.current
        WidgetCenter.shared.reloadAllTimelines()
        Task { await city.refresh(config: config, force: true) }
    }

    // Observe both stores so @Published changes re-render the whole feed.
    @ViewBuilder
    private func cardView(_ card: DashCard, isCompact: Bool) -> some View {
        let _ = live.journeyFetchedAt   // touch to keep the view subscribed
        let _ = city.lastRefresh
        switch card.kind {
        case .toll:
            TollCard(now: now, holidays: live.holidays, isCompact: isCompact)
        case .harbour:
            HarbourCard(live: live, isCompact: isCompact)
        case .routes:
            RoutesCard(live: live, isCompact: isCompact)
        case .fuel:
            FuelCard(live: live, isCompact: isCompact)
        case .meters:
            MetersCard(isCompact: isCompact) { router.openParkingMap() }
        case .weather:
            WeatherCardView(snapshot: city.weather, isCompact: isCompact)
        case .aqhi:
            AQHICardView(snapshot: city.aqhi, isCompact: isCompact)
        case .tide:
            let station = card.params["station"] ?? "QUB"
            TideCardView(stationName: TideService.stations.first { $0.code == station }?.name ?? station,
                         events: city.tideEvents(station: station), isCompact: isCompact)
        case .holiday:
            HolidayCardView(next: city.nextHoliday, isCompact: isCompact)
        case .hsi:
            HSICardView(snapshot: city.hsi, isCompact: isCompact)
        case .fx:
            FXCardView(rates: city.fx, isCompact: isCompact)
        case .hospital:
            HospitalCardView(name: card.label.isEmpty ? (card.params["hospital"] ?? "") : card.label,
                             band: city.hospitalBand(for: card.params["hospital"] ?? ""),
                             isCompact: isCompact)
        case .transit:
            let lines = card.transitLines.map { line in
                let stopId = line.params["stop"]
                let resolvedStopName = line.stopName
                    ?? stopId.flatMap { coordinator.kmbStopStore.stop(id: $0)?.nameTc }
                return TransitDisplayLine(
                    label: line.label,
                    op: line.params["op"] ?? "kmb",
                    etas: city.transitETAs[line.etaKey],
                    freshness: city.transitFreshness(for: line.etaKey),
                    stopId: stopId,
                    stopName: resolvedStopName,
                    route: line.params["route"],
                    destName: line.destName,
                    dir: line.params["dir"],
                    serviceType: line.params["serviceType"],
                    stopSeq: line.stopSeq)
            }
            TransitCardView(
                lines: lines,
                now: now,
                isCompact: isCompact,
                onConfigure: { configuringCardID = card.id },
                onOpenMapStop: { line in
                    if let stopId = line.stopId, !stopId.isEmpty {
                        router.openBusStop(
                            stopId: stopId,
                            route: line.route,
                            dir: line.dir,
                            serviceType: line.serviceType,
                            stopSeq: line.stopSeq)
                    }
                },
                busAlerts: busAlerts,
                onOpenBusAlert: { target in
                    activeBusAlertTarget = target
                })
        case .trafficNews:
            TrafficNewsCardView(incidents: city.trafficIncidents, isCompact: isCompact)
        case .sushiro:
            SushiroCardView(stores: city.sushiroStores,
                            fetchedAt: city.sushiroFetchedAt,
                            isCompact: isCompact,
                            isEditing: isEditing)
        case .astronomy:
            AstronomyCardView(snapshot: city.astronomy, isCompact: isCompact)
        case .lightning:
            LightningCardView(snapshot: city.lightning, isCompact: isCompact)
        case .carpark:
            let id = card.params["parkId"] ?? ""
            let info = city.carparkInfo(id: id)
            CarparkCardView(name: card.label, vacancy: city.carparkVacancy[id],
                            total: info?.totalSpaces ?? 0, hourlyRate: info?.hourlyRate ?? 0,
                            isCompact: isCompact)
        }
    }
}

// MARK: - Edit-mode-only drag & drop + VoiceOver mutations (commits once on valid drop, no stuck state)

private struct EditModeCardModifier: ViewModifier {
    let isEditing: Bool
    let cardID: UUID
    let widthDisplayName: String
    let onCommitDrop: @MainActor (UUID, UUID) -> Void
    let onMoveBackward: () -> Void
    let onMoveForward: () -> Void
    let onToggleWidth: () -> Void

    @ViewBuilder
    func body(content: Content) -> some View {
        if isEditing {
            content
                .onDrag {
                    NSItemProvider(object: cardID.uuidString as NSString)
                }
                .onDrop(of: [.plainText], delegate: DashboardCardDropDelegate(
                    targetID: cardID,
                    onCommitDrop: onCommitDrop
                ))
                .accessibilityElement(children: .contain)
                .accessibilityAction(named: Text("向前移"), onMoveBackward)
                .accessibilityAction(named: Text("向後移"), onMoveForward)
                .accessibilityAction(named: Text("切換卡片闊度（目前\(widthDisplayName)）"), onToggleWidth)
        } else {
            content
                .accessibilityElement(children: .contain)
        }
    }
}

private struct DashboardCardDropDelegate: DropDelegate {
    let targetID: UUID
    let onCommitDrop: @MainActor (UUID, UUID) -> Void

    func validateDrop(info: DropInfo) -> Bool {
        info.hasItemsConforming(to: [.plainText])
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        guard let provider = info.itemProviders(for: [.plainText]).first else {
            return false
        }
        let target = targetID
        let commit = onCommitDrop
        provider.loadObject(ofClass: NSString.self) { item, _ in
            guard let raw = item as? String,
                  let sourceID = UUID(uuidString: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
                  sourceID != target else {
                return
            }
            Task { @MainActor in
                commit(sourceID, target)
            }
        }
        return true
    }
}

// MARK: - Direct card configuration sheet (reuses existing pickers)

private struct CardQuickConfigureSheet: View {
    @EnvironmentObject var coordinator: DashCoordinator
    @Environment(\.dismiss) private var dismiss
    @State var card: DashCard
    let onSave: (DashCard) -> Void

    var body: some View {
        NavigationStack {
            Group {
                switch card.kind {
                case .transit:
                    TransitLinesEditor(lines: card.transitLines) { newLines in
                        card.transitLines = newLines
                        onSave(card)
                    }
                case .carpark:
                    CarparkPickerView { info in
                        card.params["parkId"] = info.id
                        card.label = String(info.name.prefix(20))
                        onSave(card)
                        dismiss()
                    }
                    .environmentObject(coordinator)
                case .hospital:
                    List {
                        ForEach(HospitalService.hospitals, id: \.self) { name in
                            Button {
                                card.params["hospital"] = name
                                card.label = HospitalService.shortName(name)
                                onSave(card)
                                dismiss()
                            } label: {
                                HStack {
                                    Text(name).foregroundStyle(Brand.ink)
                                    Spacer()
                                    if card.params["hospital"] == name {
                                        Image(systemName: "checkmark").foregroundStyle(Brand.hkTeal)
                                    }
                                }
                            }
                        }
                    }
                    .navigationTitle("揀醫院")
                case .tide:
                    List {
                        ForEach(TideService.stations, id: \.code) { st in
                            Button {
                                card.params["station"] = st.code
                                card.label = st.name
                                onSave(card)
                                dismiss()
                            } label: {
                                HStack {
                                    Text(st.name).foregroundStyle(Brand.ink)
                                    Spacer()
                                    if (card.params["station"] ?? "QUB") == st.code {
                                        Image(systemName: "checkmark").foregroundStyle(Brand.hkTeal)
                                    }
                                }
                            }
                        }
                    }
                    .navigationTitle("揀潮汐站")
                default:
                    EmptyView()
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}

// MARK: - 共用卡片容器

struct Card<Content: View>: View {
    let title: String
    let icon: String
    var trailing: String?
    var isCompact: Bool = false
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: isCompact ? 8 : 11) {
            HStack(spacing: 5) {
                Label(title, systemImage: icon)
                    .font((isCompact ? Font.caption : Font.subheadline).weight(.bold))
                    .foregroundStyle(Brand.hkTeal)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if let t = trailing {
                    Text(t)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(Brand.inkMuted)
                        .lineLimit(1)
                }
            }
            content
        }
        .padding(isCompact ? 12 : 15)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Brand.ivoryCard, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Brand.inkBorder.opacity(0.85), lineWidth: 1.5)
        )
        .shadow(color: Brand.ink.opacity(0.06), radius: 5, x: 0, y: 2)
    }
}

struct AttributionFooter: View {
    var body: some View {
        Text("行車時間、咪錶、泊車：運輸署／data.gov.hk · 天氣、潮汐：天文台 · 空氣：環保署 · 急症室：醫管局 · 油價：消委會 · 假期：1823\n本 App 與政府機構無關，資料僅供參考。")
            .font(.caption2)
            .foregroundStyle(Brand.inkMuted.opacity(0.8))
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.top, 8)
    }
}
