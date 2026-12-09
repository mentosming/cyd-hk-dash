// 地圖分頁包裝 — 保留原有泊車/咪錶/充電地圖（MeterMapScreen），並加入九巴巴士站地圖。
import SwiftUI

struct MapHubScreen: View {
    @EnvironmentObject var coordinator: DashCoordinator
    @EnvironmentObject var router: Router
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @AppStorage("hkYauGak.busOperatorFilter") private var busFilterRaw = "kmb"

    private var busFilter: BusMapOperatorFilter {
        BusMapOperatorFilter(rawValue: busFilterRaw) ?? .kmb
    }

    // iPadOS 18+ regular size classes place the native floating TabView bar at the top;
    // reserve a compact header inset so the mode selector clears it without affecting iPhone or iPadOS 17.
    private var topTabBarInset: CGFloat {
        guard #available(iOS 18.0, *) else { return 0 }
        return (horizontalSizeClass == .regular && verticalSizeClass == .regular) ? 48 : 0
    }

    var body: some View {
        VStack(spacing: 0) {
            modeBar
            if router.mapMode == .bus {
                busOperatorChips
            }
            Group {
                switch router.mapMode {
                case .parking:
                    MeterMapScreen()
                case .bus:
                    if busFilter == .kmb {
                        BusMapScreen(stopStore: coordinator.kmbStopStore)
                    } else {
                        OperatorBusMapScreen(filter: busFilter.operatorFilter)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Brand.ivory.ignoresSafeArea())
        .onAppear { adoptBusFocusIfNeeded() }
        .onChange(of: router.busFocusRequest?.token) { _, _ in
            adoptBusFocusIfNeeded()
        }
    }

    /// Deep links and notification taps stay on the legacy KMB map.
    /// The request itself is left for BusMapScreen to consume.
    private func adoptBusFocusIfNeeded() {
        guard let token = router.busFocusRequest?.token, token != router.appliedBusFocusToken else { return }
        router.appliedBusFocusToken = token
        if busFilterRaw != BusMapOperatorFilter.kmb.rawValue {
            busFilterRaw = BusMapOperatorFilter.kmb.rawValue
        }
    }

    private var busOperatorChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(BusMapOperatorFilter.allCases) { chip in
                    let selected = busFilter == chip
                    Button {
                        busFilterRaw = chip.rawValue
                    } label: {
                        Text(chip.title)
                            .font(Brand.displayExtraBold(14, relativeTo: .subheadline))
                            .foregroundStyle(selected ? chip.selectedForeground : Brand.ink)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(selected ? chip.selectedBackground : Brand.ivoryCard, in: Capsule())
                            .overlay(
                                Capsule().strokeBorder(
                                    selected ? chip.tint : Brand.inkBorder.opacity(0.45),
                                    lineWidth: 1.2)
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? [.isSelected] : [])
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .background(Brand.ivory)
        .environment(\.colorScheme, .light)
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

enum BusMapOperatorFilter: String, CaseIterable, Identifiable {
    case all
    case kmb
    case ctb
    case lwb
    case nlb
    case mtrBus
    case gmb

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "全部"
        case .kmb: return "九巴"
        case .ctb: return "城巴"
        case .lwb: return "龍運"
        case .nlb: return "嶼巴"
        case .mtrBus: return "港鐵巴士"
        case .gmb: return "專線小巴"
        }
    }

    var operatorFilter: BusOperator? {
        switch self {
        case .all: return nil
        case .kmb: return .kmb
        case .ctb: return .ctb
        case .lwb: return .lwb
        case .nlb: return .nlb
        case .mtrBus: return .mtrBus
        case .gmb: return .gmb
        }
    }

    var tint: Color { palette.accent }

    var selectedBackground: Color {
        switch self {
        case .all, .kmb: return tint
        default: return palette.background
        }
    }

    var selectedForeground: Color {
        switch self {
        case .all, .kmb: return Brand.ivoryCard
        default: return palette.ink
        }
    }

    var palette: OperatorIdentity {
        switch self {
        case .all: return OperatorIdentity(background: Brand.inkNavy, accent: Brand.inkNavy, ink: Brand.ivoryCard, asset: nil)
        case .kmb: return OperatorIdentity(background: Brand.kmbRed, accent: Brand.kmbRed, ink: Brand.ivoryCard, asset: nil)
        case .ctb, .lwb, .nlb, .mtrBus, .gmb:
            return operatorFilter?.identity ?? OperatorIdentity(background: Brand.ivory, accent: Brand.inkNavy, ink: Brand.ink, asset: nil)
        }
    }
}
