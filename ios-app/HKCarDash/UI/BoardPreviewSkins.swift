// Skin renderers for BoardPreviewView — the authentic bus-pole / MTR-platform
// looks, plus the fuel grid and meters page. Mirror the firmware card_*.cpp.
import SwiftUI

private func skinRows(_ h: CGFloat) -> Int { h >= 260 ? 4 : 3 }

// MARK: - 巴士站牌 (white KMB bus-pole)

struct BoardBusPoleSkin: View {
    @EnvironmentObject var coordinator: DashCoordinator
    let lines: [TransitLine]
    let h: CGFloat
    private var rows: Int { skinRows(h) }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.white
            VStack(spacing: 0) {
                ForEach(0..<rows, id: \.self) { i in
                    row(i < lines.count ? lines[i] : nil)
                    if i < rows - 1 { Rectangle().fill(Color(white: 0.87)).frame(height: 1) }
                }
                Spacer(minLength: 0)
            }
            // Red 分鐘 / min(s) header block.
            VStack(spacing: 0) {
                Text("分鐘").font(.system(size: 13, weight: .bold))
                Text("min(s)").font(.system(size: 10))
            }
            .foregroundStyle(.white).frame(width: 62, height: h / 8).background(Board.hex(0xD60014))
        }
        .frame(height: h).clipped()
    }

    private func row(_ line: TransitLine?) -> some View {
        let split = line.map { CityFormat.transitSplitLabel($0.label) }
        let etas = line.flatMap { TransitService.cachedETAs(params: $0.params, stopSeq: $0.stopSeq)?.etas }
        return HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(split?.route.isEmpty == false ? split!.route : (split?.dest ?? ""))
                    .font(.system(size: 24, weight: .bold)).foregroundStyle(Board.hex(0x1A1A1A))
                if split?.route.isEmpty == false {
                    Text(split!.dest).font(.system(size: 14)).foregroundStyle(Board.hex(0x8A8A8A))
                        .lineLimit(1)
                }
            }
            Spacer()
            Text(etaText(etas?.minutes.first)).font(.system(size: 34, weight: .bold))
                .foregroundStyle(Board.hex(0x1E6EEB))
            Text(etas?.minutes.count ?? 0 > 1 ? etaText(etas?.minutes[1]) : "")
                .font(.system(size: 16)).foregroundStyle(Board.hex(0x8A8A8A))
                .frame(width: 30, alignment: .trailing)
        }
        .padding(.horizontal, 10)
        .frame(height: (h - h / 8) / CGFloat(rows), alignment: .center)
    }
}

// MARK: - 港鐵月台 (dark MTR PIDS)

private let mtrTable: [(name: String, col: UInt32)] = [
    ("荃灣綫", 0xE2231A), ("觀塘綫", 0x1BA13C), ("港島綫", 0x007DC5), ("將軍澳綫", 0x7D499D),
    ("東涌綫", 0xF7943E), ("屯馬綫", 0x9C5A2E), ("東鐵綫", 0x53B7E8), ("南港島綫", 0xB5BD00),
    ("機場快綫", 0x00888A), ("迪士尼綫", 0xF173AC),
]

struct BoardMTRSkin: View {
    @EnvironmentObject var coordinator: DashCoordinator
    let lines: [TransitLine]
    let h: CGFloat
    private var rows: Int { skinRows(h) }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Board.hex(0x0D0D12)
            VStack(spacing: 0) {
                ForEach(0..<rows, id: \.self) { i in
                    row(i < lines.count ? lines[i] : nil)
                    if i < rows - 1 { Rectangle().fill(Board.hex(0x24242C)).frame(height: 1) }
                }
                Spacer(minLength: 0)
            }
            Text("下一班 Next Train").font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white).padding(.horizontal, 8)
                .frame(height: h / 9).background(Board.hex(0xD60014))
        }
        .frame(height: h).clipped()
    }

    private func row(_ line: TransitLine?) -> some View {
        let idx = line.map { Int(DashProtocol.mtrLineIndex($0.params["line"] ?? "")) } ?? 0
        let info: (name: String, col: UInt32) =
            mtrTable.indices.contains(idx) ? mtrTable[idx] : (name: "", col: 0x8A8A8A)
        let dest = line.map { toward($0.label) } ?? ""
        let etas = line.flatMap { TransitService.cachedETAs(params: $0.params, stopSeq: $0.stopSeq)?.etas }
        return HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 2).fill(Board.hex(info.col)).frame(width: 8)
                .padding(.vertical, 8)
            VStack(alignment: .leading, spacing: 1) {
                Text(info.name).font(.system(size: 13)).foregroundStyle(Board.hex(info.col))
                Text(dest).font(.system(size: 19, weight: .semibold)).foregroundStyle(Board.hex(0xF0F0F0))
                    .lineLimit(1)
            }
            Spacer()
            VStack(spacing: 0) {
                Text(etaText(etas?.minutes.first)).font(.system(size: 30, weight: .bold))
                    .foregroundStyle(Board.hex(0xF5B733))
                Text("分鐘").font(.system(size: 11)).foregroundStyle(Board.dim)
            }
            Text(etas?.minutes.count ?? 0 > 1 ? etaText(etas?.minutes[1]) : "")
                .font(.system(size: 15)).foregroundStyle(Board.dim).frame(width: 24, alignment: .trailing)
        }
        .padding(.horizontal, 8)
        .frame(height: (h - h / 9) / CGFloat(rows))
    }

    private func toward(_ label: String) -> String {
        if let r = label.range(of: "往") { return String(label[r.lowerBound...]) }
        return label
    }
}

// MARK: - 油價 (fuel grid)

struct BoardFuelCard: View {
    @EnvironmentObject var coordinator: DashCoordinator
    private let brands = ["中石化", "中國石油", "加德士", "埃索", "蜆殼"]
    private let types = ["無鉛", "特級", "柴油"]
    private var cents: [[UInt16?]] { coordinator.live.fuelCents }

    var body: some View {
        VStack(spacing: 3) {
            HStack {
                Text("油價").font(.system(size: 13)).foregroundStyle(Board.dim).frame(width: 76, alignment: .leading)
                ForEach(types, id: \.self) { t in
                    Text(t).font(.system(size: 12)).foregroundStyle(Board.dim).frame(maxWidth: .infinity)
                }
            }
            ForEach(brands.indices, id: \.self) { b in
                HStack {
                    Text(brands[b]).font(.system(size: 13)).frame(width: 76, alignment: .leading)
                    ForEach(types.indices, id: \.self) { t in
                        let c = cents.indices.contains(b) && cents[b].indices.contains(t) ? cents[b][t] : nil
                        Text(c.map { String(format: "%.1f", Double($0) / 100) } ?? "--")
                            .font(.system(size: 14, weight: .medium, design: .rounded))
                            .frame(maxWidth: .infinity)
                    }
                }
                .frame(maxHeight: .infinity)
                .background(RoundedRectangle(cornerRadius: 6).fill(Board.card))
            }
        }
        .foregroundStyle(Board.text).padding(6)
    }
}

// MARK: - 附近咪錶 (meters — simplified)

struct BoardMetersCard: View {
    var body: some View {
        ZStack {
            Board.bg
            VStack(spacing: 8) {
                Image(systemName: "parkingsign.radiowaves.right")
                    .font(.system(size: 40)).foregroundStyle(Board.teal)
                Text("附近咪錶").font(.system(size: 16, weight: .semibold))
                Text("撳「掃一掃」用手機 GPS 更新")
                    .font(.system(size: 12)).foregroundStyle(Board.dim)
            }
        }
    }
}

// MARK: - 天氣全屏 skin

struct BoardWeatherSkin: View {
    @EnvironmentObject var coordinator: DashCoordinator
    private var w: WeatherService.Snapshot? { coordinator.cityData.weather }
    var body: some View {
        ZStack {
            LinearGradient(colors: [Board.hex(0x1B3A5B), Board.hex(0x0A131E)],
                           startPoint: .top, endPoint: .bottom)
            VStack(spacing: 8) {
                Text(w.map { CityFormat.weatherCondition($0.icon) } ?? "等待數據")
                    .font(.system(size: 18)).foregroundStyle(Board.hex(0xDCE6F0))
                Text(w.map { "\($0.tempC)°" } ?? "--")
                    .font(.system(size: 72, weight: .bold)).foregroundStyle(.white)
                Spacer()
                HStack {
                    Text(w.map { "高 \($0.tmax)°  低 \($0.tmin)°" } ?? "")
                    Spacer()
                    Text(w.map { "濕度 \($0.rhPct)%" } ?? "")
                }
                .font(.system(size: 13)).foregroundStyle(Board.hex(0xB8C6D6))
            }
            .padding(14)
            if let warn = w.flatMap({ CityFormat.weatherWarnings($0.warnMask).first }) {
                VStack { HStack { Spacer(); Text(warn).font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Board.amber, in: RoundedRectangle(cornerRadius: 4))
                    .foregroundStyle(.black) }; Spacer() }.padding(10)
            }
        }
    }
}

// MARK: - 過海收費全屏 skin

struct BoardTollSkin: View {
    private let names = ["紅隧", "東隧", "西隧"]
    private let cross: [TollEngine.Crossing] = [.cht, .ehc, .whc]
    private var sec: Int {
        let c = Calendar.current.dateComponents([.hour, .minute, .second], from: Date())
        return (c.hour ?? 0) * 3600 + (c.minute ?? 0) * 60 + (c.second ?? 0)
    }
    var body: some View {
        VStack(spacing: 6) {
            Text("易通行  過海隧道收費").font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white).frame(maxWidth: .infinity)
                .padding(.vertical, 6).background(Board.teal)
            ForEach(0..<3, id: \.self) { i in
                let r = TollEngine.query(cross[i], secOfDay: sec, sundayOrPH: false)
                HStack {
                    Text(names[i]).font(.system(size: 17, weight: .medium)).foregroundStyle(Board.text)
                    Text("$\(r.dollars)").font(.system(size: 30, weight: .bold)).foregroundStyle(Board.teal)
                        .padding(.leading, 8)
                    Spacer()
                    Text(r.nextChangeSec >= 86400 ? "全日劃一"
                         : String(format: "%02d:%02d 轉 $%d", r.nextChangeSec / 3600,
                                  (r.nextChangeSec % 3600) / 60, r.nextDollars))
                        .font(.system(size: 12)).foregroundStyle(Board.dim)
                }
                .padding(.horizontal, 14)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(RoundedRectangle(cornerRadius: 8).fill(Board.hex(0x12202A)))
            }
        }
        .padding(6).background(Board.hex(0x0A1016))
    }
}

// MARK: - 時鐘全屏 skin

struct BoardClockSkin: View {
    @EnvironmentObject var coordinator: DashCoordinator
    private var w: WeatherService.Snapshot? { coordinator.cityData.weather }
    private var timeStr: String { let f = DateFormatter(); f.dateFormat = "HH:mm"; return f.string(from: Date()) }
    private var dateStr: String {
        let f = DateFormatter(); f.locale = Locale(identifier: "zh_HK")
        f.dateFormat = "M月d日 EEEE"; return f.string(from: Date())
    }
    var body: some View {
        ZStack {
            LinearGradient(colors: [Board.hex(0x0A1016), Board.hex(0x0E1C22)],
                           startPoint: .top, endPoint: .bottom)
            VStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 3).fill(Board.teal).frame(width: 54, height: 5)
                Text(timeStr).font(.system(size: 76, weight: .bold)).foregroundStyle(.white)
                Text(dateStr).font(.system(size: 17)).foregroundStyle(Board.hex(0xB8C6D6))
                if let w { Text("\(w.tempC)°  濕度 \(w.rhPct)%").font(.system(size: 13))
                    .foregroundStyle(Board.teal) }
            }
        }
    }
}

// MARK: - 潮汐全屏 skin

struct BoardTideSkin: View {
    @EnvironmentObject var coordinator: DashCoordinator
    private var events: [TideService.Event] {
        coordinator.cityData.tideByStation.values.first?.prefix(2).map { $0 } ?? []
    }
    var body: some View {
        ZStack(alignment: .topLeading) {
            LinearGradient(colors: [Board.hex(0x081019), Board.hex(0x0C1E2C)],
                           startPoint: .top, endPoint: .bottom)
            GeometryReader { g in
                Path { p in
                    let midY = g.size.height * 0.6, amp = g.size.height * 0.14
                    p.move(to: CGPoint(x: 0, y: midY))
                    for x in stride(from: 0.0, through: 1.0, by: 0.02) {
                        p.addLine(to: CGPoint(x: x * g.size.width,
                                              y: midY - amp * sin(x * 2 * .pi)))
                    }
                }.stroke(Board.hex(0x1788AD), style: .init(lineWidth: 3, lineCap: .round))
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("潮汐").font(.system(size: 17)).foregroundStyle(Board.hex(0xB8C6D6))
                HStack(spacing: 30) {
                    ForEach(Array(events.prefix(2).enumerated()), id: \.offset) { _, e in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(e.kind == 0 ? "高潮" : "低潮").font(.system(size: 16, weight: .medium))
                                .foregroundStyle(e.kind == 0 ? Board.green : Board.hex(0x5B9BF6))
                            Text(CityFormat.tideTimeText(e.minOfDay)).font(.system(size: 24, weight: .bold))
                                .foregroundStyle(.white)
                            Text(String(format: "%.1f 米", Double(e.heightDm) / 10))
                                .font(.system(size: 12)).foregroundStyle(Board.hex(0x9FB3C4))
                        }
                    }
                }
            }.padding(14)
        }
    }
}
