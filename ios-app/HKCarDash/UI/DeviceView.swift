// 顯示屏 — pairing and status for the optional CYD-DASH car display.
// The app is fully useful without one; this tab sells it and manages it.
import SwiftUI

struct DeviceView: View {
    @EnvironmentObject var coordinator: DashCoordinator
    @State private var showScanner = false
    @State private var showLog = false
    @AppStorage("usageMode") private var usageModeRaw = ""
    @State private var showUsageSheet = false

    private var usageMode: UsageMode? { UsageMode(rawValue: usageModeRaw) }

    var body: some View {
        NavigationStack {
            List {
                if coordinator.hasPairedDevice || coordinator.hasToken {
                    statusSection
                    usageSection
                    layoutSection
                    wifiSection
                    manageSection
                } else {
                    promoSection
                }
                logSection
            }
            .navigationTitle("顯示屏")
            // First successful pairing with no scenario chosen yet → ask.
            .onChange(of: coordinator.hasPairedDevice) { _, paired in
                if paired && usageMode == nil { showUsageSheet = true }
            }
            .onAppear { if coordinator.hasPairedDevice && usageMode == nil { showUsageSheet = true } }
            .sheet(isPresented: $showUsageSheet) {
                UsageModeView { picked in
                    usageModeRaw = picked.rawValue
                    // Tell the board: 家用 → fetch data itself; 車用 → phone bridge.
                    coordinator.sendWifiConfig(action: picked == .home ? .homeMode : .carMode)
                }
            }
            .sheet(isPresented: $showScanner) {
                NavigationStack {
                    QRScannerView { scanned in
                        showScanner = false
                        if let url = URL(string: scanned) { coordinator.handlePairingURL(url) }
                    }
                    .ignoresSafeArea()
                    .navigationTitle("掃描配對 QR")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("取消") { showScanner = false }
                        }
                    }
                }
            }
        }
    }

    // MARK: sections

    private var statusSection: some View {
        Section("狀態") {
            HStack {
                Circle()
                    .fill(coordinator.connectionState == "已連接" ? Brand.green : Color.gray)
                    .frame(width: 9, height: 9)
                Text(coordinator.connectionState)
                Spacer()
                Text(coordinator.deviceInfo).font(.caption).foregroundStyle(.secondary)
            }
            if let d = coordinator.lastJourneyPush {
                LabeledContent("上次推送", value: WidgetFormat.ageText(d))
            }
            if coordinator.needsPairing {
                Label("顯示屏要求配對 — 掃描屏幕上嘅 QR", systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(Brand.amber)
            }
        }
    }

    @ViewBuilder
    private var usageSection: some View {
        Section {
            Button {
                showUsageSheet = true
            } label: {
                HStack {
                    Label("使用場景", systemImage: usageMode?.icon ?? "questionmark.circle")
                        .foregroundStyle(.primary)
                    Spacer()
                    Text(usageMode?.title ?? "未設定")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if usageMode == .home {
                Label("家用：板會經 WiFi 自己更新，冇電話都在線。記得配好 WiFi。",
                      systemImage: "wifi")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        } header: {
            Text("場景")
        }
    }

    private var layoutSection: some View {
        Section {
            NavigationLink {
                ScreenLayoutEditorView()
            } label: {
                HStack {
                    Label("版面編排", systemImage: "square.grid.2x2")
                    Spacer()
                    Text("\(ScreenLayout.load()?.pages.count ?? 4) 頁")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Picker(selection: Binding(
                get: { coordinator.orientation },
                set: { coordinator.sendOrientation($0) })
            ) {
                ForEach(DashProtocol.Orientation.allCases, id: \.self) { o in
                    Text(o.label).tag(o)
                }
            } label: {
                Label("畫面方向", systemImage: "rotate.right")
            }
            .disabled(!coordinator.deviceProtoV3)
        } header: {
            Text("顯示屏內容")
        } footer: {
            Text("好似 widget 咁自由揀顯示屏每一頁顯示咩：隧道、幹道路線、天氣、油價、假期等。畫面方向可揀橫向或直向，改完即刻推送。")
        }
    }

    private var wifiSection: some View {
        Section {
            if let s = coordinator.wifiStatus {
                HStack {
                    Label(DashCoordinator.wifiStateText(s), systemImage: "wifi")
                    Spacer()
                    if s.state == 8 || (s.otaProgress > 0 && s.otaProgress < 100) {
                        ProgressView().controlSize(.small)
                    }
                }
                .font(.callout)
            }
            NavigationLink {
                WifiSetupView()
            } label: {
                Label("Wi-Fi 設定 / 更新 firmware", systemImage: "arrow.down.circle")
            }
            .disabled(!coordinator.deviceProtoV3)
        } header: {
            Text("Wi-Fi 同更新")
        } footer: {
            if !coordinator.deviceProtoV3 && coordinator.hasPairedDevice {
                Text("需要 v0.3 firmware（用瀏覽器燒錄一次，之後就可以經 Wi-Fi 更新）。")
            } else {
                Text("設定咗 Wi-Fi 之後，顯示屏可以自己對時，同埋一撳就經 Wi-Fi 更新 firmware。")
            }
        }
    }

    private var manageSection: some View {
        Section {
            Button {
                showScanner = true
            } label: {
                Label("重新掃描配對 QR", systemImage: "qrcode.viewfinder")
            }
            Button(role: .destructive) {
                coordinator.unpair()
            } label: {
                Label("取消配對", systemImage: "xmark.circle")
            }
        } footer: {
            Text("顯示屏隱藏操作：長按標題 = 觸控校準 · 長按時鐘 = 清除配對 · 撳右上藍牙點 = 叫出配對 QR")
        }
    }

    private var promoSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 12) {
                Image(systemName: "display")
                    .font(.system(size: 34)).foregroundStyle(Brand.teal)
                Text("加一部車載顯示屏")
                    .font(.headline)
                Text("一塊 ESP32 屏，插車 USB，隧道時間、收費、天氣、泊車一眼睇晒 —— 唔使掂手機。有兩款選擇。")
                    .font(.callout).foregroundStyle(.secondary)
            }
            .padding(.vertical, 6)

            NavigationLink {
                ShopView()
            } label: {
                Label("選購顯示屏", systemImage: "cart.fill")
                    .frame(maxWidth: .infinity)
            }
            .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))

            Button {
                showScanner = true
            } label: {
                Label("已經有？掃描配對 QR", systemImage: "qrcode.viewfinder")
                    .frame(maxWidth: .infinity)
            }
            .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
        }
    }

    private var logSection: some View {
        Section {
            DisclosureGroup("連接記錄", isExpanded: $showLog) {
                ForEach(coordinator.logLines.suffix(40).reversed(), id: \.self) { l in
                    Text(l).font(.caption2.monospaced()).foregroundStyle(.secondary)
                }
            }
        }
    }

}
