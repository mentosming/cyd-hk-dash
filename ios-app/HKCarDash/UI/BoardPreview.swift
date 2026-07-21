// A faithful, live preview of what the ESP-32 display shows — same dark theme,
// same card layouts, same skins (bus-pole / MTR / split), driven by the app's
// real data (LiveDataStore + CityDataStore) and the persisted ScreenLayout.
// Rendered at the board's exact point dimensions and scaled to fit, so it looks
// like the real 480×272 (or 272×480 portrait) panel.
import SwiftUI

// Board palette (mirrors firmware src/ui/ui_internal.h COL_*).
enum Board {
    static func hex(_ v: UInt32) -> Color {
        Color(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255,
              blue: Double(v & 0xFF) / 255)
    }
    static let bg = hex(0x0B0F14)
    static let card = hex(0x161D26)
    static let cardBorder = hex(0x232C38)
    static let text = hex(0xF2F5F8)
    static let dim = hex(0x8A97A5)
    static let green = hex(0x34C759)
    static let amber = hex(0xFFB020)
    static let red = hex(0xFF4D4F)
    static let blue = hex(0x1788AD)
    static let etaBlue = hex(0x5B9BF6)
    static let teal = hex(0x18AD8E)

    // Layout constants (mirror the firmware page engine).
    static let hdrH: CGFloat = 30
    static let ftrH: CGFloat = 34
    static let cardPitch: CGFloat = 58
    static let cardH: CGFloat = 54
}

/// The preview. Reads the live orientation + layout from the coordinator.
struct BoardPreviewView: View {
    @EnvironmentObject var coordinator: DashCoordinator
    /// When set (e.g. from the layout editor), preview this live layout instead
    /// of the persisted one, so unsaved edits show immediately.
    var layoutOverride: ScreenLayout? = nil
    /// Force a preview orientation regardless of the board's current setting.
    var orientationOverride: DashProtocol.Orientation? = nil
    @State private var page = 0

    private var portrait: Bool {
        let o = orientationOverride ?? coordinator.orientation
        return o == .portrait || o == .portraitFlipped
    }
    private var boardW: CGFloat { portrait ? 272 : 480 }
    private var boardH: CGFloat { portrait ? 480 : 272 }

    private var layout: ScreenLayout { layoutOverride ?? ScreenLayout.load() ?? .defaultLayout() }

    var body: some View {
        GeometryReader { geo in
            let scale = min(geo.size.width / boardW, geo.size.height / boardH)
            screen
                .frame(width: boardW, height: boardH)
                .scaleEffect(scale)
                .frame(width: boardW * scale, height: boardH * scale)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var pages: [ScreenLayout.Page] { layout.pages }
    private var current: ScreenLayout.Page? {
        pages.indices.contains(page) ? pages[page] : pages.first
    }
    private var fullscreen: Bool {
        guard let p = current, p.large, let k = p.cards.first?.kind else { return false }
        return k == .transitBoard || k == .mtrBoard
    }

    private var screen: some View {
        ZStack(alignment: .topLeading) {
            Board.bg
            // Page content
            pageBody
                .frame(width: boardW, height: fullscreen ? boardH : boardH - Board.hdrH - Board.ftrH)
                .offset(y: fullscreen ? 0 : Board.hdrH)
                .clipped()

            if !fullscreen {
                BoardHeaderBar(title: current?.cards.first?.kind.displayName ?? "CYD-DASH",
                               connected: coordinator.connectionState == "已連接")
                    .frame(width: boardW, height: Board.hdrH)
                BoardTabBar(titles: pages.map { $0.cards.first?.kind.tabTitle ?? "?" },
                            selected: page) { page = $0 }
                    .frame(width: boardW, height: Board.ftrH)
                    .offset(y: boardH - Board.ftrH)
            }
        }
        .frame(width: boardW, height: boardH)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 24).onEnded { v in
            guard abs(v.translation.width) > abs(v.translation.height) else { return }
            if v.translation.width < 0 { page = min(page + 1, pages.count - 1) }
            else { page = max(page - 1, 0) }
        })
        .font(.system(size: 13))  // base; cards override
        .foregroundStyle(Board.text)
    }

    @ViewBuilder private var pageBody: some View {
        if let p = current {
            BoardPage(page: p, boardW: boardW, boardH: boardH)
                .environmentObject(coordinator)
        }
    }
}

/// The board header: teal accent + title, updated-age, clock, link dot.
struct BoardHeaderBar: View {
    let title: String
    let connected: Bool
    var body: some View {
        ZStack(alignment: .leading) {
            Board.bg
            HStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 2).fill(Board.teal).frame(width: 4, height: 18)
                Text(title).font(.system(size: 15, weight: .semibold))
                Spacer()
                Text(Self.clock).font(.system(size: 15, weight: .medium, design: .rounded))
                Circle().fill(connected ? Board.teal : Board.dim).frame(width: 8, height: 8)
            }
            .padding(.horizontal, 8)
        }
    }
    private static var clock: String {
        let f = DateFormatter(); f.dateFormat = "HH:mm"; return f.string(from: Date())
    }
}

/// The board tab bar: one pill per page.
struct BoardTabBar: View {
    let titles: [String]
    let selected: Int
    let onTap: (Int) -> Void
    var body: some View {
        HStack(spacing: 4) {
            ForEach(titles.indices, id: \.self) { i in
                Text(titles[i])
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(i == selected ? .white : Board.dim)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(RoundedRectangle(cornerRadius: 8)
                        .fill(i == selected ? Board.teal : Board.card))
            }
        }
        .padding(4)
        .background(Board.bg)
    }
}

extension CardKind {
    /// Short tab-bar label mirroring the firmware CardDef.tabLabel.
    var tabTitle: String {
        switch self {
        case .tunnel: return "過海"
        case .route: return "幹道"
        case .meters: return "咪錶"
        case .fuel: return "油價"
        case .weather: return "天氣"
        case .aqhi: return "空氣"
        case .tide: return "潮汐"
        case .hospital: return "急症"
        case .transit: return "交通"
        case .carpark: return "泊車"
        case .beach: return "泳灘"
        case .hsi: return "指數"
        case .fx: return "匯率"
        case .holiday: return "假期"
        case .transitBoard: return "站牌"
        case .mtrBoard: return "月台"
        case .weatherSkin: return "天氣"
        case .tollSkin: return "收費"
        case .clockSkin: return "時鐘"
        case .tideSkin: return "潮汐"
        case .trafficNews: return "路面"
        }
    }
}
