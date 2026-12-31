// First-connect scenario picker: how will this ESP display be used?
//  • 車用 (car): the phone is the always-with-you BLE bridge — it fetches the
//    APIs + supplies GPS and pushes to the board. No board WiFi needed.
//  • 家用 (home): the board stays online by itself over WiFi (set up once,
//    Xiaomi-style), so it keeps updating with no phone nearby.
import SwiftUI

enum UsageMode: String, CaseIterable {
    case car, home
    var title: String { self == .car ? "車用" : "家用" }
    var icon: String { self == .car ? "car.fill" : "house.fill" }
    var blurb: String {
        self == .car
            ? "電話跟身做橋樑：手機上網攞資料、用 GPS，經藍牙推上屏。唔使板連 WiFi，插車 USB 即用。"
            : "板自己駁 WiFi 長期在線，冇電話喺側都不斷更新。一次過用電腦／手機瀏覽器配好 WiFi（好似小米配件咁）。"
    }
}

/// Presented once after the first successful pairing (see DeviceView).
struct UsageModeView: View {
    @Environment(\.dismiss) private var dismiss
    let onPick: (UsageMode) -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    Text("呢部顯示屏點樣用？")
                        .font(.title2.weight(.bold))
                        .padding(.top, 8)
                    Text("揀一個場景，之後隨時可以喺設定改。")
                        .font(.subheadline).foregroundStyle(.secondary)

                    ForEach(UsageMode.allCases, id: \.self) { mode in
                        Button { onPick(mode); dismiss() } label: { card(mode) }
                            .buttonStyle(.plain)
                    }
                }
                .padding(20)
            }
            .navigationTitle("使用場景")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("稍後") { onPick(.car); dismiss() }
                }
            }
        }
    }

    private func card(_ mode: UsageMode) -> some View {
        HStack(spacing: 16) {
            Image(systemName: mode.icon)
                .font(.system(size: 34))
                .foregroundStyle(Brand.teal)
                .frame(width: 52)
            VStack(alignment: .leading, spacing: 6) {
                Text(mode.title).font(.headline)
                Text(mode.blurb).font(.footnote).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 16).fill(Color(.secondarySystemBackground)))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Brand.teal.opacity(0.3), lineWidth: 1))
    }
}
