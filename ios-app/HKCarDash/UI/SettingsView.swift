// 設定 — personalization, data sources, about. Redesigned around a branded
// header and grouped, icon-led rows now that the app spans driving + city data.
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var coordinator: DashCoordinator
    @EnvironmentObject var router: Router
    @AppStorage("didOnboard") private var didOnboard = false
    @AppStorage(DemoMode.key) private var demoEnabled = false
    @AppStorage("mapLayer") private var mapLayerRaw = MapLayer.both.rawValue
    @State private var versionTaps = 0
    @State private var showDemoToggle = DemoMode.isEnabled
    @State private var showCardEditor = false

    private var version: String {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        return "\(v) (\(b))"
    }

    var body: some View {
        NavigationStack {
            List {
                header
                personalizeSection
                displaySection
                dataSourceSection
                aboutSection
                if showDemoToggle { demoSection }
                disclaimerSection
            }
            .navigationTitle("設定")
            .sheet(isPresented: $showCardEditor) {
                DashboardEditorView().environmentObject(coordinator)
            }
        }
    }

    // MARK: header

    private var header: some View {
        Section {
            HStack(spacing: 14) {
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .fill(Brand.teal.gradient)
                    .frame(width: 60, height: 60)
                    .overlay(Image(systemName: "car.side.fill")
                        .font(.system(size: 28)).foregroundStyle(.white))
                VStack(alignment: .leading, spacing: 3) {
                    Text("HK CarDash").font(.title3.weight(.bold))
                    Text("香港駕駛 · 城市資訊儀錶板")
                        .font(.caption).foregroundStyle(.secondary)
                    Text("版本 \(version)").font(.caption2).foregroundStyle(.tertiary)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            versionTaps += 1
                            if versionTaps >= 5 { withAnimation { showDemoToggle = true } }
                        }
                }
                Spacer()
            }
            .padding(.vertical, 6)
            .listRowBackground(Color.clear)
        }
    }

    // MARK: personalize

    private var personalizeSection: some View {
        Section("個人化") {
            Button {
                showCardEditor = true
            } label: {
                settingsRow("首頁卡片", subtitle: "自訂「今日」顯示咩卡、點排",
                            icon: "square.grid.2x2.fill", tint: Brand.teal)
            }
            NavigationLink {
                RouteSlotsEditor().environmentObject(coordinator)
            } label: {
                settingsRow("主要幹道路線", subtitle: routesSummary,
                            icon: "arrow.triangle.branch", tint: .orange)
            }
            Picker(selection: $mapLayerRaw) {
                ForEach(MapLayer.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) }
            } label: {
                settingsRow("地圖預設圖層", subtitle: nil,
                            icon: "map.fill", tint: .green)
            }
        }
    }

    private var routesSummary: String {
        SlotConfig.configurableSlots.map { SlotConfig.selected(slot: $0).name }
            .joined(separator: "、")
    }

    // MARK: display (board)

    private var displaySection: some View {
        Section("車載顯示屏") {
            Button {
                router.tab = .device
            } label: {
                HStack {
                    settingsRow("CYD-DASH 顯示屏", subtitle: coordinator.hasPairedDevice
                                ? coordinator.connectionState : "未配對 · 選購／設定",
                                icon: "display", tint: .indigo)
                    Spacer()
                    if coordinator.hasPairedDevice {
                        Circle()
                            .fill(coordinator.connectionState == "已連接" ? Brand.green : Color.gray)
                            .frame(width: 9, height: 9)
                    }
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                }
            }
            .tint(.primary)

            NavigationLink {
                ShopView()
            } label: {
                settingsRow("選購顯示屏", subtitle: "標準版 / 大屏版",
                            icon: "cart.fill", tint: Brand.teal)
            }
        }
    }

    // MARK: data sources

    private var dataSourceSection: some View {
        Section {
            sourceLink("運輸署", "行車時間、咪錶、泊車空位", "https://data.gov.hk")
            sourceLink("天文台", "天氣、潮汐", "https://www.hko.gov.hk")
            sourceLink("環保署", "空氣質素健康指數", "https://www.aqhi.gov.hk")
            sourceLink("醫院管理局", "急症室等候時間", "https://www.ha.org.hk/opendata")
            sourceLink("消費者委員會", "油價", "https://oil-price.consumer.org.hk")
            sourceLink("1823", "公眾假期", "https://www.1823.gov.hk")
            sourceLink("地政總署", "地圖底圖 (CSDI)", "https://portal.csdi.gov.hk")
        } header: {
            Text("資料來源")
        } footer: {
            Text("咪錶只計私家車可泊嘅位（唔包旅遊巴、貨車），並按運輸署官方准泊時段過濾。恒指、匯率為第三方參考資料。")
        }
    }

    private func sourceLink(_ name: String, _ detail: String, _ url: String) -> some View {
        Link(destination: URL(string: url)!) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).foregroundStyle(.primary)
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "arrow.up.right").font(.caption).foregroundStyle(.tertiary)
            }
        }
    }

    // MARK: about

    private var aboutSection: some View {
        Section("關於") {
            Link(destination: URL(string: "https://mentosming.github.io/cyd-hk-dash/privacy.html")!) {
                settingsRow("私隱政策", subtitle: nil, icon: "hand.raised.fill", tint: .gray)
            }
            Link(destination: URL(string: "https://github.com/mentosming/cyd-hk-dash")!) {
                settingsRow("開源專案 (GitHub)", subtitle: nil,
                            icon: "chevron.left.forwardslash.chevron.right", tint: .purple)
            }
            Button { didOnboard = false } label: {
                settingsRow("重看介紹", subtitle: nil, icon: "sparkles", tint: Brand.amber)
            }
        }
    }

    private var demoSection: some View {
        Section {
            Toggle(isOn: Binding(get: { demoEnabled },
                                 set: { coordinator.setDemoMode($0) })) {
                settingsRow("示範模式", subtitle: nil, icon: "play.rectangle.fill", tint: .pink)
            }
        } footer: {
            Text("模擬一部已連接嘅顯示屏同咪錶佔用資料，唔使真硬件都睇到全部功能，即時生效。")
        }
    }

    private var disclaimerSection: some View {
        Section {
            Text("本 App 與運輸署、消費者委員會或任何政府機構無關。所有資料僅供參考，駕駛時請以路面實際情況同官方指示為準。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: row builder

    private func settingsRow(_ title: String, subtitle: String?, icon: String,
                             tint: Color) -> some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(tint)
                .frame(width: 29, height: 29)
                .overlay(Image(systemName: icon).font(.system(size: 15)).foregroundStyle(.white))
            VStack(alignment: .leading, spacing: 1) {
                Text(title).foregroundStyle(.primary)
                if let subtitle {
                    Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
    }
}

// MARK: - 主要幹道路線 editor (slots 7-9, works with or without a board)

struct RouteSlotsEditor: View {
    @EnvironmentObject var coordinator: DashCoordinator

    var body: some View {
        List {
            Section {
                ForEach(SlotConfig.configurableSlots, id: \.self) { slot in
                    Picker("路線 \(slot - 6)", selection: binding(slot)) {
                        ForEach(SlotConfig.options) { opt in
                            Text("\(opt.name)（\(opt.location)→\(opt.destination)）").tag(opt.id)
                        }
                    }
                }
            } footer: {
                Text("揀你最關心嘅三條幹道，會喺「今日」主要幹道卡顯示。如果連接咗顯示屏，改完即刻推送。")
            }
        }
        .navigationTitle("主要幹道路線")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func binding(_ slot: UInt8) -> Binding<String> {
        Binding(
            get: { SlotConfig.selected(slot: slot).id },
            set: { newID in
                guard let opt = SlotConfig.options.first(where: { $0.id == newID }) else { return }
                SlotConfig.setSelected(slot: slot, option: opt)
                coordinator.routeConfigChanged()
            })
    }
}
