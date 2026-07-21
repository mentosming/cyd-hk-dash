// 壽司郎輪候提醒設定：自選分店、輸入自己嘅籌號、揀仲差幾多個號就 push 通知。
import SwiftUI

struct SushiroWatchView: View {
    let stores: [SushiroService.Store]
    @EnvironmentObject var watcher: SushiroWatcher
    @Environment(\.dismiss) private var dismiss

    @State private var storeId: Int
    @State private var trackTicket: Bool
    @State private var myNumber: String
    @State private var threshold: Int
    @State private var notify: Bool

    init(stores: [SushiroService.Store]) {
        self.stores = stores
        let w = SushiroWatch.current
        _storeId = State(initialValue: w?.storeId ?? stores.first(where: { $0.isOpen })?.id
                         ?? stores.first?.id ?? 0)
        _trackTicket = State(initialValue: w?.isTracking ?? false)
        _myNumber = State(initialValue: (w?.myNumber ?? 0) > 0 ? String(w!.myNumber) : "")
        _threshold = State(initialValue: w?.threshold ?? 3)
        _notify = State(initialValue: w?.notifyEnabled ?? true)
    }

    private var sortedStores: [SushiroService.Store] {
        stores.sorted { ($0.isOpen ? 0 : 1, $0.name) < ($1.isOpen ? 0 : 1, $1.name) }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("分店") {
                    Picker("壽司郎分店", selection: $storeId) {
                        ForEach(sortedStores) { s in
                            Text("\(s.name)\(s.isOpen ? "" : "（休息）")").tag(s.id)
                        }
                    }
                    if let s = stores.first(where: { $0.id == storeId }), s.isOpen {
                        LabeledContent("預計等候", value: s.waitMinutes == 0 ? "即座" : "\(s.waitMinutes) 分鐘")
                    }
                }

                Section {
                    Toggle("追蹤我嘅籌號", isOn: $trackTicket)
                    if trackTicket {
                        TextField("你嘅籌號（數字）", text: $myNumber)
                            .keyboardType(.numberPad)
                        Stepper("仲差 \(threshold) 個號就提我", value: $threshold, in: 1...30)
                        Toggle("到咁上下就 push 通知", isOn: $notify)
                    }
                } header: {
                    Text("輪候提醒")
                } footer: {
                    Text(trackTicket
                         ? "會比較你個號同壽司郎叫緊嘅號。App 開住會即時計；熄咗屏會盡量喺背景更新（iOS 決定時機，未必即秒）。"
                         : "淨係想睇分店等幾耐嘅話，唔使開追蹤。")
                }
            }
            .navigationTitle("壽司郎輪候")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("儲存") { save(); dismiss() }
                }
                if SushiroWatch.current != nil {
                    ToolbarItem(placement: .destructiveAction) {
                        Button("清除", role: .destructive) {
                            watcher.setWatch(nil); dismiss()
                        }
                    }
                }
            }
        }
    }

    private func save() {
        guard let store = stores.first(where: { $0.id == storeId }) else { return }
        let num = Int(myNumber.trimmingCharacters(in: .whitespaces)) ?? 0
        var w = SushiroWatch(storeId: store.id, storeName: store.name,
                             myNumber: trackTicket ? num : 0,
                             threshold: threshold,
                             notifyEnabled: trackTicket && notify)
        w.notified = false
        if w.notifyEnabled { SushiroWatcher.requestNotifyPermission() }
        watcher.setWatch(w)
        watcher.scheduleBackgroundRefresh()
    }
}
