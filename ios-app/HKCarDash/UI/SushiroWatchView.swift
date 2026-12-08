// 壽司郎輪候提醒設定：自選分店、輸入自己嘅籌號、揀仲差幾多個號就 push 通知。
import SwiftUI

struct SushiroWatchView: View {
    let stores: [SushiroService.Store]
    var fetchedAt: Date? = nil
    @EnvironmentObject var watcher: SushiroWatcher
    @Environment(\.dismiss) private var dismiss

    @State private var storeId: Int
    @State private var trackTicket: Bool
    @State private var myNumber: String
    @State private var threshold: Int
    @State private var notify: Bool

    init(stores: [SushiroService.Store], fetchedAt: Date? = nil) {
        self.stores = stores
        self.fetchedAt = fetchedAt
        let w = SushiroWatch.current
        let ordered = SushiroService.pickerSortedStores(stores)
        _storeId = State(initialValue: w?.storeId ?? ordered.first?.id ?? 0)
        _trackTicket = State(initialValue: w?.isTracking ?? false)
        _myNumber = State(initialValue: (w?.myNumber ?? 0) > 0 ? String(w!.myNumber) : "")
        _threshold = State(initialValue: w?.threshold ?? 3)
        _notify = State(initialValue: w?.notifyEnabled ?? true)
    }

    private var sortedStores: [SushiroService.Store] {
        SushiroService.pickerSortedStores(stores)
    }

    private var missingWatchedStore: SushiroWatch? {
        guard let w = watcher.watch ?? SushiroWatch.current,
              !stores.contains(where: { $0.id == w.storeId }) else { return nil }
        return w
    }

    private var selectedStoreName: String? {
        if let s = stores.first(where: { $0.id == storeId }) { return s.name }
        if let w = missingWatchedStore, w.storeId == storeId { return w.storeName }
        return nil
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if sortedStores.isEmpty && missingWatchedStore == nil {
                        Text("暫未取得分店資料")
                            .foregroundStyle(.secondary)
                    } else {
                        Picker("壽司郎分店", selection: $storeId) {
                            if let w = missingWatchedStore {
                                Text("\(w.storeName)（暫未能取得狀態）").tag(w.storeId)
                            }
                            ForEach(sortedStores) { s in
                                Text(pickerLabel(for: s)).tag(s.id)
                            }
                        }
                    }

                    if let s = stores.first(where: { $0.id == storeId }) {
                        LabeledContent("營業狀態", value: statusText(for: s))
                        if s.isOpen {
                            LabeledContent("預計等候", value: s.detailedWaitText)
                        }
                    } else if let w = missingWatchedStore, w.storeId == storeId {
                        LabeledContent("分店狀態", value: stores.isEmpty ? "暫未取得資料" : "暫未能取得此分店狀態")
                    }
                } header: {
                    Text("分店")
                } footer: {
                    Text(SushiroService.updatedLabel(fetchedAt: fetchedAt))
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
                        .disabled(selectedStoreName == nil)
                }
                if (watcher.watch ?? SushiroWatch.current) != nil {
                    ToolbarItem(placement: .destructiveAction) {
                        Button("清除", role: .destructive) {
                            watcher.setWatch(nil); dismiss()
                        }
                    }
                }
            }
        }
    }

    private func pickerLabel(for s: SushiroService.Store) -> String {
        switch s.waitDisplay {
        case .immediate: return "\(s.name)（即座）"
        case .minutes(let m): return "\(s.name)（\(m)分）"
        case .closed: return "\(s.name)（休息中）"
        case .unknown:
            return s.isOpen ? "\(s.name)（等候未知）" : "\(s.name)（狀態未知）"
        }
    }

    private func statusText(for s: SushiroService.Store) -> String {
        switch s.operatingStatus {
        case .open: return "營業中"
        case .closed: return "休息中"
        case .unknown: return "狀態未知"
        }
    }

    private func save() {
        guard let storeName = selectedStoreName else { return }
        let num = Int(myNumber.trimmingCharacters(in: .whitespaces)) ?? 0
        var w = SushiroWatch(storeId: storeId, storeName: storeName,
                             myNumber: trackTicket ? num : 0,
                             threshold: threshold,
                             notifyEnabled: trackTicket && notify)
        w.notified = false
        if w.notifyEnabled { SushiroWatcher.requestNotifyPermission() }
        watcher.setWatch(w)
        watcher.scheduleBackgroundRefresh()
    }
}
