// 地圖分頁包裝 — 保留原有泊車/咪錶/充電地圖（MeterMapScreen），並加入九巴巴士站地圖。
import SwiftUI

struct MapHubScreen: View {
    @EnvironmentObject var coordinator: DashCoordinator
    @EnvironmentObject var router: Router
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    // iPadOS 18+ regular size classes place the native floating TabView bar at the top;
    // reserve a compact header inset so the mode selector clears it without affecting iPhone or iPadOS 17.
    private var topTabBarInset: CGFloat {
        guard #available(iOS 18.0, *) else { return 0 }
        return (horizontalSizeClass == .regular && verticalSizeClass == .regular) ? 48 : 0
    }

    var body: some View {
        VStack(spacing: 0) {
            modeBar
            Group {
                switch router.mapMode {
                case .parking:
                    MeterMapScreen()
                case .bus:
                    BusMapScreen(stopStore: coordinator.kmbStopStore)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Brand.ivory.ignoresSafeArea())
    }

    private var modeBar: some View {
        HStack(spacing: 8) {
            ForEach(Router.MapMode.allCases, id: \.rawValue) { mode in
                let selected = router.mapMode == mode
                let activeColor = mode == .bus ? Brand.kmbRed : Brand.hkTeal
                Button {
                    withAnimation(.snappy(duration: 0.2)) {
                        router.mapMode = mode
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: mode == .bus ? "bus.fill" : "parkingsign.circle.fill")
                            .font(.system(size: 13, weight: .bold))
                        Text(mode.title)
                            .font(Brand.displayExtraBold(14, relativeTo: .subheadline))
                    }
                    .foregroundStyle(selected ? Brand.ivoryCard : Brand.ink)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(selected ? activeColor : Brand.ivoryCard, in: Capsule())
                    .overlay(
                        Capsule().strokeBorder(
                            selected ? activeColor : Brand.inkBorder.opacity(0.35),
                            lineWidth: 1.2)
                    )
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? [.isSelected] : [])
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 8 + topTabBarInset)
        .padding(.bottom, 8)
        .background(Brand.ivory)
        .overlay(alignment: .bottom) {
            Divider().overlay(Brand.inkBorder.opacity(0.18))
        }
        .environment(\.colorScheme, .light)
    }
}
