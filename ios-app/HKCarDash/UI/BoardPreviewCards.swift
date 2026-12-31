// Per-card renderers for BoardPreviewView — each mirrors the firmware card in
// src/ui/cards/ (same layout, colours, data), driven by the app's live stores.
import SwiftUI

// MARK: - Page dispatch

struct BoardPage: View {
    @EnvironmentObject var coordinator: DashCoordinator
    let page: ScreenLayout.Page
    let boardW: CGFloat
    let boardH: CGFloat

    private func isSkin(_ c: ScreenLayout.Card) -> Bool {
        c.kind == .transitBoard || c.kind == .mtrBoard
    }

    var body: some View {
        GeometryReader { geo in
            let h = geo.size.height
            if page.large, page.cards.count >= 2 {
                // Stack: skins share leftover height; small cards take a fixed band.
                let smallH: CGFloat = 60
                let nSmall = page.cards.filter { !isSkin($0) }.count
                let nSkin = max(page.cards.count - nSmall, 1)
                let skinH = max((h - CGFloat(nSmall) * smallH) / CGFloat(nSkin), 40)
                VStack(spacing: 0) {
                    ForEach(page.cards) { c in
                        if isSkin(c) { skin(c, h: skinH) }
                        else { BoardSmallCard(card: c).environmentObject(coordinator)
                            .frame(height: smallH).padding(.horizontal, 6) }
                    }
                }
            } else if page.large, let c = page.cards.first {
                largeCard(c, h: h)
            } else {
                VStack(spacing: 4) {
                    ForEach(page.cards) { c in
                        BoardSmallCard(card: c).frame(height: Board.cardH)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 6).padding(.top, 2)
            }
        }
    }

    @ViewBuilder private func largeCard(_ c: ScreenLayout.Card, h: CGFloat) -> some View {
        switch c.kind {
        case .transitBoard, .mtrBoard: skin(c, h: h)
        case .fuel: BoardFuelCard()
        case .meters: BoardMetersCard()
        case .weatherSkin: BoardWeatherSkin().environmentObject(coordinator)
        case .tollSkin: BoardTollSkin().environmentObject(coordinator)
        case .clockSkin: BoardClockSkin().environmentObject(coordinator)
        case .tideSkin: BoardTideSkin().environmentObject(coordinator)
        default: BoardSmallCard(card: c)
        }
    }

    @ViewBuilder private func skin(_ c: ScreenLayout.Card, h: CGFloat) -> some View {
        if c.kind == .mtrBoard {
            BoardMTRSkin(lines: c.transitBoardLines, h: h).environmentObject(coordinator)
        } else {
            BoardBusPoleSkin(lines: c.transitBoardLines, h: h).environmentObject(coordinator)
        }
    }
}

// MARK: - Small card chrome

private struct CardBox<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        content
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8).fill(Board.card)
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Board.cardBorder, lineWidth: 1)))
    }
}

/// Dispatches a small card to the right renderer.
struct BoardSmallCard: View {
    @EnvironmentObject var coordinator: DashCoordinator
    let card: ScreenLayout.Card
    private var live: LiveDataStore { coordinator.live }
    private var city: CityDataStore { coordinator.cityData }

    var body: some View {
        CardBox {
            switch card.kind {
            case .tunnel: TunnelBody(inst: card.instance, live: live)
            case .route: RouteBody(card: card, live: live)
            case .weather: WeatherBody(city: city)
            case .aqhi: AQHIBody(city: city)
            case .tide: TideBody(card: card, city: city)
            case .hospital: HospitalBody(card: card, city: city)
            case .transit: TransitBody(card: card, city: city)
            case .carpark: CarparkBody(card: card, city: city)
            case .hsi: HSIBody(city: city)
            case .fx: FXBody(city: city)
            case .holiday: HolidayBody(city: city)
            default:
                Text(card.kind.displayName).font(.system(size: 15)).foregroundStyle(Board.dim)
            }
        }
    }
}

// MARK: - value helpers

private func minColour(_ m: UInt8, _ colour: UInt8) -> Color {
    switch colour { case 1: return Board.green; case 2: return Board.amber; case 3: return Board.red
    default: return m == 0 ? Board.dim : Board.text }
}
private func minText(_ e: DashProtocol.JourneyEntry?) -> String {
    guard let e else { return "--" }
    return e.minutes == 0 ? "--" : "\(e.minutes)"
}

// MARK: - Tunnel

private struct TunnelBody: View {
    let inst: UInt8
    let live: LiveDataStore
    private var names: [String] { ["紅隧", "東隧", "西隧"] }
    private var crossing: TollEngine.Crossing { [.cht, .ehc, .whc][Int(min(inst, 2))] }
    private var toll: Int {
        let f = Calendar.current.dateComponents([.hour, .minute, .second], from: Date())
        let sec = (f.hour ?? 0) * 3600 + (f.minute ?? 0) * 60 + (f.second ?? 0)
        return TollEngine.query(crossing, secOfDay: sec, sundayOrPH: false).dollars
    }
    var body: some View {
        HStack(spacing: 6) {
            Text(names[Int(min(inst, 2))]).font(.system(size: 17, weight: .semibold))
                .frame(width: 44, alignment: .leading)
            dir("港→九", live.journey[UInt8(inst + 1)])
            dir("九→港", live.journey[UInt8(inst + 4)])
            Spacer()
            Text("$\(toll)").font(.system(size: 15, weight: .bold)).foregroundStyle(.white)
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(Capsule().fill(Board.teal))
        }
    }
    private func dir(_ label: String, _ e: DashProtocol.JourneyEntry?) -> some View {
        VStack(spacing: 0) {
            Text(label).font(.system(size: 10)).foregroundStyle(Board.dim)
            Text(minText(e)).font(.system(size: 20, weight: .bold))
                .foregroundStyle(minColour(e?.minutes ?? 0, e?.colour ?? 0))
        }
    }
}

// MARK: - Route

private struct RouteBody: View {
    let card: ScreenLayout.Card
    let live: LiveDataStore
    private var e: DashProtocol.JourneyEntry? { live.journey[card.instance] }
    var body: some View {
        HStack {
            Text(card.label.isEmpty ? SlotConfig.selected(slot: card.instance).location : card.label)
                .font(.system(size: 15)).lineLimit(1)
            Spacer()
            Text(minText(e)).font(.system(size: 28, weight: .bold))
                .foregroundStyle(minColour(e?.minutes ?? 0, e?.colour ?? 0))
            Text("分").font(.system(size: 11)).foregroundStyle(Board.dim)
        }
    }
}

// MARK: - Weather

private struct WeatherBody: View {
    let city: CityDataStore
    var body: some View {
        if let w = city.weather {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(CityFormat.weatherCondition(w.icon)).font(.system(size: 13))
                        .foregroundStyle(Board.dim)
                    let warns = CityFormat.weatherWarnings(w.warnMask)
                    if let first = warns.first {
                        Text(first).font(.system(size: 12, weight: .semibold)).foregroundStyle(Board.amber)
                    }
                }
                Spacer()
                Text("\(w.tempC)°").font(.system(size: 30, weight: .bold))
                VStack(alignment: .leading, spacing: 1) {
                    Text("↑\(w.tmax)° ↓\(w.tmin)°").font(.system(size: 11)).foregroundStyle(Board.dim)
                    Text("濕度 \(w.rhPct)%").font(.system(size: 11)).foregroundStyle(Board.dim)
                }
            }
        } else { placeholder("天氣") }
    }
}

// MARK: - AQHI

private struct AQHIBody: View {
    let city: CityDataStore
    var body: some View {
        if let a = city.aqhi {
            HStack(spacing: 10) {
                Text("空氣質素").font(.system(size: 14)).foregroundStyle(Board.dim)
                Spacer()
                band("一般", a.generalBand)
                band("路邊", a.roadsideBand)
            }
        } else { placeholder("空氣質素") }
    }
    private func band(_ t: String, _ b: UInt8) -> some View {
        VStack(spacing: 1) {
            Text(t).font(.system(size: 10)).foregroundStyle(Board.dim)
            Text(CityFormat.aqhiBandText(b)).font(.system(size: 20, weight: .bold))
                .foregroundStyle(CityFormat.aqhiColour(b))
        }
    }
}

// MARK: - Tide

private struct TideBody: View {
    let card: ScreenLayout.Card
    let city: CityDataStore
    private var events: [TideService.Event] {
        city.tideByStation[card.params["station"] ?? ""]?.prefix(2).map { $0 } ?? []
    }
    var body: some View {
        if let e = events.first {
            HStack {
                Text(card.label.isEmpty ? "潮汐" : card.label).font(.system(size: 14))
                Spacer()
                Text(e.kind == 0 ? "高潮" : "低潮").font(.system(size: 12)).foregroundStyle(Board.dim)
                Text(CityFormat.tideTimeText(e.minOfDay)).font(.system(size: 18, weight: .bold))
                Text(String(format: "%.1fm", Double(e.heightDm) / 10))
                    .font(.system(size: 13)).foregroundStyle(Board.blue)
            }
        } else { placeholder("潮汐") }
    }
}

// MARK: - Hospital

private struct HospitalBody: View {
    let card: ScreenLayout.Card
    let city: CityDataStore
    private var band: UInt8 { city.hospitalBands[card.params["hospital"] ?? ""] ?? 0 }
    var body: some View {
        HStack {
            Text(card.label.isEmpty ? "急症室" : card.label).font(.system(size: 14)).lineLimit(1)
            Spacer()
            Text(CityFormat.hospitalBandText(band)).font(.system(size: 16, weight: .semibold))
                .foregroundStyle(CityFormat.hospitalBandColour(band))
        }
    }
}

// MARK: - Transit (small)

private struct TransitBody: View {
    let card: ScreenLayout.Card
    let city: CityDataStore
    private var etas: TransitService.ETAs? { city.transitETAs[TransitService.key(for: card.params)] }
    var body: some View {
        let split = CityFormat.transitSplitLabel(card.label)
        HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text(split.route.isEmpty ? card.label : split.route)
                    .font(.system(size: 20, weight: .bold))
                if !split.route.isEmpty {
                    Text(split.dest).font(.system(size: 12)).foregroundStyle(Board.dim).lineLimit(1)
                }
            }
            Spacer()
            Text(etaText(etas?.minutes.first)).font(.system(size: 26, weight: .bold))
                .foregroundStyle(Board.etaBlue)
        }
    }
}

// MARK: - Carpark

private struct CarparkBody: View {
    let card: ScreenLayout.Card
    let city: CityDataStore
    private var v: CarparkService.Vacancy? { city.carparkVacancy[card.params["id"] ?? ""] }
    var body: some View {
        HStack {
            Text(card.label.isEmpty ? "停車場" : card.label).font(.system(size: 14)).lineLimit(1)
            Spacer()
            if let v {
                Text("\(v.vacant)").font(.system(size: 24, weight: .bold))
                    .foregroundStyle(v.vacant == 0 ? Board.red : Board.green)
                Text("空位").font(.system(size: 11)).foregroundStyle(Board.dim)
            } else { Text("--").font(.system(size: 24, weight: .bold)).foregroundStyle(Board.dim) }
        }
    }
}

// MARK: - HSI / FX

private struct HSIBody: View {
    let city: CityDataStore
    var body: some View {
        if let h = city.hsi {
            HStack {
                Text("恒生指數").font(.system(size: 14)).foregroundStyle(Board.dim)
                Spacer()
                VStack(alignment: .trailing, spacing: 1) {
                    Text(String(format: "%.0f", Double(h.levelX100) / 100))
                        .font(.system(size: 20, weight: .bold))
                    Text(String(format: "%+.0f", Double(h.changeBp) / 100))
                        .font(.system(size: 12)).foregroundStyle(h.changeBp >= 0 ? Board.green : Board.red)
                }
            }
        } else { placeholder("恒生指數") }
    }
}

private struct FXBody: View {
    let city: CityDataStore
    var body: some View {
        if !city.fx.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(city.fx.keys.sorted().prefix(3)), id: \.self) { code in
                    HStack {
                        Text(fxName(code)).font(.system(size: 13)).foregroundStyle(Board.dim)
                        Spacer()
                        Text(String(format: "%.4f", Double(city.fx[code] ?? 0) / 10000))
                            .font(.system(size: 15, weight: .semibold, design: .rounded))
                    }
                }
            }
        } else { placeholder("匯率") }
    }
    private func fxName(_ c: UInt8) -> String {
        ["USD", "CNY", "EUR", "GBP", "JPY", "AUD"].indices.contains(Int(c))
            ? ["USD", "CNY", "EUR", "GBP", "JPY", "AUD"][Int(c)] : "貨幣"
    }
}

// MARK: - Holiday

private struct HolidayBody: View {
    let city: CityDataStore
    var body: some View {
        if let h = city.nextHoliday {
            HStack {
                Text("下個假期").font(.system(size: 14)).foregroundStyle(Board.dim)
                Spacer()
                VStack(alignment: .trailing, spacing: 1) {
                    Text(h.name).font(.system(size: 16, weight: .semibold))
                    Text(h.daysUntil == 0 ? "今日" : "\(h.daysUntil) 日後")
                        .font(.system(size: 12)).foregroundStyle(Board.amber)
                }
            }
        } else { placeholder("公眾假期") }
    }
}

// MARK: - shared helpers

private func placeholder(_ t: String) -> some View {
    HStack { Text(t).font(.system(size: 14)); Spacer(); Text("等待數據").font(.system(size: 12))
        .foregroundStyle(Board.dim) }
}

func etaText(_ m: UInt8?) -> String {
    guard let m else { return "--" }
    if m == DashProtocol.etaNA { return "--" }
    if m == DashProtocol.etaArriving { return "即到" }
    if m == DashProtocol.etaNoService { return "尾班" }
    return "\(m)"
}
