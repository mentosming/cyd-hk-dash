// 首頁卡片編排 — the phone's card manager. Flat list (no pages / no size
// constraints, unlike the board's ScreenLayoutEditorView): add, reorder, delete,
// and configure personalized cards. Reuses the board editor's search pickers
// (TransitPickerView / CarparkPickerView) and inlines the trivial hospital/tide
// pickers. Every change saves to DashboardConfig immediately.
import SwiftUI
import WidgetKit

struct DashboardEditorView: View {
    @EnvironmentObject var coordinator: DashCoordinator
    @Environment(\.dismiss) private var dismiss
    @State private var config = DashboardConfig.current

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(config.cards) { card in
                        row(card)
                    }
                    .onMove { from, to in
                        config.cards.move(fromOffsets: from, toOffset: to); commit()
                    }
                    .onDelete { idx in
                        config.cards.remove(atOffsets: idx); commit()
                    }
                } footer: {
                    Text("單欄清單編排：拖動排序、點半寬／全寬調大細、向左掃刪除。同顯示屏版面獨立。")
                }

                Section {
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
                    }
                }

                Section {
                    Button("還原預設", role: .destructive) {
                        config = .defaultConfig(); commit()
                    }
                }
            }
            .navigationTitle("首頁卡片")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { EditButton() }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }

    @ViewBuilder
    private func row(_ card: DashCard) -> some View {
        let idx = config.cards.firstIndex { $0.id == card.id }
        HStack(spacing: 8) {
            rowContent(card, idx: idx)
            widthToggleButton(card)
        }
    }

    @ViewBuilder
    private func rowContent(_ card: DashCard, idx: Int?) -> some View {
        switch card.kind {
        case .transit:
            NavigationLink {
                TransitLinesEditor(lines: card.transitLines) { newLines in
                    guard let idx else { return }
                    config.cards[idx].transitLines = newLines
                    commit()
                }
            } label: {
                HStack {
                    Label(card.kind.displayName, systemImage: card.kind.systemIcon)
                    Spacer()
                    Text(card.transitLines.isEmpty ? "未設定"
                         : "\(card.transitLines.count) 條路線")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        case .carpark:
            NavigationLink {
                CarparkPickerView { info in
                    guard let idx else { return }
                    config.cards[idx].params["parkId"] = info.id
                    config.cards[idx].label = String(info.name.prefix(20))
                    commit()
                }
                .environmentObject(coordinator)
            } label: { personalizedLabel(card) }
        case .hospital:
            hospitalRow(card, idx: idx)
        case .tide:
            tideRow(card, idx: idx)
        default:
            Label(card.kind.displayName, systemImage: card.kind.systemIcon)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func widthToggleButton(_ card: DashCard) -> some View {
        Button {
            if config.toggleWidth(forCardID: card.id) { commit() }
        } label: {
            Text(card.effectiveWidth.displayName)
                .font(.caption2.weight(.bold))
                .foregroundStyle(card.effectiveWidth == .wide ? .white : Brand.ink)
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(card.effectiveWidth == .wide ? Brand.hkTeal : Brand.ivoryWarm,
                            in: Capsule())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("切換\(card.kind.displayName)闊度，目前\(card.effectiveWidth.displayName)")
    }

    private func personalizedLabel(_ card: DashCard) -> some View {
        HStack {
            Label(card.kind.displayName, systemImage: card.kind.systemIcon)
            Spacer()
            Text(card.label.isEmpty ? "未設定" : card.label)
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
    }

    private func hospitalRow(_ card: DashCard, idx: Int?) -> some View {
        Picker(selection: Binding(
            get: { card.params["hospital"] ?? "" },
            set: { name in
                guard let idx, !name.isEmpty else { return }
                config.cards[idx].params["hospital"] = name
                config.cards[idx].label = HospitalService.shortName(name)
                commit()
            })) {
            Text("未選擇").tag("")
            ForEach(HospitalService.hospitals, id: \.self) { Text($0).tag($0) }
        } label: {
            Label(card.kind.displayName, systemImage: card.kind.systemIcon)
        }
    }

    private func tideRow(_ card: DashCard, idx: Int?) -> some View {
        Picker(selection: Binding(
            get: { card.params["station"] ?? "QUB" },
            set: { code in
                guard let idx else { return }
                config.cards[idx].params["station"] = code
                config.cards[idx].label = TideService.stations.first { $0.code == code }?.name ?? ""
                commit()
            })) {
            ForEach(TideService.stations, id: \.code) { Text($0.name).tag($0.code) }
        } label: {
            Label(card.kind.displayName, systemImage: card.kind.systemIcon)
        }
    }

    private func addCard(_ kind: DashKind) {
        var card = DashCard(kind: kind)
        if kind == .tide { card.params["station"] = "QUB"; card.label = "鰂魚涌" }
        config.cards.append(card)
        commit()
    }

    private func commit() {
        config.save()
        WidgetCenter.shared.reloadAllTimelines()
    }
}

// MARK: - multi-line transit editor (a card holds several routes/modes)

struct TransitLinesEditor: View {
    @State var lines: [TransitLine]
    var allowedOps: [String] = ["mtr", "kmb", "ctb"]
    let onChange: ([TransitLine]) -> Void
    @State private var showPicker = false

    var body: some View {
        List {
            Section {
                ForEach(lines) { line in
                    let (route, dest) = CityFormat.transitSplitLabel(line.label)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(route.isEmpty ? line.label : route).font(.body.weight(.medium))
                        if !dest.isEmpty {
                            Text(dest).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .onMove { from, to in lines.move(fromOffsets: from, toOffset: to); onChange(lines) }
                .onDelete { idx in lines.remove(atOffsets: idx); onChange(lines) }
            } footer: {
                Text("加多條就好似巴士站牌咁一次過睇晒幾條線／唔同交通工具。")
            }
            Section {
                Button {
                    showPicker = true
                } label: {
                    Label("加路線／車站", systemImage: "plus.circle.fill")
                }
            }
        }
        .navigationTitle("到站路線")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .topBarTrailing) { EditButton() } }
        .sheet(isPresented: $showPicker) {
            NavigationStack {
                TransitPickerView(initial: [:], allowedOps: allowedOps) { params, label in
                    lines.append(TransitLine(params: params, label: label))
                    onChange(lines)
                }
            }
        }
    }
}
