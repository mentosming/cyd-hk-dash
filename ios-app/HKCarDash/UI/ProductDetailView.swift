// 產品詳情 + 結帳 stub. Physical goods: Apple Pay (Stripe) lands later; the buy
// button is a designed, disabled placeholder now.
import SwiftUI

struct ProductDetailView: View {
    let product: HardwareProduct
    @State private var showCheckout = false

    private let specs: [(String, String)]

    init(product: HardwareProduct) {
        self.product = product
        specs = [
            ("屏幕", product.screenSize),
            ("解像度", product.resolution),
            ("觸控", product.touch),
            ("連接", "藍牙 BLE"),
        ]
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                ZStack {
                    RoundedRectangle(cornerRadius: 24)
                        .fill(product.accent.opacity(0.12))
                    DeviceMockup(product: product, width: 250).padding(.vertical, 24)
                }
                .frame(maxWidth: .infinity)

                VStack(alignment: .leading, spacing: 6) {
                    if product.flagship {
                        Text("旗艦").font(.caption2.weight(.bold)).foregroundStyle(.white)
                            .padding(.horizontal, 10).padding(.vertical, 4)
                            .background(Brand.amber, in: Capsule())
                    }
                    Text(product.name).font(.title.weight(.bold))
                    Text(product.subtitle).font(.subheadline).foregroundStyle(.secondary)
                    Text("$\(product.priceHKD)")
                        .font(.system(size: 34, weight: .bold, design: .rounded))
                        .foregroundStyle(product.accent).padding(.top, 4)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                specGrid
                featureList
                boxContents
            }
            .padding(16)
            .padding(.bottom, 100)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(product.name)
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) { buyBar }
        .sheet(isPresented: $showCheckout) { CheckoutView(product: product) }
    }

    private var specGrid: some View {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
            ForEach(specs, id: \.0) { s in
                VStack(spacing: 3) {
                    Text(s.0).font(.caption2).foregroundStyle(.secondary)
                    Text(s.1).font(.subheadline.weight(.semibold))
                }
                .frame(maxWidth: .infinity).padding(.vertical, 12)
                .background(Color(.secondarySystemGroupedBackground),
                            in: RoundedRectangle(cornerRadius: 12))
            }
        }
    }

    private var featureList: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(product.features) { f in
                HStack(spacing: 12) {
                    Image(systemName: f.icon).font(.title3).foregroundStyle(product.accent)
                        .frame(width: 30)
                    Text(f.text).font(.callout)
                    Spacer()
                }
            }
        }
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: 16))
    }

    private var boxContents: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("盒內附", systemImage: "shippingbox.fill")
                .font(.subheadline.weight(.semibold)).foregroundStyle(Brand.teal)
            Text("已預燒最新 firmware 嘅顯示屏 · 專屬配對 QR · USB 線 · 快速指南。開盒插車，掃 QR 就用得。")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: 16))
    }

    private var buyBar: some View {
        VStack(spacing: 4) {
            Button { showCheckout = true } label: {
                Label("購買 · $\(product.priceHKD)", systemImage: "cart.fill")
                    .font(.headline).frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent).tint(product.accent).controlSize(.large)
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(.bar)
    }
}

// MARK: - Checkout (collects buyer info + delivery; Apple Pay/Stripe later)

enum DeliveryMethod: String, CaseIterable, Identifiable {
    case doorstep = "順豐到付（送上門）"
    case pickup = "順豐自取點"
    var id: String { rawValue }
}

struct CheckoutView: View {
    let product: HardwareProduct
    @Environment(\.dismiss) private var dismiss
    @State private var qty = 1
    @State private var name = ""
    @State private var phone = ""
    @State private var method: DeliveryMethod = .doorstep
    @State private var address = ""
    @State private var pickup: SFPickupPoint?
    @State private var showPicker = false

    private var total: Int { product.priceHKD * qty }
    private var valid: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty
            && phone.trimmingCharacters(in: .whitespaces).count >= 8
            && (method == .doorstep
                ? !address.trimmingCharacters(in: .whitespaces).isEmpty
                : pickup != nil)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 12) {
                        DeviceMockup(product: product, width: 84)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(product.name).font(.subheadline.weight(.semibold))
                            Text(product.subtitle).font(.caption).foregroundStyle(.secondary)
                            Text("$\(product.priceHKD)").font(.callout.weight(.bold))
                                .foregroundStyle(product.accent)
                        }
                    }
                    Stepper("數量：\(qty)", value: $qty, in: 1...5)
                }

                Section("聯絡資料") {
                    TextField("收件人姓名", text: $name).textContentType(.name)
                    TextField("電話", text: $phone).textContentType(.telephoneNumber)
                        .keyboardType(.phonePad)
                }

                Section("送貨方式") {
                    Picker("方式", selection: $method) {
                        ForEach(DeliveryMethod.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)

                    if method == .doorstep {
                        TextField("送貨地址（樓、單位）", text: $address, axis: .vertical)
                            .lineLimit(2...4).textContentType(.fullStreetAddress)
                    } else {
                        Button {
                            showPicker = true
                        } label: {
                            if let p = pickup {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("\(p.type) · \(p.area)").font(.subheadline.weight(.medium))
                                        .foregroundStyle(.primary)
                                    Text(p.address).font(.caption).foregroundStyle(.secondary)
                                        .lineLimit(2)
                                    Text(p.code).font(.caption2.monospaced()).foregroundStyle(.tertiary)
                                }
                            } else {
                                Text("揀順豐自取點（順豐站 / 智能櫃）").foregroundStyle(Brand.teal)
                            }
                        }
                    }
                }

                Section("金額") {
                    LabeledContent("小計", value: "$\(product.priceHKD) × \(qty)")
                    LabeledContent("運費", value: method == .doorstep ? "到付" : "自取免運")
                    LabeledContent("總計") { Text("$\(total)").font(.headline).foregroundStyle(product.accent) }
                }

                Section {
                    applePayButton
                    if valid, let url = orderMailURL {
                        Link(destination: url) {
                            Label("用電郵落單", systemImage: "envelope.fill")
                                .frame(maxWidth: .infinity)
                        }
                    }
                } footer: {
                    Text(valid
                         ? "實體貨品以 Apple Pay／信用卡付款（非 App 內購買）。線上即時結帳即將開放，暫時可經電郵落單，我哋會回覆確認。"
                         : "填好姓名、電話同送貨資料先可以落單。")
                }
            }
            .navigationTitle("結帳")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
            }
            .sheet(isPresented: $showPicker) {
                SFPickupPickerView { pickup = $0; showPicker = false }
            }
        }
    }

    private var applePayButton: some View {
        HStack(spacing: 4) {
            Image(systemName: "applelogo").font(.body)
            Text("Pay").font(.headline)
            Text("· 即將開放").font(.caption2).opacity(0.8)
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity).padding(.vertical, 12)
        .background(Color.black.opacity(valid ? 0.85 : 0.4), in: RoundedRectangle(cornerRadius: 10))
        .allowsHitTesting(false)
    }

    private var orderMailURL: URL? {
        let deliver = method == .doorstep
            ? "送貨地址：\(address)"
            : "自取點：\(pickup.map { "\($0.type) \($0.code) — \($0.address)" } ?? "")"
        let body = """
        產品：\(product.name)（\(product.id)）
        數量：\(qty)
        總計：$\(total)
        收件人：\(name)
        電話：\(phone)
        送貨方式：\(method.rawValue)
        \(deliver)
        """
        let subj = "CYD-DASH 訂購 · \(product.name)"
        var c = URLComponents(string: "mailto:km520daisy@gmail.com")
        c?.queryItems = [.init(name: "subject", value: subj), .init(name: "body", value: body)]
        return c?.url
    }
}

// MARK: - 順豐自取點 picker — cascading 地區 → 分區 → 地址

struct SFPickupPickerView: View {
    let onSelect: (SFPickupPoint) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    var body: some View {
        NavigationStack {
            Group {
                if SFPickup.all.isEmpty {
                    ContentUnavailableView("暫時載入唔到自取點", systemImage: "shippingbox")
                } else if query.isEmpty {
                    regionList
                } else {
                    searchList
                }
            }
            .searchable(text: $query, prompt: "搜尋地區、地址或網點代碼")
            .navigationTitle("順豐自取點")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
            }
        }
    }

    private var regionList: some View {
        List {
            Section {
                ForEach(SFPickup.regions, id: \.self) { region in
                    NavigationLink {
                        SFAreaList(region: region, onSelect: onSelect)
                    } label: {
                        HStack {
                            Text(region)
                            Spacer()
                            Text("\(SFPickup.count(region: region))")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            } footer: {
                Text("包含順豐站同智能櫃。OK便利店等合作點請\("")睇官網。")
            }
            Section {
                Link("查順豐站官網", destination: SFPickup.officialListURL)
                Link("查合作點（OK便利店等）", destination: SFPickup.partnerListURL)
            }
        }
    }

    private var searchList: some View {
        List(SFPickup.search(query)) { p in
            pointRow(p)
        }
    }

    @ViewBuilder
    func pointRow(_ p: SFPickupPoint) -> some View {
        Button { onSelect(p) } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(p.type).font(.caption2.weight(.bold)).foregroundStyle(.white)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(p.type == "順豐站" ? Brand.teal : Color.orange, in: Capsule())
                    Text(p.name.isEmpty ? p.area : p.name).font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                }
                Text(p.address).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                Text(p.code).font(.caption2.monospaced()).foregroundStyle(.tertiary)
            }
        }
    }
}

/// Level 2: districts within a region.
struct SFAreaList: View {
    let region: String
    let onSelect: (SFPickupPoint) -> Void

    var body: some View {
        List(SFPickup.areas(in: region), id: \.area) { entry in
            NavigationLink {
                SFPointList(region: region, area: entry.area, onSelect: onSelect)
            } label: {
                HStack {
                    Text(entry.area)
                    Spacer()
                    Text("\(entry.count)").foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle(region)
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Level 3: the actual pickup points, addresses shown.
struct SFPointList: View {
    let region: String
    let area: String
    let onSelect: (SFPickupPoint) -> Void

    var body: some View {
        List(SFPickup.points(region: region, area: area)) { p in
            Button { onSelect(p) } label: {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(p.type).font(.caption2.weight(.bold)).foregroundStyle(.white)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(p.type == "順豐站" ? Brand.teal : Color.orange, in: Capsule())
                        if !p.name.isEmpty {
                            Text(p.name).font(.subheadline.weight(.medium)).foregroundStyle(.primary)
                        }
                    }
                    Text(p.address).font(.callout).foregroundStyle(.primary)
                    Text(p.code).font(.caption2.monospaced()).foregroundStyle(.tertiary)
                }
                .padding(.vertical, 2)
            }
        }
        .navigationTitle(area)
        .navigationBarTitleDisplayMode(.inline)
    }
}
