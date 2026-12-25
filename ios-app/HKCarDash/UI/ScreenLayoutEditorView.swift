// 版面編排 — the widget picker for the CYD-DASH display: arrange up to 6
// pages, each holding 3 small cards or 1 full-page card. Every change is
// saved to the App Group and pushed to the board immediately (v3 firmware).
import SwiftUI

struct ScreenLayoutEditorView: View {
    @EnvironmentObject var coordinator: DashCoordinator
    @State private var layout = ScreenLayout.load() ?? .defaultLayout()
    @State private var previewPortrait = false
    @State private var pushedAt: Date?

    private var previewHeight: CGFloat { previewPortrait ? 380 : 210 }

    var body: some View {
        List {
            Section {
                Picker("預覽方向", selection: $previewPortrait) {
                    Text("橫向").tag(false)
                    Text("直向").tag(true)
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                BoardPreviewView(layoutOverride: layout,
                                 orientationOverride: previewPortrait ? .portrait : .landscape)
                    .environmentObject(coordinator)
                    .frame(height: previewHeight)
                    .frame(maxWidth: .infinity)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.black)
            } header: {
                Text("ESP 預覽（顯示屏實時效果）")
            } footer: {
                Text("預覽方向淨係睇效果；要真正改板方向去「畫面方向」設定。")
            }

            Section {
                Button {
                    coordinator.screenConfigChanged()
                    pushedAt = Date()
                } label: {
                    Label(coordinator.deviceProtoV3 ? "推上 ESP 顯示屏" : "未連接顯示屏",
                          systemImage: "arrow.up.circle.fill")
                        .frame(maxWidth: .infinity)
                        .font(.headline)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!coordinator.deviceProtoV3)
                .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
            } footer: {
                if let pushedAt {
                    Text("已推送（\(pushedAt.formatted(date: .omitted, time: .standard))）— 改動平時亦會自動推送。")
                } else {
                    Text("改動平時會自動推送；連唔到或者重連後可以撳呢度手動重推。")
                }
            }

            if coordinator.hasPairedDevice && !coordinator.deviceProtoV3 {
                Section {
                    Label("顯示屏 firmware 係 v2 — 更新 firmware 先會套用自訂版面（改動會先儲存喺手機）",
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.callout).foregroundStyle(Brand.amber)
                }
            }

            Section {
                ForEach(layout.pages) { page in
                    NavigationLink {
                        PageEditorView(layout: $layout, pageID: page.id, commit: commit)
                            .environmentObject(coordinator)
                    } label: {
                        pageRow(page)
                    }
                }
                .onMove { from, to in
                    layout.pages.move(fromOffsets: from, toOffset: to)
                    commit()
                }
                .onDelete { idx in
                    guard layout.pages.count > 1 else { return }  // never zero pages
                    layout.pages.remove(atOffsets: idx)
                    commit()
                }
            } header: {
                Text("頁面（\(layout.pages.count)/\(DashProtocol.maxPages)）")
            } footer: {
                Text("拖動排序、向左掃刪除。每頁最多 3 張細卡，或者 1 張整頁卡。改完即刻推送去顯示屏。")
            }

            Section {
                Menu {
                    Button {
                        addPage(.init(large: false,
                                      cards: [ScreenLayout.Card(kind: .holiday, instance: 0)]))
                    } label: {
                        Label("細卡頁", systemImage: "rectangle.grid.1x2")
                    }
                    Button {
                        addPage(.init(large: true,
                                      cards: [ScreenLayout.Card(kind: .meters, instance: 0)]))
                    } label: {
                        Label("整頁 · 附近咪錶", systemImage: "parkingsign")
                    }
                    Button {
                        addPage(.init(large: true,
                                      cards: [ScreenLayout.Card(kind: .fuel, instance: 0)]))
                    } label: {
                        Label("整頁 · 油價", systemImage: "fuelpump")
                    }
                    Button {
                        addPage(.init(large: true,
                                      cards: [ScreenLayout.Card(kind: .transitBoard, instance: 0)]))
                    } label: {
                        Label("整頁 · 巴士站牌", systemImage: "bus.fill")
                    }
                    Button {
                        addPage(.init(large: true,
                                      cards: [ScreenLayout.Card(kind: .mtrBoard, instance: 0)]))
                    } label: {
                        Label("整頁 · 港鐵月台", systemImage: "tram.fill")
                    }
                    ForEach([CardKind.weatherSkin, .tollSkin, .clockSkin, .tideSkin], id: \.self) { k in
                        Button {
                            addPage(.init(large: true, cards: [ScreenLayout.Card(kind: k, instance: 0)]))
                        } label: {
                            Label("整頁 · \(k.displayName)", systemImage: skinIcon(k))
                        }
                    }
                    Button {
                        // Stack: mix skins + small cards vertically. Starts as
                        // bus + MTR; add天氣/隧道等 zones inside. Best in portrait.
                        addPage(.init(large: true, cards: [
                            ScreenLayout.Card(kind: .transitBoard, instance: 0),
                            ScreenLayout.Card(kind: .mtrBoard, instance: 1),
                        ]))
                    } label: {
                        Label("整頁 · 直向混合（巴士＋港鐵＋…）", systemImage: "square.split.1x2")
                    }
                } label: {
                    Label("加一頁", systemImage: "plus.circle.fill")
                }
                .disabled(layout.pages.count >= DashProtocol.maxPages)
            }

            Section {
                Button("還原預設四頁", role: .destructive) {
                    layout = .defaultLayout()
                    commit()
                }
            }
        }
        .navigationTitle("版面編排")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) { EditButton() }
            ToolbarItem(placement: .topBarTrailing) {
                Button("推上 ESP", systemImage: "arrow.up.circle.fill") {
                    coordinator.screenConfigChanged()
                }
                .disabled(!coordinator.deviceProtoV3)
            }
        }
    }

    private func skinIcon(_ k: CardKind) -> String {
        switch k {
        case .weatherSkin: return "cloud.sun.fill"
        case .tollSkin: return "dollarsign.circle.fill"
        case .clockSkin: return "clock.fill"
        case .tideSkin: return "water.waves"
        default: return "rectangle.inset.filled"
        }
    }

    private func pageRow(_ page: ScreenLayout.Page) -> some View {
        let idx = (layout.pages.firstIndex { $0.id == page.id } ?? 0) + 1
        let names = page.cards.map { cardTitle($0) }.joined(separator: "・")
        return VStack(alignment: .leading, spacing: 2) {
            Text("第 \(idx) 頁\(page.large ? "（整頁）" : "")")
                .font(.subheadline.weight(.medium))
            Text(names.isEmpty ? "空白" : names)
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func addPage(_ page: ScreenLayout.Page) {
        var page = page
        // Allocate fresh instances so two pages never share a card key.
        for i in page.cards.indices {
            page.cards[i].instance = layout.nextInstance(for: page.cards[i].kind) ?? 0
        }
        layout.pages.append(page)
        commit()
    }

    private func commit() {
        layout.save()
        coordinator.screenConfigChanged()
    }
}

/// Title shown for a card in lists (route cards show the picked route).
func cardTitle(_ card: ScreenLayout.Card) -> String {
    switch card.kind {
    case .tunnel:
        return ["紅隧", "東隧", "西隧"][Int(min(card.instance, 2))]
    case .route:
        return SlotConfig.selected(slot: card.instance).name
    default:
        return card.label.isEmpty ? card.kind.displayName : card.label
    }
}

// MARK: - per-page editor

struct PageEditorView: View {
    @EnvironmentObject var coordinator: DashCoordinator
    @Binding var layout: ScreenLayout
    let pageID: UUID
    let commit: () -> Void

    private var pageIndex: Int? { layout.pages.firstIndex { $0.id == pageID } }

    var body: some View {
        List {
            if let pi = pageIndex {
                if layout.pages[pi].large {
                    if layout.pages[pi].cards.count >= 2 {
                        // Stack page: 2-3 vertical zones, any mix of skins + small cards.
                        Section {
                            ForEach(layout.pages[pi].cards) { card in
                                zoneRow(pi: pi, card: card)
                            }
                            .onMove { from, to in
                                layout.pages[pi].cards.move(fromOffsets: from, toOffset: to); commit()
                            }
                            .onDelete { idx in
                                guard layout.pages[pi].cards.count > 2 else { return }
                                layout.pages[pi].cards.remove(atOffsets: idx); commit()
                            }
                            if layout.pages[pi].cards.count < 3 {
                                Button {
                                    layout.pages[pi].cards.append(
                                        ScreenLayout.Card(kind: .weather, instance: 0)); commit()
                                } label: { Label("加一個區域", systemImage: "plus") }
                            }
                        } header: {
                            Text("直向混合（由上而下 \(layout.pages[pi].cards.count) 區）")
                        } footer: {
                            Text("每區揀 skin（巴士/港鐵，自動高）或細卡（自動矮）。拖動排序、向左掃刪。直向睇最靚。")
                        }
                    } else if let k = layout.pages[pi].cards.first?.kind,
                              k == .transitBoard || k == .mtrBoard {
                        Section {
                            Label(k.displayName, systemImage: "rectangle.inset.filled")
                            if k == .transitBoard {
                                Toggle("站頭模式", isOn: Binding(
                                    get: { layout.pages[pi].cards[0].params["stopMode"] == "1" },
                                    set: { on in
                                        layout.pages[pi].cards[0].params["stopMode"] = on ? "1" : nil
                                        commit()
                                    }))
                            }
                            if k == .transitBoard && layout.pages[pi].cards[0].params["stopMode"] == "1" {
                                let op = layout.pages[pi].cards[0].params["stopOp"] ?? "kmb"
                                Picker("巴士公司", selection: Binding(
                                    get: { op },
                                    set: { layout.pages[pi].cards[0].params["stopOp"] = $0; commit() })) {
                                    Text("九巴").tag("kmb")
                                    Text("城巴").tag("ctb")
                                    Text("混合").tag("mix")
                                }
                                .pickerStyle(.segmented)
                                if op != "ctb" { stopModeLink(pi: pi) }           // 九巴全站
                                if op != "kmb" { ctbLinesLink(pi: pi) }           // 城巴揀線
                            } else {
                                skinLinesLink(pi: pi, idx: 0, kind: k)
                            }
                        } footer: {
                            Text(k == .mtrBoard
                                 ? "揀最多 4 條港鐵路綫／車站，喺顯示屏用真月台顯示牌樣顯示。"
                                 : layout.pages[pi].cards[0].params["stopMode"] == "1"
                                 ? "九巴＝揀一個站自動顯示全部路線；城巴＝喺站揀你要嘅路線；混合＝九巴全站＋你揀嘅城巴線。按 ETA 由近至遠排。"
                                 : "揀最多 4 條路線／車站，喺顯示屏用真 KMB 站牌樣顯示。")
                        }
                    } else if layout.pages[pi].cards.first?.kind == .tideSkin {
                        Section {
                            Label("潮汐", systemImage: "water.waves")
                            Picker("潮汐站", selection: Binding(
                                get: { layout.pages[pi].cards[0].params["station"] ?? "QUB" },
                                set: { code in
                                    layout.pages[pi].cards[0].params["station"] = code
                                    commit()
                                })) {
                                ForEach(TideService.stations, id: \.code) { s in
                                    Text(s.name).tag(s.code)
                                }
                            }
                        } footer: {
                            Text("揀潮汐站，家用模式下顯示屏自己攞天文台潮汐數據。")
                        }
                    } else {
                        Section {
                            Label(layout.pages[pi].cards.first?.kind.displayName ?? "",
                                  systemImage: "rectangle.inset.filled")
                        } footer: {
                            Text("整頁卡佔用成頁，唔可以再加細卡。")
                        }
                    }
                } else {
                    Section {
                        ForEach(layout.pages[pi].cards) { card in
                            cardRow(pi: pi, card: card)
                        }
                        .onDelete { idx in
                            guard layout.pages[pi].cards.count > 1 else { return }
                            layout.pages[pi].cards.remove(atOffsets: idx)
                            commit()
                        }
                        if layout.pages[pi].cards.count < DashProtocol.cardsPerPage {
                            addCardMenu(pi: pi)
                        }
                    } header: {
                        Text("卡（\(layout.pages[pi].cards.count)/3）")
                    } footer: {
                        Text("向左掃移除。卡由上至下顯示。")
                    }
                }
            }
        }
        .navigationTitle("編輯頁面")
        .navigationBarTitleDisplayMode(.inline)
    }

    // One zone of a stack page: any card kind. Skins show a lines editor; small
    // cards show their normal params.
    @ViewBuilder
    private func zoneRow(pi: Int, card: ScreenLayout.Card) -> some View {
        let ci = layout.pages[pi].cards.firstIndex { $0.id == card.id }
        let isSkin = card.kind == .transitBoard || card.kind == .mtrBoard
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(card.kind.displayName).font(.subheadline.weight(.medium))
                Spacer()
                zoneKindMenu(pi: pi, ci: ci)
            }
            if isSkin, let ci {
                skinLinesLink(pi: pi, idx: ci, kind: card.kind)
            } else {
                paramsView(pi: pi, ci: ci, card: card)
            }
        }
        .padding(.vertical, 2)
    }

    private func zoneKindMenu(pi: Int, ci: Int?) -> some View {
        Menu("轉內容") {
            Section("整版 skin") {
                ForEach([CardKind.transitBoard, CardKind.mtrBoard]) { kind in
                    Button(kind.displayName) { setZoneKind(pi: pi, ci: ci, kind: kind) }
                }
            }
            Section("細卡") {
                ForEach(CardKind.selectable.filter { !$0.isLarge }) { kind in
                    Button(kind.displayName) { setZoneKind(pi: pi, ci: ci, kind: kind) }
                }
            }
        }
        .font(.caption)
    }

    private func setZoneKind(pi: Int, ci: Int?, kind: CardKind) {
        guard let ci else { return }
        let old = layout.pages[pi].cards[ci]
        var card = ScreenLayout.Card(kind: kind, instance: 0)
        if kind == .transitBoard || kind == .mtrBoard {
            card.params = old.params  // keep the configured lines when swapping skins
        } else {
            card.instance = layout.nextInstance(for: kind) ?? 0
            if kind == .route { card.label = SlotConfig.selected(slot: card.instance).name }
        }
        layout.pages[pi].cards[ci] = card
        commit()
    }

    // 站頭模式: pick one KMB stop; the board shows every route arriving there.
    @ViewBuilder
    private func stopModeLink(pi: Int) -> some View {
        NavigationLink {
            StopPickerView(current: layout.pages[pi].cards[0].params["stopName"] ?? "") { id, name in
                layout.pages[pi].cards[0].params["stopId"] = id
                layout.pages[pi].cards[0].params["stopName"] = name
                commit()
            }
        } label: {
            HStack {
                Text("車站")
                Spacer()
                Text(layout.pages[pi].cards[0].params["stopName"] ?? "未選擇")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    // 站頭模式「城巴揀線」: edit the CTB routes shown alongside (混合) or instead
    // of (城巴) the KMB whole-stop list. Reuses transitBoardLines, CTB-only.
    @ViewBuilder
    private func ctbLinesLink(pi: Int) -> some View {
        NavigationLink {
            TransitLinesEditor(lines: layout.pages[pi].cards[0].transitBoardLines,
                               allowedOps: ["ctb"]) { newLines in
                layout.pages[pi].cards[0].transitBoardLines = newLines
                commit()
            }
        } label: {
            HStack {
                Text("城巴路線（最多 4 條）")
                Spacer()
                Text("\(layout.pages[pi].cards[0].transitBoardLines.count) 條")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    // NavigationLink to the routes/lines editor for a skin card.
    @ViewBuilder
    private func skinLinesLink(pi: Int, idx: Int, kind: CardKind) -> some View {
        NavigationLink {
            TransitLinesEditor(lines: layout.pages[pi].cards[idx].transitBoardLines,
                               allowedOps: kind == .mtrBoard ? ["mtr"] : ["kmb", "ctb"]) { newLines in
                layout.pages[pi].cards[idx].transitBoardLines = newLines
                commit()
            }
        } label: {
            HStack {
                Text(kind == .mtrBoard ? "路綫（最多 4 條）" : "路線（最多 4 條）")
                Spacer()
                Text("\(layout.pages[pi].cards[idx].transitBoardLines.count) 條")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func cardRow(pi: Int, card: ScreenLayout.Card) -> some View {
        let ci = layout.pages[pi].cards.firstIndex { $0.id == card.id }
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(card.kind.displayName).font(.subheadline.weight(.medium))
                Spacer()
                kindMenu(pi: pi, ci: ci)
            }
            paramsView(pi: pi, ci: ci, card: card)
        }
        .padding(.vertical, 2)
    }

    private func kindMenu(pi: Int, ci: Int?) -> some View {
        Menu("轉內容") {
            ForEach(CardKind.selectable.filter { !$0.isLarge }) { kind in
                Button(kind.displayName) {
                    guard let ci else { return }
                    var card = ScreenLayout.Card(kind: kind, instance: 0)
                    card.instance = layout.nextInstance(for: kind) ?? 0
                    if kind == .route {
                        card.label = SlotConfig.selected(slot: card.instance).name
                    }
                    layout.pages[pi].cards[ci] = card
                    commit()
                }
            }
        }
        .font(.caption)
    }

    @ViewBuilder
    private func paramsView(pi: Int, ci: Int?, card: ScreenLayout.Card) -> some View {
        switch card.kind {
        case .tunnel:
            Picker("隧道", selection: Binding(
                get: { Int(card.instance) },
                set: { newVal in
                    guard let ci else { return }
                    layout.pages[pi].cards[ci].instance = UInt8(newVal)
                    commit()
                })) {
                Text("紅隧").tag(0)
                Text("東隧").tag(1)
                Text("西隧").tag(2)
            }
            .pickerStyle(.segmented)
        case .route:
            Picker("路線", selection: Binding(
                get: { SlotConfig.selected(slot: card.instance).id },
                set: { newID in
                    guard let ci,
                          let opt = SlotConfig.options.first(where: { $0.id == newID })
                    else { return }
                    SlotConfig.setSelected(slot: card.instance, option: opt)
                    layout.pages[pi].cards[ci].label = opt.name
                    commit()
                })) {
                ForEach(SlotConfig.options) { opt in
                    Text("\(opt.name)（\(opt.location)→\(opt.destination)）").tag(opt.id)
                }
            }
        case .hospital:
            Picker("醫院", selection: Binding(
                get: { card.params["hospital"] ?? "" },
                set: { name in
                    guard let ci, !name.isEmpty else { return }
                    layout.pages[pi].cards[ci].params["hospital"] = name
                    layout.pages[pi].cards[ci].label = HospitalService.shortName(name)
                    commit()
                })) {
                Text("未選擇").tag("")
                ForEach(HospitalService.hospitals, id: \.self) { h in
                    Text(h).tag(h)
                }
            }
        case .tide:
            Picker("潮汐站", selection: Binding(
                get: { card.params["station"] ?? "QUB" },
                set: { code in
                    guard let ci else { return }
                    layout.pages[pi].cards[ci].params["station"] = code
                    layout.pages[pi].cards[ci].label =
                        TideService.stations.first { $0.code == code }?.name ?? ""
                    commit()
                })) {
                ForEach(TideService.stations, id: \.code) { s in
                    Text(s.name).tag(s.code)
                }
            }
        case .carpark:
            NavigationLink {
                CarparkPickerView { info in
                    guard let ci else { return }
                    layout.pages[pi].cards[ci].params["parkId"] = info.id
                    layout.pages[pi].cards[ci].label = String(info.name.prefix(8))
                    commit()
                }
                .environmentObject(coordinator)
            } label: {
                HStack {
                    Text("停車場")
                    Spacer()
                    Text(card.label.isEmpty ? "未選擇" : card.label)
                        .foregroundStyle(.secondary)
                }
            }
        case .transit:
            NavigationLink {
                TransitPickerView(initial: card.params) { params, label in
                    guard let ci else { return }
                    layout.pages[pi].cards[ci].params = params
                    layout.pages[pi].cards[ci].label = label
                    commit()
                }
            } label: {
                HStack {
                    Text("路線/車站")
                    Spacer()
                    Text(card.label.isEmpty ? "未設定" : card.label)
                        .foregroundStyle(.secondary)
                }
            }
        case .holiday, .weather, .aqhi, .hsi, .fx:
            EmptyView()  // no parameters (HK-wide / fixed content)
        default:
            Text("此內容嘅選項會喺稍後版本提供")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func addCardMenu(pi: Int) -> some View {
        Menu {
            ForEach(CardKind.selectable.filter { !$0.isLarge }) { kind in
                Button(kind.displayName) {
                    var card = ScreenLayout.Card(kind: kind, instance: 0)
                    card.instance = layout.nextInstance(for: kind) ?? 0
                    if kind == .route {
                        card.label = SlotConfig.selected(slot: card.instance).name
                    }
                    layout.pages[pi].cards.append(card)
                    commit()
                }
            }
        } label: {
            Label("加卡", systemImage: "plus.circle")
        }
    }
}

// MARK: - carpark picker

struct CarparkPickerView: View {
    @EnvironmentObject var coordinator: DashCoordinator
    @Environment(\.dismiss) private var dismiss
    let onPick: (CarparkService.Info) -> Void
    @State private var search = ""
    @State private var loading = false

    private var carparks: CarparkService { coordinator.widgetPusher.carparks }

    private var filtered: [CarparkService.Info] {
        search.isEmpty ? carparks.infos
                       : carparks.infos.filter { $0.name.contains(search) }
    }

    var body: some View {
        List {
            if loading && carparks.infos.isEmpty {
                ProgressView("載入停車場名單…")
            }
            ForEach(filtered, id: \.id) { info in
                Button {
                    onPick(info)
                    dismiss()
                } label: {
                    HStack {
                        Text(info.name).foregroundStyle(.primary)
                        Spacer()
                        if info.totalSpaces > 0 {
                            Text("\(info.totalSpaces) 位")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .searchable(text: $search, prompt: "搜尋停車場")
        .navigationTitle("揀停車場")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            loading = true
            await carparks.refreshInfoIfStale()
            loading = false
        }
    }
}

// MARK: - bus route picker (searchable directory)

struct BusRoutePickerView: View {
    let op: String
    let onPick: (TransitCatalog.BusRoute) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var routes: [TransitCatalog.BusRoute] = []
    @State private var search = ""
    @State private var loading = false

    private var filtered: [TransitCatalog.BusRoute] {
        guard !search.isEmpty else { return routes }
        let q = search.uppercased()
        return routes.filter {
            $0.route.hasPrefix(q) || $0.destTC.contains(search) || $0.origTC.contains(search)
        }
    }

    var body: some View {
        List {
            if loading && routes.isEmpty {
                ProgressView("載入路線表…")
            }
            ForEach(filtered) { r in
                Button {
                    onPick(r)
                    dismiss()
                } label: {
                    HStack(spacing: 12) {
                        Text(r.route)
                            .font(.body.weight(.semibold).monospaced())
                            .frame(minWidth: 56, alignment: .leading)
                            .foregroundStyle(.primary)
                        Text("\(r.origTC) → \(r.destTC)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
        }
        .searchable(text: $search, prompt: "路線號或目的地")
        .navigationTitle(op == "kmb" ? "九巴路線" : "城巴路線")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            loading = true
            routes = await TransitCatalog.busRoutes(op: op)
            loading = false
        }
    }
}

// MARK: - transit picker

struct TransitPickerView: View {
    @Environment(\.dismiss) private var dismiss
    let initial: [String: String]
    let allowedOps: [String]   // which of mtr/kmb/ctb the picker offers
    let onSave: ([String: String], String) -> Void

    @State private var op: String
    // MTR
    @State private var mtrLine: String
    @State private var mtrSta: String
    @State private var mtrDir: String
    // bus
    @State private var route: String
    @State private var busDir: String
    @State private var stops: [TransitCatalog.BusStop] = []
    @State private var stopID: String
    @State private var loadingStops = false
    @State private var busDest = ""   // dest_tc for the board label
    @State private var busOrig = ""   // orig_tc — labels the inbound direction

    init(initial: [String: String], allowedOps: [String] = ["mtr", "kmb", "ctb"],
         onSave: @escaping ([String: String], String) -> Void) {
        self.initial = initial
        self.allowedOps = allowedOps
        self.onSave = onSave
        let want = initial["op"] ?? allowedOps.first ?? "mtr"
        _op = State(initialValue: allowedOps.contains(want) ? want : (allowedOps.first ?? "mtr"))
        _mtrLine = State(initialValue: initial["line"] ?? "TKL")
        _mtrSta = State(initialValue: initial["sta"] ?? "")
        _mtrDir = State(initialValue: initial["dir"] ?? "UP")
        _route = State(initialValue: initial["route"] ?? "")
        _busDir = State(initialValue: (initial["op"] != "mtr" ? initial["dir"] : nil) ?? "O")
        _stopID = State(initialValue: initial["stop"] ?? "")
    }

    private var line: TransitCatalog.MTRLine? {
        TransitCatalog.mtrLines.first { $0.code == mtrLine }
    }

    var body: some View {
        Form {
            if allowedOps.count > 1 {
                Picker("交通工具", selection: $op) {
                    ForEach(allowedOps, id: \.self) { o in
                        Text(o == "mtr" ? "港鐵" : o == "kmb" ? "九巴" : "城巴").tag(o)
                    }
                }
                .pickerStyle(.segmented)
            }

            if op == "mtr" {
                Picker("路綫", selection: $mtrLine) {
                    ForEach(TransitCatalog.mtrLines) { l in Text(l.name).tag(l.code) }
                }
                Picker("車站", selection: $mtrSta) {
                    Text("未選擇").tag("")
                    ForEach(line?.stations ?? []) { s in Text(s.name).tag(s.code) }
                }
                Picker("方向", selection: $mtrDir) {
                    Text("往\(line?.upDest ?? "上行")").tag("UP")
                    Text("往\(line?.downDest ?? "下行")").tag("DOWN")
                }
            } else {
                NavigationLink {
                    BusRoutePickerView(op: op) { picked in
                        route = picked.route
                        busOrig = picked.origTC
                        busDest = picked.destTC
                        stopID = ""
                        Task { await loadStops() }
                    }
                } label: {
                    HStack {
                        Text("路線")
                        Spacer()
                        Text(route.isEmpty ? "未選擇" : route)
                            .foregroundStyle(.secondary)
                    }
                }
                if !route.isEmpty {
                    Picker("方向", selection: $busDir) {
                        Text(busDest.isEmpty ? "去程" : "往\(busDest)").tag("O")
                        Text(busOrig.isEmpty ? "回程" : "往\(busOrig)").tag("I")
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: busDir) { _, _ in Task { await loadStops() } }
                }
                if loadingStops {
                    ProgressView("載入車站中…")
                } else if !stops.isEmpty {
                    Picker("車站", selection: $stopID) {
                        Text("未選擇").tag("")
                        ForEach(stops) { s in Text("\(s.seq). \(s.name)").tag(s.id) }
                    }
                }
            }

            Button("儲存") { save() }
                .disabled(!valid)
        }
        .navigationTitle("設定路線")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var valid: Bool {
        op == "mtr" ? !mtrSta.isEmpty : (!route.isEmpty && !stopID.isEmpty)
    }

    private func loadStops() async {
        guard !route.isEmpty else { return }
        loadingStops = true
        let r = route.uppercased()
        stops = op == "kmb" ? await TransitCatalog.kmbStops(route: r, direction: busDir)
                            : await TransitCatalog.ctbStops(route: r, direction: busDir)
        // Editing an existing card: orig/dest unknown until fetched
        if busDest.isEmpty {
            busDest = await TransitCatalog.busDest(op: op, route: r, direction: "O")
        }
        if busOrig.isEmpty {
            busOrig = await TransitCatalog.busDest(op: op, route: r, direction: "I")
        }
        loadingStops = false
    }

    private func save() {
        if op == "mtr" {
            let staName = line?.stations.first { $0.code == mtrSta }?.name ?? mtrSta
            // Terminus for the direction, first alternative only (寶琳/康城 → 寶琳)
            let terminus = (mtrDir == "UP" ? line?.upDest : line?.downDest)?
                .split(separator: "/").first.map(String.init) ?? ""
            let label = terminus.isEmpty ? staName : "\(staName)往\(terminus)"
            onSave(["op": "mtr", "line": mtrLine, "sta": mtrSta, "dir": mtrDir],
                   String(label.prefix(8)))
        } else {
            let r = route.uppercased()
            var params = ["op": op, "stop": stopID, "route": r, "dir": busDir]
            if op == "kmb" { params["serviceType"] = "1" }
            // KMB 站牌-style board label: "270A往粉嶺站" (inbound → orig terminus)
            let towards = busDir == "I" ? busOrig : busDest
            onSave(params, TransitCatalog.busLabel(route: r, dest: towards))
        }
        dismiss()
    }
}

/// 站頭模式 stop picker: pick any KMB route that passes the stop, then the stop.
/// The board then shows every route arriving there (stop-eta).
struct StopPickerView: View {
    @Environment(\.dismiss) private var dismiss
    let current: String
    let onSave: (String, String) -> Void
    @State private var route = ""
    @State private var busDir = "O"
    @State private var stops: [TransitCatalog.BusStop] = []
    @State private var loading = false

    var body: some View {
        Form {
            Section {
                NavigationLink {
                    BusRoutePickerView(op: "kmb") { picked in
                        route = picked.route
                        Task { await load() }
                    }
                } label: {
                    HStack {
                        Text("經由九巴路線")
                        Spacer()
                        Text(route.isEmpty ? "揀一條路線" : route).foregroundStyle(.secondary)
                    }
                }
                if !route.isEmpty {
                    Picker("方向", selection: $busDir) {
                        Text("去程").tag("O"); Text("回程").tag("I")
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: busDir) { _, _ in Task { await load() } }
                }
            } footer: {
                Text("揀任何一條經過你想要嗰個站嘅路線 → 再揀個站。之後嗰站所有巴士都會顯示。")
            }
            if loading {
                ProgressView("載入車站中…")
            } else if !stops.isEmpty {
                Section("揀車站") {
                    ForEach(stops) { s in
                        Button {
                            onSave(s.id, s.name)
                            dismiss()
                        } label: {
                            Text("\(s.seq). \(s.name)").foregroundStyle(.primary)
                        }
                    }
                }
            }
        }
        .navigationTitle("揀車站")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func load() async {
        guard !route.isEmpty else { return }
        loading = true
        stops = await TransitCatalog.kmbStops(route: route.uppercased(), direction: busDir)
        loading = false
    }
}
