// Every dashboard card's render view, keyed by DashKind. The driving cards
// (toll/harbour/routes/fuel) moved here verbatim from DashboardView; the nine
// city cards are new. All wrap the shared `Card` container (DashboardView.swift)
// and use Brand / WidgetFormat tokens. Views take plain values — the parent
// DashboardView observes the stores and feeds them in.
import SwiftUI

// MARK: - 隧道收費

struct TollCard: View {
    let now: Date
    let holidays: HolidayService

    var body: some View {
        let sec = Self.secondsOfDay(now)
        let sunPH = holidays.isSundayOrPH(now)

        Card(title: "隧道收費", icon: "dollarsign.circle.fill",
             trailing: sunPH ? "假日收費" : nil) {
            HStack(spacing: 10) {
                ForEach(TollEngine.Crossing.allCases, id: \.name) { c in
                    let r = TollEngine.query(c, secOfDay: sec, sundayOrPH: sunPH)
                    VStack(spacing: 6) {
                        Text(c.name).font(.caption).foregroundStyle(.secondary)
                        Text("$\(r.dollars)")
                            .font(.system(size: 26, weight: .bold, design: .rounded))
                            .monospacedDigit().foregroundStyle(.white)
                            .frame(maxWidth: .infinity).padding(.vertical, 10)
                            .background(Brand.teal, in: RoundedRectangle(cornerRadius: 12))
                        if let next = WidgetFormat.nextTollText(r, secOfDay: sec) {
                            Text(next).font(.system(size: 11)).foregroundStyle(.secondary)
                                .lineLimit(1).minimumScaleFactor(0.8)
                        } else {
                            Text("今日冇再轉").font(.system(size: 11)).foregroundStyle(.tertiary)
                        }
                    }
                }
            }
        }
    }

    static func secondsOfDay(_ date: Date) -> Int {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = WidgetFormat.hkTimeZone
        let c = cal.dateComponents([.hour, .minute, .second], from: date)
        return (c.hour ?? 0) * 3600 + (c.minute ?? 0) * 60 + (c.second ?? 0)
    }
}

// MARK: - 過海隧道行車時間

struct HarbourCard: View {
    @ObservedObject var live: LiveDataStore
    private let tunnels: [(name: String, toKln: UInt8, toHK: UInt8)] = [
        ("紅隧", 1, 4), ("東隧", 2, 5), ("西隧", 3, 6),
    ]

    var body: some View {
        Card(title: "過海隧道", icon: "car.fill",
             trailing: WidgetFormat.ageText(live.journeyFetchedAt)) {
            VStack(spacing: 0) {
                HStack {
                    Spacer().frame(width: 52)
                    Text("港 → 九").font(.caption2).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                    Text("九 → 港").font(.caption2).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                }
                .padding(.bottom, 6)
                ForEach(Array(tunnels.enumerated()), id: \.element.name) { i, t in
                    if i > 0 { Divider().padding(.vertical, 2) }
                    HStack {
                        Text(t.name).font(.body.weight(.medium))
                            .frame(width: 52, alignment: .leading)
                        MinutesCell(entry: live.journey[t.toKln])
                        MinutesCell(entry: live.journey[t.toHK])
                    }
                    .padding(.vertical, 5)
                }
            }
        }
    }
}

struct MinutesCell: View {
    let entry: DashProtocol.JourneyEntry?
    var body: some View {
        let m = entry?.minutes ?? DashProtocol.minutesNA
        let colour = entry?.colour ?? 0
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            Text(WidgetFormat.minutesText(m))
                .font(.system(size: 24, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(WidgetFormat.isLiveMinutes(m)
                                 ? Brand.journeyColour(colour) : Color.secondary)
            if WidgetFormat.isLiveMinutes(m) {
                Text("分").font(.caption2).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
    }
}

// MARK: - 主要幹道

struct RoutesCard: View {
    @ObservedObject var live: LiveDataStore
    var body: some View {
        Card(title: "主要幹道", icon: "arrow.triangle.branch") {
            VStack(spacing: 0) {
                ForEach(Array(SlotConfig.configurableSlots.enumerated()), id: \.element) { i, slot in
                    if i > 0 { Divider().padding(.vertical, 2) }
                    let opt = SlotConfig.selected(slot: slot)
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(opt.name).font(.body.weight(.medium))
                            Text("\(opt.location) → \(opt.destination)")
                                .font(.caption2).foregroundStyle(.tertiary)
                        }
                        Spacer()
                        MinutesCell(entry: live.journey[slot]).frame(width: 90)
                    }
                    .padding(.vertical, 6)
                }
            }
        }
    }
}

// MARK: - 油價

struct FuelCard: View {
    @ObservedObject var live: LiveDataStore
    private let typeNames = ["無鉛汽油", "特級無鉛", "柴油"]
    private let brandNames = ["中石化", "中國石油", "加德士", "埃索", "蜆殼"]

    var body: some View {
        Card(title: "最平油價", icon: "fuelpump.fill",
             trailing: live.hasFuel ? "消委會" : nil) {
            if !live.hasFuel {
                Text("暫時攞唔到油價").font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                HStack(spacing: 10) {
                    ForEach(live.cheapestFuel(), id: \.type) { c in
                        VStack(spacing: 3) {
                            Text(typeNames[c.type]).font(.caption2).foregroundStyle(.secondary)
                                .lineLimit(1).minimumScaleFactor(0.75)
                            Text(String(format: "$%d.%02d", c.cents / 100, c.cents % 100))
                                .font(.system(size: 19, weight: .bold, design: .rounded))
                                .monospacedDigit().foregroundStyle(Brand.teal)
                            Text(brandNames[c.brand]).font(.caption2).foregroundStyle(.tertiary)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
            }
        }
    }
}

// MARK: - 附近咪錶 (link to map tab)

struct MetersCard: View {
    let openMap: () -> Void
    var body: some View {
        Card(title: "附近咪錶", icon: "parkingsign.circle.fill") {
            Button(action: openMap) {
                HStack {
                    Text("喺地圖睇附近空位").font(.callout).foregroundStyle(Brand.teal)
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                }
            }
        }
    }
}

// MARK: - 天氣

struct WeatherCardView: View {
    let snapshot: WeatherService.Snapshot?

    var body: some View {
        Card(title: "天氣", icon: "cloud.sun.fill", trailing: "天文台") {
            if let s = snapshot {
                HStack(alignment: .top, spacing: 16) {
                    Image(systemName: CityFormat.weatherSymbol(s.icon))
                        .font(.system(size: 40)).symbolRenderingMode(.multicolor)
                        .frame(width: 56)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(Int(s.tempC))°")
                            .font(.system(size: 40, weight: .bold, design: .rounded))
                            .monospacedDigit()
                        Text(CityFormat.weatherCondition(s.icon)).font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 4) {
                        Label("\(Int(s.tmax))° / \(Int(s.tmin))°", systemImage: "thermometer.medium")
                            .font(.caption).foregroundStyle(.secondary)
                        Label("\(s.rhPct)%", systemImage: "humidity.fill")
                            .font(.caption).foregroundStyle(.secondary)
                        if s.uvX10 != 0xFF {
                            Label(String(format: "UV %.1f", Double(s.uvX10) / 10),
                                  systemImage: "sun.max.fill")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                let warnings = CityFormat.weatherWarnings(s.warnMask)
                if !warnings.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(warnings, id: \.self) { w in
                                Text(w).font(.caption2.weight(.medium))
                                    .padding(.horizontal, 8).padding(.vertical, 3)
                                    .background(Brand.amber.opacity(0.25),
                                                in: Capsule()).foregroundStyle(Brand.amber)
                            }
                        }
                    }
                    .padding(.top, 8)
                }
            } else {
                Text("載入中…").font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - 空氣質素

struct AQHICardView: View {
    let snapshot: AQHIService.Snapshot?

    var body: some View {
        Card(title: "空氣質素 AQHI", icon: "aqi.medium", trailing: "環保署") {
            if let s = snapshot {
                HStack(spacing: 20) {
                    band("一般", s.generalBand)
                    band("路邊", s.roadsideBand)
                    Spacer()
                    if s.risk > 0 {
                        VStack(alignment: .trailing, spacing: 2) {
                            Text("健康風險").font(.caption2).foregroundStyle(.secondary)
                            Text(CityFormat.aqhiRiskText(s.risk)).font(.subheadline.weight(.semibold))
                                .foregroundStyle(CityFormat.aqhiColour(max(s.generalBand, s.roadsideBand)))
                        }
                    }
                }
            } else {
                Text("載入中…").font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private func band(_ label: String, _ v: UInt8) -> some View {
        VStack(spacing: 3) {
            Text(label).font(.caption2).foregroundStyle(.secondary)
            Text(CityFormat.aqhiBandText(v))
                .font(.system(size: 28, weight: .bold, design: .rounded))
                .monospacedDigit().foregroundStyle(CityFormat.aqhiColour(v))
        }
    }
}

// MARK: - 潮汐

struct TideCardView: View {
    let stationName: String
    let events: [TideService.Event]

    var body: some View {
        Card(title: "潮汐 · \(stationName)", icon: "water.waves", trailing: "天文台") {
            if events.isEmpty {
                Text("載入中…").font(.callout).foregroundStyle(.secondary)
            } else {
                HStack(spacing: 24) {
                    ForEach(Array(events.enumerated()), id: \.offset) { _, e in
                        VStack(alignment: .leading, spacing: 3) {
                            Label(e.kind == 0 ? "高潮" : "低潮",
                                  systemImage: e.kind == 0 ? "arrow.up" : "arrow.down")
                                .font(.caption).foregroundStyle(e.kind == 0 ? Brand.teal : .secondary)
                            Text(CityFormat.tideTimeText(e.minOfDay))
                                .font(.system(size: 22, weight: .semibold, design: .rounded))
                                .monospacedDigit()
                            Text(String(format: "%.1f 米", Double(e.heightDm) / 10))
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                }
            }
        }
    }
}

// MARK: - 急症室等候

struct HospitalCardView: View {
    let name: String
    let band: UInt8

    var body: some View {
        Card(title: "急症室等候", icon: "cross.case.fill", trailing: "醫管局") {
            HStack {
                Text(name.isEmpty ? "未設定醫院" : name).font(.body.weight(.medium))
                Spacer()
                Text(CityFormat.hospitalBandText(band))
                    .font(.system(size: 20, weight: .semibold, design: .rounded))
                    .foregroundStyle(CityFormat.hospitalBandColour(band))
            }
        }
    }
}

// MARK: - 巴士/港鐵到站 (KMB 站牌式)

struct TransitCardView: View {
    /// One row per route/mode — like a real bus-pole display.
    let lines: [(label: String, etas: TransitService.ETAs?)]

    var body: some View {
        Card(title: "到站時間", icon: "bus.fill") {
            if lines.isEmpty {
                Text("未設定路線").font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { i, line in
                        if i > 0 { Divider().padding(.vertical, 4) }
                        row(line.label, line.etas)
                    }
                }
            }
        }
    }

    private func row(_ label: String, _ etas: TransitService.ETAs?) -> some View {
        let (route, dest) = CityFormat.transitSplitLabel(label)
        return HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(route.isEmpty ? label : route)
                    .font(.system(size: 22, weight: .bold, design: .rounded)).lineLimit(1)
                if !dest.isEmpty {
                    Text(dest).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 6)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                ForEach(0..<3, id: \.self) { i in
                    TransitETABadge(minutes: etas?.minutes[i] ?? DashProtocol.etaNA, primary: i == 0)
                }
            }
        }
    }
}

// MARK: - 停車場空位

struct CarparkCardView: View {
    let name: String
    let vacancy: CarparkService.Vacancy?
    let total: UInt16
    var hourlyRate: UInt16 = 0

    var body: some View {
        Card(title: "停車場空位", icon: "parkingsign",
             trailing: hourlyRate > 0 ? "$\(hourlyRate)/時" : nil) {
            HStack {
                Text(name.isEmpty ? "未設定停車場" : name).font(.body.weight(.medium))
                    .lineLimit(1)
                Spacer()
                if let v = vacancy {
                    if v.closed {
                        Text("已滿/暫停").font(.subheadline).foregroundStyle(Brand.red)
                    } else if v.vacant == 0xFFFF {
                        Text("--").font(.title2).foregroundStyle(.secondary)
                    } else {
                        HStack(alignment: .firstTextBaseline, spacing: 2) {
                            Text("\(v.vacant)")
                                .font(.system(size: 26, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(v.vacant == 0 ? Brand.red : Brand.green)
                            if total > 0 {
                                Text("/\(total)").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                } else {
                    Text("載入中…").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

// MARK: - 恒生指數

struct HSICardView: View {
    let snapshot: FinanceService.HSISnapshot?

    var body: some View {
        Card(title: "恒生指數", icon: "chart.line.uptrend.xyaxis",
             trailing: snapshot?.marketOpen == true ? "開市" : nil) {
            if let s = snapshot {
                let up = s.changeBp >= 0
                HStack(alignment: .firstTextBaseline) {
                    Text(CityFormat.hsiLevelText(s.levelX100))
                        .font(.system(size: 30, weight: .bold, design: .rounded))
                        .monospacedDigit()
                    Spacer()
                    Text(String(format: "%@%.2f%%", up ? "+" : "", Double(s.changeBp) / 100))
                        .font(.title3.weight(.semibold)).monospacedDigit()
                        .foregroundStyle(up ? Brand.green : Brand.red)
                }
            } else {
                Text("載入中…").font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - 匯率

struct FXCardView: View {
    let rates: [UInt8: UInt32]
    private let order: [(code: UInt8, name: String)] = [
        (1, "美元 USD"), (2, "人民幣 CNY"), (5, "日圓 JPY/100"),
    ]

    var body: some View {
        Card(title: "匯率 (兌港元)", icon: "coloncurrencysign.circle.fill", trailing: "ECB") {
            if rates.isEmpty {
                Text("載入中…").font(.callout).foregroundStyle(.secondary)
            } else {
                HStack(spacing: 10) {
                    ForEach(order, id: \.code) { pair in
                        VStack(spacing: 3) {
                            Text(pair.name).font(.caption2).foregroundStyle(.secondary)
                                .lineLimit(1).minimumScaleFactor(0.7)
                            Text(CityFormat.fxRateText(rates[pair.code]))
                                .font(.system(size: 18, weight: .bold, design: .rounded))
                                .monospacedDigit().foregroundStyle(Brand.teal)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
            }
        }
    }
}

// MARK: - 公眾假期

struct HolidayCardView: View {
    let next: (daysUntil: UInt8, month: UInt8, day: UInt8, name: String)?

    var body: some View {
        Card(title: "下個公眾假期", icon: "calendar", trailing: "1823") {
            if let h = next {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(h.name).font(.title3.weight(.semibold))
                        Text("\(h.month)月\(h.day)日").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 0) {
                        if h.daysUntil == 0 {
                            Text("今日").font(.title2.weight(.bold)).foregroundStyle(Brand.teal)
                        } else {
                            Text("\(h.daysUntil)")
                                .font(.system(size: 30, weight: .bold, design: .rounded))
                                .monospacedDigit().foregroundStyle(Brand.teal)
                            Text("日後").font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
            } else {
                Text("載入中…").font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - 特別交通消息

struct TrafficNewsCardView: View {
    let incidents: [TrafficNewsService.Incident]

    var body: some View {
        Card(title: "特別交通消息", icon: "exclamationmark.triangle.fill", trailing: "運輸署") {
            let active = incidents.filter { $0.status != 2 }
            if incidents.isEmpty {
                Text("載入中…").font(.callout).foregroundStyle(.secondary)
            } else if active.isEmpty {
                Label("暫無特別交通消息", systemImage: "checkmark.circle.fill")
                    .font(.callout).foregroundStyle(Brand.green)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(active.prefix(3), id: \.msgID) { inc in
                        HStack(alignment: .top, spacing: 6) {
                            Circle().fill(Brand.amber).frame(width: 6, height: 6).padding(.top, 5)
                            Text(inc.textCht).font(.caption).lineLimit(2)
                        }
                    }
                    if active.count > 3 {
                        Text("＋另外 \(active.count - 3) 宗").font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

// MARK: - 壽司郎排隊（最少人開緊嘅分店）

struct SushiroCardView: View {
    let stores: [SushiroService.Store]
    @EnvironmentObject var watcher: SushiroWatcher
    @State private var showSheet = false

    var body: some View {
        Card(title: "壽司郎排隊", icon: "fork.knife", trailing: "Sushiro") {
            content
        }
        .contentShape(Rectangle())
        .onTapGesture { showSheet = true }
        .sheet(isPresented: $showSheet) {
            SushiroWatchView(stores: stores).environmentObject(watcher)
        }
    }

    @ViewBuilder private var content: some View {
        if let w = watcher.watch, let s = stores.first(where: { $0.id == w.storeId }) {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(s.name).font(.subheadline.weight(.medium)).lineLimit(1)
                        Text(s.isOpen ? s.area : "休息中").font(.caption2).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 6)
                    waitBadge(s.waitMinutes)
                }
                if w.isTracking {
                    Divider()
                    HStack {
                        Text("你嘅籌 \(w.myNumber)").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        if let r = watcher.remaining {
                            Text(r == 0 ? "就到你！" : "仲差 \(r) 個號")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(r <= w.threshold ? Brand.red : Brand.teal)
                        } else {
                            Text("等緊叫號…").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        } else {
            let open = stores.filter { $0.isOpen }.sorted { $0.waitMinutes < $1.waitMinutes }
            if stores.isEmpty {
                Text("載入中…").font(.callout).foregroundStyle(.secondary)
            } else if open.isEmpty {
                Text("暫時全部分店休息").font(.callout).foregroundStyle(.secondary)
            } else {
                VStack(spacing: 7) {
                    ForEach(open.prefix(3)) { s in
                        HStack {
                            VStack(alignment: .leading, spacing: 0) {
                                Text(s.name).font(.subheadline).lineLimit(1)
                                Text(s.area).font(.caption2).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 6)
                            waitBadge(s.waitMinutes)
                        }
                    }
                    Text("撳一下揀分店 / 設定輪候提醒")
                        .font(.caption2).foregroundStyle(Brand.teal)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private func waitBadge(_ m: Int) -> some View {
        let colour: Color = m == 0 ? Brand.green : (m < 30 ? Brand.teal : (m < 60 ? Brand.amber : Brand.red))
        return HStack(alignment: .firstTextBaseline, spacing: 2) {
            Text(m == 0 ? "即座" : "\(m)")
                .font(.title3.weight(.bold)).monospacedDigit()
            if m > 0 { Text("分").font(.caption2) }
        }
        .foregroundStyle(colour)
    }
}

// MARK: - 日出日落 / 月出月落

struct AstronomyCardView: View {
    let snapshot: AstronomyService.Snapshot?

    var body: some View {
        Card(title: "日出日落", icon: "sunrise.fill", trailing: "天文台") {
            if let s = snapshot {
                HStack(spacing: 12) {
                    item("日出", "sunrise.fill", s.sunrise, Brand.amber)
                    item("日落", "sunset.fill", s.sunset, Brand.red)
                    item("月出", "moon.stars.fill", s.moonrise, Brand.teal)
                    item("月落", "moon.fill", s.moonset, Color.gray)
                }
            } else {
                Text("載入中…").font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private func item(_ label: String, _ icon: String, _ time: String, _ colour: Color) -> some View {
        VStack(spacing: 3) {
            Image(systemName: icon).font(.callout).foregroundStyle(colour)
            Text(time.isEmpty ? "—" : time)
                .font(.subheadline.weight(.semibold)).monospacedDigit()
            Text(label).font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }
}

// MARK: - 閃電

struct LightningCardView: View {
    let snapshot: LightningService.Snapshot?

    var body: some View {
        Card(title: "閃電", icon: "bolt.fill", trailing: "天文台") {
            if let s = snapshot {
                if s.totalCount == 0 {
                    Label("過去一小時無閃電", systemImage: "checkmark.circle.fill")
                        .font(.callout).foregroundStyle(Brand.green)
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("\(s.totalCount)")
                            .font(.system(size: 34, weight: .bold, design: .rounded))
                            .monospacedDigit().foregroundStyle(Brand.amber)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("次 · 過去一小時").font(.caption).foregroundStyle(.secondary)
                            if !s.activeRegions.isEmpty {
                                Text(s.activeRegions.joined(separator: "、"))
                                    .font(.caption2).lineLimit(1)
                            }
                        }
                    }
                }
            } else {
                Text("載入中…").font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}
