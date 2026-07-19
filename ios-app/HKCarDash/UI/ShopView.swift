// 選購顯示屏 — the in-app hardware shop. Two assembled, pre-flashed CYD-DASH
// versions. Physical goods → Apple Pay / external payment (not StoreKit IAP).
// Apple Pay wiring (Stripe) lands in a later phase; the buy button is a
// designed-but-disabled placeholder for now.
import SwiftUI

// MARK: - Device mockup (SwiftUI, no photo needed)

/// A miniature CYD-DASH rendered inside a device frame — a live-looking preview
/// that sells the product better than a flat icon. Reused in hero / cards / detail.
struct DeviceMockup: View {
    let product: HardwareProduct
    var width: CGFloat = 220

    private var height: CGFloat { width * product.screenH / product.screenW }
    private let bg = Color(red: 0.05, green: 0.07, blue: 0.10)
    private let card = Color(red: 0.11, green: 0.14, blue: 0.18)

    var body: some View {
        let bezel = width * 0.045
        RoundedRectangle(cornerRadius: width * 0.09, style: .continuous)
            .fill(LinearGradient(colors: [Color(white: 0.16), Color(white: 0.05)],
                                 startPoint: .top, endPoint: .bottom))
            .frame(width: width, height: height + bezel * 2)
            .overlay(screen.padding(bezel))
            .shadow(color: .black.opacity(0.35), radius: 16, y: 8)
    }

    private var screen: some View {
        VStack(spacing: width * 0.03) {
            // header
            HStack(spacing: 4) {
                RoundedRectangle(cornerRadius: 1).fill(Brand.teal)
                    .frame(width: width * 0.014, height: width * 0.05)
                Text("CYD-DASH").font(.system(size: width * 0.045, weight: .bold))
                    .foregroundStyle(.white)
                Spacer()
                Text("12:02").font(.system(size: width * 0.045, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white).monospacedDigit()
                Circle().fill(Brand.teal).frame(width: width * 0.02, height: width * 0.02)
            }
            // mini tunnel cards
            ForEach(Array([("紅隧", "5", "6"), ("東隧", "8", "13")].enumerated()), id: \.offset) { _, t in
                HStack(spacing: width * 0.03) {
                    Text(t.0).font(.system(size: width * 0.05, weight: .medium)).foregroundStyle(.white)
                    Spacer()
                    minutes(t.1)
                    minutes(t.2)
                    Spacer()
                    Text("$20").font(.system(size: width * 0.045, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .padding(.horizontal, width * 0.03).padding(.vertical, width * 0.012)
                        .background(Brand.teal, in: Capsule())
                }
                .padding(.horizontal, width * 0.03).padding(.vertical, width * 0.02)
                .background(card, in: RoundedRectangle(cornerRadius: width * 0.03))
            }
            Spacer(minLength: 0)
        }
        .padding(width * 0.035)
        .frame(width: width, height: height)
        .background(bg, in: RoundedRectangle(cornerRadius: width * 0.05))
    }

    private func minutes(_ m: String) -> some View {
        Text(m).font(.system(size: width * 0.06, weight: .bold, design: .rounded))
            .foregroundStyle(Brand.green).monospacedDigit()
    }
}

// MARK: - Shop

struct ShopView: View {
    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                hero
                ForEach(HardwareProduct.all) { p in
                    NavigationLink { ProductDetailView(product: p) } label: {
                        ProductCard(product: p)
                    }
                    .buttonStyle(.plain)
                }
                compareRow
                diyFooter
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 28)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("選購顯示屏")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var hero: some View {
        ZStack(alignment: .bottomLeading) {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(LinearGradient(colors: [Brand.teal, Brand.tealDark],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay(
                    Circle().fill(.white.opacity(0.12)).frame(width: 220, height: 220)
                        .blur(radius: 12).offset(x: 120, y: -70))
                .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            VStack(alignment: .leading, spacing: 8) {
                Text("升級你架車").font(.largeTitle.weight(.bold)).foregroundStyle(.white)
                Text("一塊細屏插車 USB，隧道時間、收費、天氣、泊車一眼睇晒 — 唔使掂手機。")
                    .font(.subheadline).foregroundStyle(.white.opacity(0.92))
                    .fixedSize(horizontal: false, vertical: true)
                DeviceMockup(product: .large, width: 200)
                    .rotationEffect(.degrees(-4))
                    .padding(.top, 10).padding(.leading, 4)
            }
            .padding(20)
        }
    }

    private var compareRow: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("型號比較").font(.headline)
            HStack(alignment: .top, spacing: 0) {
                compareCol(.standard)
                Divider()
                compareCol(.large)
            }
            .background(Color(.secondarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: 16))
        }
    }

    private func compareCol(_ p: HardwareProduct) -> some View {
        VStack(spacing: 8) {
            Text(p.name).font(.subheadline.weight(.semibold)).foregroundStyle(p.accent)
                .multilineTextAlignment(.center)
            specLine("屏幕", p.screenSize)
            specLine("解像度", p.resolution)
            specLine("觸控", p.touch)
            specLine("價錢", "$\(p.priceHKD)")
        }
        .frame(maxWidth: .infinity)
        .padding(14)
    }

    private func specLine(_ k: String, _ v: String) -> some View {
        VStack(spacing: 1) {
            Text(k).font(.caption2).foregroundStyle(.secondary)
            Text(v).font(.subheadline.weight(.medium))
        }
    }

    private var diyFooter: some View {
        VStack(spacing: 6) {
            Text("鍾意 DIY？").font(.caption).foregroundStyle(.secondary)
            Link("自己買板 + 一鍵瀏覽器燒錄教學",
                 destination: URL(string: "https://mentosming.github.io/cyd-hk-dash/")!)
                .font(.caption.weight(.medium))
        }
        .frame(maxWidth: .infinity).padding(.top, 4)
    }
}

// MARK: - Product card

struct ProductCard: View {
    let product: HardwareProduct
    @State private var pressed = false

    var body: some View {
        VStack(spacing: 14) {
            ZStack(alignment: .topTrailing) {
                DeviceMockup(product: product, width: 230)
                    .frame(maxWidth: .infinity)
                if product.flagship {
                    Text("旗艦").font(.caption2.weight(.bold)).foregroundStyle(.white)
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .background(Brand.amber, in: Capsule())
                        .padding(8)
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(product.name).font(.title3.weight(.bold))
                        Text(product.subtitle).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text("$\(product.priceHKD)")
                        .font(.system(size: 26, weight: .bold, design: .rounded))
                        .foregroundStyle(product.accent)
                }
                FlowChips(features: product.features)
                HStack {
                    Spacer()
                    Text("睇詳情").font(.subheadline.weight(.semibold)).foregroundStyle(product.accent)
                    Image(systemName: "chevron.right").font(.caption.weight(.bold))
                        .foregroundStyle(product.accent)
                }
            }
        }
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: 22))
        .overlay(RoundedRectangle(cornerRadius: 22)
            .strokeBorder(product.accent.opacity(product.flagship ? 0.5 : 0), lineWidth: 1.5))
        .scaleEffect(pressed ? 0.98 : 1)
        .animation(.spring(response: 0.3, dampingFraction: 0.7), value: pressed)
    }
}

/// Wrapping row of feature chips.
struct FlowChips: View {
    let features: [HardwareProduct.Feature]
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(features) { f in
                HStack(spacing: 6) {
                    Image(systemName: f.icon).font(.caption2).foregroundStyle(Brand.teal)
                        .frame(width: 16)
                    Text(f.text).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}
