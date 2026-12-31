// Wi-Fi 設定同 OTA — provision the board's WiFi over BLE, then trigger
// firmware updates over the board's own connection. The board reboots into a
// net-mode boot for OTA (BLE off during the update); the existing reconnect
// loop picks it back up afterwards.
import SwiftUI

struct WifiSetupView: View {
    @EnvironmentObject var coordinator: DashCoordinator
    @AppStorage("usageMode") private var usageModeRaw = ""
    @State private var ssid = ""
    @State private var pass = ""
    @State private var showOtaConfirm = false

    private var isHome: Bool { UsageMode(rawValue: usageModeRaw) == .home }

    private var status: DashProtocol.WifiStatus? { coordinator.wifiStatus }

    var body: some View {
        Form {
            Section {
                if let s = status {
                    HStack {
                        Circle()
                            .fill(stateColour(s))
                            .frame(width: 9, height: 9)
                        Text(DashCoordinator.wifiStateText(s))
                        Spacer()
                        if s.state == 8 { ProgressView().controlSize(.small) }
                    }
                    if s.otaProgress > 0 && s.otaProgress < 100 {
                        ProgressView(value: Double(s.otaProgress), total: 100) {
                            Text("更新進度 \(s.otaProgress)%")
                        }
                    }
                } else {
                    Text("未讀取到狀態").foregroundStyle(.secondary)
                }
            } header: {
                Text("狀態")
            }

            Section {
                Button {
                    coordinator.scanWifi()
                } label: {
                    HStack {
                        Label("搜尋附近 Wi-Fi", systemImage: "wifi")
                        Spacer()
                        if coordinator.wifiScanning { ProgressView().controlSize(.small) }
                    }
                }
                .disabled(coordinator.wifiScanning || !coordinator.deviceProtoV3)
                if !coordinator.wifiScanResults.isEmpty {
                    Picker("揀網絡", selection: $ssid) {
                        Text("手動輸入").tag("")
                        ForEach(coordinator.wifiScanResults, id: \.self) { s in Text(s).tag(s) }
                    }
                }
                TextField("Wi-Fi 名稱（SSID）", text: $ssid)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                SecureField("密碼", text: $pass)
                Button {
                    // 家用: store creds + turn on autonomous fetch in one write.
                    // 車用: just store + live-join test (WiFi off after NTP).
                    coordinator.sendWifiConfig(action: isHome ? .homeMode : .storeJoinNtp,
                                               ssid: ssid, pass: pass)
                } label: {
                    Label(isHome ? "儲存並開始自己攞資料" : "儲存並測試連接",
                          systemImage: "checkmark.circle")
                }
                .disabled(ssid.isEmpty)
            } header: {
                Text("Wi-Fi 帳密")
            } footer: {
                Text("帳密只會經加密藍牙傳去顯示屏並存喺板上（明文 NVS — 唔好用重要密碼嘅網絡）。顯示屏會即刻試連 + 對時，然後自動熄 Wi-Fi。")
            }

            Section {
                Button {
                    showOtaConfirm = true
                } label: {
                    Label("檢查並安裝 firmware 更新", systemImage: "arrow.down.circle.fill")
                }
                .disabled(!(status?.hasCredentials ?? false) && ssid.isEmpty)
                Button(role: .destructive) {
                    coordinator.sendWifiConfig(action: .forget)
                } label: {
                    Label("忘記 Wi-Fi", systemImage: "wifi.slash")
                }
                .disabled(!(status?.hasCredentials ?? false))
            } header: {
                Text("Firmware 更新（OTA）")
            } footer: {
                Text("顯示屏會重啟入更新模式（藍牙暫時斷開），下載安裝完自動重啟返normal。中途斷電唔會變磚 — 舊版本完整保留。")
            }
        }
        .navigationTitle("Wi-Fi 同更新")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("顯示屏會重啟並暫時斷開藍牙，更新期間請保持顯示屏供電。",
                            isPresented: $showOtaConfirm, titleVisibility: .visible) {
            Button("開始更新") {
                coordinator.sendWifiConfig(action: .ota, ssid: ssid, pass: pass)
            }
            Button("取消", role: .cancel) {}
        }
        .onAppear { coordinator.central.readWifiStatus() }
    }

    private func stateColour(_ s: DashProtocol.WifiStatus) -> Color {
        switch s.state {
        case 3, 7, 10: return Brand.green
        case 2, 8: return Brand.amber
        case 4, 5, 6, 11, 12: return .red
        default: return .gray
        }
    }
}
