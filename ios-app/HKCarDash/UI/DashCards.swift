// Every dashboard card's render view, keyed by DashKind. Styled in the warm
// ivory, ink, vermilion and teal Hong Kong editorial palette with compact (1-col)
// and wide (2-col) responsive layouts. Bus artwork uses the Codex-supplied
// Image("ArrivalBus") asset from Shared/TransitArtwork.xcassets.
import SwiftUI

/// Display bundle for one transit line fed into TransitCardView.
struct TransitDisplayLine {
    let label: String
    let op: String
    let etas: TransitService.ETAs?
    let freshness: TransitFreshness
    var stopId: String? = nil
    var stopName: String? = nil
    var route: String? = nil
    var destName: String? = nil
    var dir: String? = nil
    var serviceType: String? = nil
    var stopSeq: Int? = nil
}

// MARK: - 隧道收費

struct TollCard: View {
    let now: Date
    let holidays: HolidayService
    var isCompact: Bool = false

    var body: some View {
        let sec = Self.secondsOfDay(now)
        let sunPH = holidays.isSundayOrPH(now)

        VStack(alignment: .leading, spacing: isCompact ? 8 : 10) {
            HStack {
                Label("過海收費", systemImage: "dollarsign.circle.fill")
                    .font((isCompact ? Font.caption : Font.subheadline).weight(.bold))
                    .foregroundStyle(.white)
                Spacer()
                if sunPH {
                    Text("假日")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(Brand.hkTeal)
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .background(Brand.ivoryCard, in: Capsule())
                }
            }

            if isCompact {
                VStack(spacing: 6) {
                    ForEach(TollEngine.Crossing.allCases, id: \.name) { c in
                        let r = TollEngine.query(c, secOfDay: sec, sundayOrPH: sunPH)
                        HStack(alignment: .firstTextBaseline) {
                            Text(c.name)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.white.opacity(0.85))
                            Spacer()
                            Text("$\(r.dollars)")
                                .font(.system(size: 20, weight: .heavy, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(Brand.ivoryCard)
                        }
                    }
                }
            } else {
                HStack(spacing: 10) {
                    ForEach(TollEngine.Crossing.allCases, id: \.name) { c in
                        let r = TollEngine.query(c, secOfDay: sec, sundayOrPH: sunPH)
                        VStack(spacing: 5) {
                            Text(c.name)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.white.opacity(0.85))
                            Text("$\(r.dollars)")
                                .font(.system(size: 28, weight: .heavy, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(Brand.ivoryCard)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                                .background(.white.opacity(0.14),
                                            in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            if let next = WidgetFormat.nextTollText(r, secOfDay: sec) {
                                Text(next)
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(.white.opacity(0.82))
                                    .lineLimit(1).minimumScaleFactor(0.75)
                            } else {
                                Text("今日冇再轉")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.white.opacity(0.6))
                            }
                        }
                    }
                }
            }
        }
        .padding(isCompact ? 12 : 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Brand.hkTeal, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Brand.inkBorder, lineWidth: 1.6)
        )
        .shadow(color: Brand.ink.opacity(0.08), radius: 5, x: 0, y: 2)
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
    var isCompact: Bool = false
    private let tunnels: [(name: String, toKln: UInt8, toHK: UInt8)] = [
        ("紅隧", 1, 4), ("東隧", 2, 5), ("西隧", 3, 6),
    ]

    var body: some View {
        Card(title: "過海隧道", icon: "car.fill",
             trailing: isCompact ? nil : WidgetFormat.ageText(live.journeyFetchedAt),
             isCompact: isCompact) {
            VStack(spacing: 0) {
                HStack {
                    Spacer().frame(width: isCompact ? 34 : 52)
                    Text("港→九").font(.caption2.weight(.medium)).foregroundStyle(Brand.inkMuted)
                        .frame(maxWidth: .infinity)
                    Text("九→港").font(.caption2.weight(.medium)).foregroundStyle(Brand.inkMuted)
                        .frame(maxWidth: .infinity)
                }
                .padding(.bottom, 4)
                ForEach(Array(tunnels.enumerated()), id: \.element.name) { i, t in
                    if i > 0 { Divider().overlay(Brand.ink.opacity(0.1)).padding(.vertical, 2) }
                    HStack {
                        Text(t.name)
                            .font((isCompact ? Font.caption : Font.body).weight(.semibold))
                            .foregroundStyle(Brand.ink)
                            .frame(width: isCompact ? 34 : 52, alignment: .leading)
                        MinutesCell(entry: live.journey[t.toKln], compact: isCompact)
                        MinutesCell(entry: live.journey[t.toHK], compact: isCompact)
                    }
                    .padding(.vertical, isCompact ? 3 : 5)
                }
            }
        }
    }
}

struct MinutesCell: View {
    let entry: DashProtocol.JourneyEntry?
    var compact: Bool = false
    var body: some View {
        let m = entry?.minutes ?? DashProtocol.minutesNA
        let colour = entry?.colour ?? 0
        HStack(alignment: .firstTextBaseline, spacing: 2) {
            Text(WidgetFormat.minutesText(m))
                .font(.system(size: compact ? 17 : 23, weight: .heavy, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(WidgetFormat.isLiveMinutes(m)
                                 ? Brand.journeyColour(colour) : Brand.inkMuted)
            if WidgetFormat.isLiveMinutes(m) && !compact {
                Text("分").font(.caption2).foregroundStyle(Brand.inkMuted)
            }
        }
        .frame(maxWidth: .infinity)
    }
}

// MARK: - 主要幹道

struct RoutesCard: View {
    @ObservedObject var live: LiveDataStore
    var isCompact: Bool = false
    var body: some View {
        Card(title: "主要幹道", icon: "arrow.triangle.branch", isCompact: isCompact) {
            VStack(spacing: 0) {
                ForEach(Array(SlotConfig.configurableSlots.enumerated()), id: \.element) { i, slot in
                    if i > 0 { Divider().overlay(Brand.ink.opacity(0.1)).padding(.vertical, 2) }
                    let opt = SlotConfig.selected(slot: slot)
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(opt.name)
                                .font((isCompact ? Font.caption : Font.body).weight(.semibold))
                                .foregroundStyle(Brand.ink)
                                .lineLimit(1)
                            if !isCompact {
                                Text("\(opt.location) → \(opt.destination)")
                                    .font(.caption2).foregroundStyle(Brand.inkMuted)
                            }
                        }
                        Spacer(minLength: 4)
                        MinutesCell(entry: live.journey[slot], compact: isCompact)
                            .frame(width: isCompact ? 46 : 84)
                    }
                    .padding(.vertical, isCompact ? 3 : 5)
                }
            }
        }
    }
}

// MARK: - 油價

struct FuelCard: View {
    @ObservedObject var live: LiveDataStore
    var isCompact: Bool = false
    private let typeNames = ["無鉛汽油", "特級無鉛", "柴油"]
    private let brandNames = ["中石化", "中國石油", "加德士", "埃索", "蜆殼"]

    var body: some View {
        Card(title: "最平油價", icon: "fuelpump.fill",
             trailing: (!isCompact && live.hasFuel) ? "消委會" : nil,
             isCompact: isCompact) {
            if !live.hasFuel {
                Text("暫時攞唔到油價").font(.callout).foregroundStyle(Brand.inkMuted)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else if isCompact {
                VStack(spacing: 5) {
                    ForEach(live.cheapestFuel(), id: \.type) { c in
                        HStack {
                            Text(typeNames[c.type])
                                .font(.caption2).foregroundStyle(Brand.inkMuted)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            Text(String(format: "$%d.%02d", c.cents / 100, c.cents % 100))
                                .font(.system(size: 15, weight: .bold, design: .rounded))
                                .monospacedDigit().foregroundStyle(Brand.hkTeal)
                        }
                    }
                }
            } else {
                HStack(spacing: 10) {
                    ForEach(live.cheapestFuel(), id: \.type) { c in
                        VStack(spacing: 3) {
                            Text(typeNames[c.type]).font(.caption2.weight(.medium))
                                .foregroundStyle(Brand.inkMuted)
                                .lineLimit(1).minimumScaleFactor(0.75)
                            Text(String(format: "$%d.%02d", c.cents / 100, c.cents % 100))
                                .font(.system(size: 20, weight: .heavy, design: .rounded))
                                .monospacedDigit().foregroundStyle(Brand.hkTeal)
                            Text(brandNames[c.brand]).font(.caption2).foregroundStyle(Brand.inkMuted)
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
    var isCompact: Bool = false
    let openMap: () -> Void
    var body: some View {
        Card(title: "附近咪錶", icon: "parkingsign.circle.fill", isCompact: isCompact) {
            Button(action: openMap) {
                HStack {
                    Text(isCompact ? "地圖睇空位" : "喺地圖睇附近咪錶、停車場及充電")
                        .font((isCompact ? Font.caption : Font.callout).weight(.semibold))
                        .foregroundStyle(Brand.hkTeal)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right").font(.caption.weight(.bold))
                        .foregroundStyle(Brand.hkTeal)
                }
            }
            .buttonStyle(.plain)
        }
    }
}

// MARK: - 天氣

struct WeatherCardView: View {
    let snapshot: WeatherService.Snapshot?
    var isCompact: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: isCompact ? 6 : 10) {
            HStack {
                Text("天氣")
                    .font((isCompact ? Font.subheadline : Font.headline).weight(.bold))
                    .foregroundStyle(Brand.ink)
                Spacer()
                if !isCompact {
                    Text("天文台")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(Brand.inkMuted)
                }
            }

            if let s = snapshot {
                if isCompact {
                    HStack(alignment: .center, spacing: 6) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(Int(s.tempC))°")
                                .font(.system(size: 42, weight: .heavy, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(Brand.ink)
                            Text("\(Int(s.tmax))° / \(Int(s.tmin))° · \(s.rhPct)%")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(Brand.inkMuted)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 2)
                        Image(systemName: CityFormat.weatherSymbol(s.icon))
                            .font(.system(size: 32))
                            .symbolRenderingMode(.multicolor)
                    }
                } else {
                    HStack(alignment: .top, spacing: 14) {
                        Image(systemName: CityFormat.weatherSymbol(s.icon))
                            .font(.system(size: 44)).symbolRenderingMode(.multicolor)
                            .frame(width: 56)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(Int(s.tempC))°")
                                .font(.system(size: 44, weight: .heavy, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(Brand.ink)
                            Text(CityFormat.weatherCondition(s.icon))
                                .font(.caption.weight(.medium))
                                .foregroundStyle(Brand.inkMuted)
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 4) {
                            Label("\(Int(s.tmax))° / \(Int(s.tmin))°", systemImage: "thermometer.medium")
                                .font(.caption).foregroundStyle(Brand.ink)
                            Label("\(s.rhPct)%", systemImage: "humidity.fill")
                                .font(.caption).foregroundStyle(Brand.ink)
                            if s.uvX10 != 0xFF {
                                Label(String(format: "UV %.1f", Double(s.uvX10) / 10),
                                      systemImage: "sun.max.fill")
                                    .font(.caption).foregroundStyle(Brand.ink)
                            }
                        }
                    }
                }

                let warnings = CityFormat.weatherWarnings(s.warnMask)
                if !warnings.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(warnings, id: \.self) { w in
                                Text(w).font(.caption2.weight(.bold))
                                    .padding(.horizontal, 8).padding(.vertical, 3)
                                    .background(Brand.vermilion, in: Capsule())
                                    .foregroundStyle(.white)
                            }
                        }
                    }
                }
            } else {
                Text("載入中…").font(.callout).foregroundStyle(Brand.inkMuted)
            }
        }
        .padding(isCompact ? 13 : 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            LinearGradient(colors: [Brand.sunTop, Brand.sunBottom],
                           startPoint: .topTrailing, endPoint: .bottomLeading),
            in: RoundedRectangle(cornerRadius: 18, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Brand.inkBorder.opacity(0.85), lineWidth: 1.5)
        )
        .shadow(color: Brand.ink.opacity(0.06), radius: 5, x: 0, y: 2)
    }
}

// MARK: - 空氣質素

struct AQHICardView: View {
    let snapshot: AQHIService.Snapshot?
    var isCompact: Bool = false

    var body: some View {
        Card(title: isCompact ? "空氣質素" : "空氣質素 AQHI", icon: "aqi.medium",
             trailing: isCompact ? nil : "環保署", isCompact: isCompact) {
            if let s = snapshot {
                HStack(spacing: isCompact ? 12 : 20) {
                    band("一般", s.generalBand)
                    band("路邊", s.roadsideBand)
                    Spacer(minLength: 2)
                    if s.risk > 0 {
                        VStack(alignment: .trailing, spacing: 2) {
                            Text("風險").font(.caption2).foregroundStyle(Brand.inkMuted)
                            Text(CityFormat.aqhiRiskText(s.risk))
                                .font((isCompact ? Font.caption : Font.subheadline).weight(.bold))
                                .foregroundStyle(CityFormat.aqhiColour(max(s.generalBand, s.roadsideBand)))
                        }
                    }
                }
            } else {
                Text("載入中…").font(.callout).foregroundStyle(Brand.inkMuted)
            }
        }
    }

    private func band(_ label: String, _ v: UInt8) -> some View {
        VStack(spacing: 2) {
            Text(label).font(.caption2).foregroundStyle(Brand.inkMuted)
            Text(CityFormat.aqhiBandText(v))
                .font(.system(size: isCompact ? 24 : 28, weight: .heavy, design: .rounded))
                .monospacedDigit().foregroundStyle(CityFormat.aqhiColour(v))
        }
    }
}

// MARK: - 潮汐

struct TideCardView: View {
    let stationName: String
    let events: [TideService.Event]
    var isCompact: Bool = false

    var body: some View {
        Card(title: isCompact ? stationName : "潮汐 · \(stationName)",
             icon: "water.waves", trailing: isCompact ? nil : "天文台",
             isCompact: isCompact) {
            if events.isEmpty {
                Text("載入中…").font(.callout).foregroundStyle(Brand.inkMuted)
            } else {
                HStack(spacing: isCompact ? 10 : 24) {
                    ForEach(Array(events.prefix(isCompact ? 2 : 4).enumerated()), id: \.offset) { _, e in
                        VStack(alignment: .leading, spacing: 2) {
                            Label(e.kind == 0 ? "高潮" : "低潮",
                                  systemImage: e.kind == 0 ? "arrow.up" : "arrow.down")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(e.kind == 0 ? Brand.hkTeal : Brand.inkMuted)
                            Text(CityFormat.tideTimeText(e.minOfDay))
                                .font(.system(size: isCompact ? 17 : 22, weight: .bold, design: .rounded))
                                .monospacedDigit().foregroundStyle(Brand.ink)
                            Text(String(format: "%.1f 米", Double(e.heightDm) / 10))
                                .font(.caption2).foregroundStyle(Brand.inkMuted)
                        }
                    }
                    Spacer(minLength: 0)
                }
            }
        }
    }
}

// MARK: - 急症室等候

struct HospitalCardView: View {
    let name: String
    let band: UInt8
    var isCompact: Bool = false

    var body: some View {
        Card(title: "急症室", icon: "cross.case.fill",
             trailing: isCompact ? nil : "醫管局", isCompact: isCompact) {
            if isCompact {
                VStack(alignment: .leading, spacing: 4) {
                    Text(name.isEmpty ? "未設定醫院" : name)
                        .font(.caption.weight(.semibold)).foregroundStyle(Brand.ink)
                        .lineLimit(1)
                    Text(CityFormat.hospitalBandText(band))
                        .font(.system(size: 20, weight: .heavy, design: .rounded))
                        .foregroundStyle(CityFormat.hospitalBandColour(band))
                }
            } else {
                HStack {
                    Text(name.isEmpty ? "未設定醫院" : name)
                        .font(.body.weight(.semibold)).foregroundStyle(Brand.ink)
                    Spacer()
                    Text(CityFormat.hospitalBandText(band))
                        .font(.system(size: 22, weight: .heavy, design: .rounded))
                        .foregroundStyle(CityFormat.hospitalBandColour(band))
                }
            }
        }
    }
}

// MARK: - 巴士/港鐵到站 (KMB Arrivals Hero App Card using Codex ArrivalBus asset)

struct TransitCardView: View {
    let lines: [TransitDisplayLine]
    var now: Date = Date()
    var isCompact: Bool = false
    var onConfigure: (() -> Void)? = nil
    var onOpenMapStop: ((TransitDisplayLine) -> Void)? = nil
    var busAlerts: BusAlertManager? = nil
    var onOpenBusAlert: ((BusAlertTarget) -> Void)? = nil

    private var isSingleKMBBoard: Bool {
        lines.count == 1 && lines.first?.op == "kmb"
    }

    var body: some View {
        Group {
            if isSingleKMBBoard, let kmb = lines.first {
                pinkKMBStationBoard(kmb)
            } else {
                standardTransitCard
            }
        }
    }

    // MARK: Single-KMB Pink Station Board (香港有格 Phase A)

    private func pinkKMBStationBoard(_ line: TransitDisplayLine) -> some View {
        let split = CityFormat.transitSplitLabel(line.label)
        let routeTitle = (line.route?.isEmpty == false)
            ? line.route!
            : (split.route.isEmpty ? line.label : split.route)
        let destText: String = {
            if let d = line.destName, !d.isEmpty { return "往 \(d)" }
            if !split.dest.isEmpty { return split.dest }
            return ""
        }()
        let exactStopName = line.stopName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let isSpecial = (line.serviceType?.isEmpty == false) && line.serviceType != "1"
        let alertTarget = BusAlertTarget.from(displayLine: line)

        return VStack(spacing: 0) {
            if isCompact {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .center, spacing: 6) {
                        kmbRouteBadge(routeTitle, compact: true)
                        if isSpecial, let st = line.serviceType {
                            Text("特\(st)")
                                .font(Brand.textMedium(10, relativeTo: .caption2))
                                .foregroundStyle(Brand.kmbRed)
                                .padding(.horizontal, 5).padding(.vertical, 2)
                                .background(Brand.ivoryCard, in: Capsule())
                        }
                        Spacer(minLength: 2)
                        Image("ArrivalBus")
                            .resizable()
                            .scaledToFit()
                            .frame(height: 28)
                            .accessibilityHidden(true)
                    }

                    if !exactStopName.isEmpty {
                        Label(exactStopName, systemImage: "mappin.and.ellipse")
                            .font(Brand.textMedium(11, relativeTo: .caption2))
                            .foregroundStyle(Brand.ink)
                            .lineLimit(1)
                    }

                    if !destText.isEmpty {
                        Text(destText)
                            .font(Brand.displayExtraBold(12, relativeTo: .caption))
                            .foregroundStyle(Brand.inkMuted)
                            .lineLimit(1)
                    }

                    heroPrimaryETA(line, compact: true)

                    HStack(spacing: 6) {
                        if let stopId = line.stopId, !stopId.isEmpty, let onOpenMapStop {
                            Button { onOpenMapStop(line) } label: {
                                Label("地圖睇站", systemImage: "map.fill")
                                    .font(Brand.textMedium(11, relativeTo: .caption2))
                                    .foregroundStyle(Brand.kmbRed)
                                    .padding(.horizontal, 8).padding(.vertical, 4)
                                    .background(Brand.ivoryCard, in: Capsule())
                                    .overlay(Capsule().strokeBorder(Brand.stationPinkBorder.opacity(0.6), lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("喺地圖睇\(exactStopName.isEmpty ? routeTitle : exactStopName)巴士站")
                            .accessibilityHint("切換去地圖並揀選同一個巴士站")
                        }
                        if let alertTarget, let busAlerts, let onOpenBusAlert {
                            BusAlertBellButton(target: alertTarget, manager: busAlerts, compact: true) {
                                onOpenBusAlert(alertTarget)
                            }
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.top, 11)
                .padding(.bottom, 9)
            } else {
                HStack(alignment: .center, spacing: 10) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .center, spacing: 7) {
                            kmbRouteBadge(routeTitle, compact: false)
                            if isSpecial, let st = line.serviceType {
                                Text("特別班 \(st)")
                                    .font(Brand.textMedium(11, relativeTo: .caption2))
                                    .foregroundStyle(Brand.kmbRed)
                                    .padding(.horizontal, 7).padding(.vertical, 3)
                                    .background(Brand.ivoryCard, in: Capsule())
                                    .overlay(Capsule().strokeBorder(Brand.stationPinkBorder.opacity(0.55), lineWidth: 1))
                            }
                            Spacer(minLength: 2)
                            if let alertTarget, let busAlerts, let onOpenBusAlert {
                                BusAlertBellButton(target: alertTarget, manager: busAlerts) {
                                    onOpenBusAlert(alertTarget)
                                }
                            }
                            if let stopId = line.stopId, !stopId.isEmpty, let onOpenMapStop {
                                Button { onOpenMapStop(line) } label: {
                                    Label("地圖睇站", systemImage: "map.fill")
                                        .font(Brand.textMedium(12, relativeTo: .caption))
                                        .foregroundStyle(Brand.kmbRed)
                                        .padding(.horizontal, 10).padding(.vertical, 5)
                                        .background(Brand.ivoryCard, in: Capsule())
                                        .overlay(Capsule().strokeBorder(Brand.stationPinkBorder.opacity(0.65), lineWidth: 1))
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("喺地圖睇\(exactStopName.isEmpty ? routeTitle : exactStopName)巴士站")
                                .accessibilityHint("切換去地圖並揀選同一個巴士站")
                            }
                        }

                        if !exactStopName.isEmpty {
                            HStack(spacing: 4) {
                                Image(systemName: "mappin.and.ellipse")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(Brand.kmbRed)
                                Text(exactStopName)
                                    .font(Brand.textMedium(13, relativeTo: .subheadline))
                                    .foregroundStyle(Brand.ink)
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(Brand.ivoryCard.opacity(0.85), in: Capsule())
                        }

                        if !destText.isEmpty {
                            Text(destText)
                                .font(Brand.displayExtraBold(17, relativeTo: .headline))
                                .foregroundStyle(Brand.ink)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }

                        heroPrimaryETA(line, compact: false)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Image("ArrivalBus")
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: 132, maxHeight: 110)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .padding(.bottom, 12)
            }

            heroFooterBar(line)
        }
        .background(
            LinearGradient(
                colors: [Brand.stationPink, Brand.stationPinkSoft],
                startPoint: .topLeading,
                endPoint: .bottomTrailing)
        )
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(Brand.inkBorder, lineWidth: 1.8)
        )
        .shadow(color: Brand.ink.opacity(0.08), radius: 6, x: 0, y: 3)
    }

    private func kmbRouteBadge(_ text: String, compact: Bool) -> some View {
        Text(text)
            .font(Brand.displayHeavy(compact ? 16 : 24, relativeTo: compact ? .subheadline : .title2))
            .foregroundStyle(Brand.ivoryCard)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .padding(.horizontal, compact ? 10 : 14)
            .padding(.vertical, compact ? 3 : 5)
            .background(Brand.kmbRed,
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Brand.inkBorder.opacity(0.6), lineWidth: 1.2)
            )
    }

    // MARK: Standard multi-route & non-KMB card (preserved)

    private var standardTransitCard: some View {
        VStack(spacing: 0) {
            if let hero = lines.first {
                if isCompact {
                    compactHeroBody(hero)
                } else {
                    wideHeroBody(hero)
                    if lines.count > 1 {
                        additionalLinesSection(Array(lines.dropFirst()))
                    }
                }
                heroFooterBar(hero)
            } else {
                emptyHeroBody
            }
        }
        .background(Brand.ivoryCard)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(Brand.inkBorder, lineWidth: 1.8)
        )
        .shadow(color: Brand.ink.opacity(0.08), radius: 6, x: 0, y: 3)
    }

    // MARK: Wide hero body

    private func wideHeroBody(_ line: TransitDisplayLine) -> some View {
        let split = CityFormat.transitSplitLabel(line.label)
        let routeTitle = split.route.isEmpty ? line.label : split.route
        let isMTR = line.op == "mtr"

        return HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 6) {
                routeBadge(routeTitle, isMTR: isMTR, compact: false)

                if !split.dest.isEmpty {
                    Text(split.dest)
                        .font(.headline.weight(.bold))
                        .foregroundStyle(Brand.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }

                heroPrimaryETA(line, compact: false)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Image("ArrivalBus")
                .resizable()
                .scaledToFit()
                .frame(maxWidth: 146, maxHeight: 118)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 12)
    }

    // MARK: Compact hero body

    private func compactHeroBody(_ line: TransitDisplayLine) -> some View {
        let split = CityFormat.transitSplitLabel(line.label)
        let routeTitle = split.route.isEmpty ? line.label : split.route
        let isMTR = line.op == "mtr"

        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 6) {
                routeBadge(routeTitle, isMTR: isMTR, compact: true)
                Spacer(minLength: 2)
                Image("ArrivalBus")
                    .resizable()
                    .scaledToFit()
                    .frame(height: 30)
                    .accessibilityHidden(true)
            }

            if !split.dest.isEmpty {
                Text(split.dest)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Brand.ink)
                    .lineLimit(1)
            }

            heroPrimaryETA(line, compact: true)

            if lines.count > 1 {
                Text("＋另外 \(lines.count - 1) 條路線")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(Brand.inkMuted)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 11)
        .padding(.bottom, 9)
    }

    // MARK: Additional routes (preserves multi-line bus-pole cards)

    private func additionalLinesSection(_ extra: [TransitDisplayLine]) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(extra.enumerated()), id: \.offset) { _, line in
                Divider().overlay(Brand.ink.opacity(0.14)).padding(.horizontal, 16)
                let split = CityFormat.transitSplitLabel(line.label)
                HStack(spacing: 8) {
                    Text(split.route.isEmpty ? line.label : split.route)
                        .font(.subheadline.weight(.heavy))
                        .foregroundStyle(Brand.ink)
                        .lineLimit(1)
                    if !split.dest.isEmpty {
                        Text(split.dest)
                            .font(.caption)
                            .foregroundStyle(Brand.inkMuted)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        ForEach(0..<2, id: \.self) { i in
                            TransitETABadge(minutes: etaMinute(line.etas, at: i), primary: i == 0)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }
        }
    }

    // MARK: Ink-navy footer strip (next bus + truthful freshness / stale / no data)

    private func heroFooterBar(_ line: TransitDisplayLine) -> some View {
        let nextSecond = etaMinute(line.etas, at: 1)
        let nextThird = etaMinute(line.etas, at: 2)
        let isStale = line.freshness.isStale(now: now)
        let status = line.freshness.appStatusText(now: now)

        return HStack(spacing: 6) {
            if isCompact {
                if nextSecond < DashProtocol.etaNoService {
                    Text("下班 \(nextSecond == DashProtocol.etaArriving ? "即到" : "\(nextSecond)分")")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(Brand.ivoryCard)
                        .lineLimit(1)
                }
                Spacer(minLength: 2)
                Text(status)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(isStale ? Brand.sunTop : Brand.ivoryCard.opacity(0.85))
                    .lineLimit(1)
            } else {
                Text(nextArrivalSummary(line: line, second: nextSecond, third: nextThird, flags: line.etas?.flags ?? 0))
                    .font(Brand.textMedium(14, relativeTo: .subheadline))
                    .foregroundStyle(Brand.ivoryCard)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 6)
                Text(status)
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(isStale ? Brand.ink : Brand.ivoryCard.opacity(0.9))
                    .padding(.horizontal, isStale ? 7 : 0)
                    .padding(.vertical, isStale ? 2 : 0)
                    .background(isStale ? Brand.sunTop : Color.clear, in: Capsule())
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, isCompact ? 12 : 16)
        .padding(.vertical, isCompact ? 7 : 10)
        .frame(maxWidth: .infinity)
        .background(Brand.inkNavy)
    }

    private func nextArrivalSummary(line: TransitDisplayLine, second: UInt8, third: UInt8, flags: UInt8) -> String {
        let s2Sched = line.etas?.isScheduled(at: 1) == true
        let s3Sched = line.etas?.isScheduled(at: 2) == true
        let p2 = s2Sched ? "原定 " : ""
        let p3 = s3Sched ? "原定 " : ""
        if second == DashProtocol.etaArriving {
            return "下一班  \(p2)即將到達"
        }
        if second < DashProtocol.etaNoService {
            if third < DashProtocol.etaNoService {
                return "下一班  \(p2)\(second) 分鐘 · \(p3)\(third) 分鐘"
            }
            return "下一班  \(p2)\(second) 分鐘"
        }
        if flags & 0x01 != 0 {
            return "原定班次 · 未有實時定位"
        }
        return "暫無下一班資料"
    }

    @ViewBuilder
    private func heroPrimaryETA(_ line: TransitDisplayLine, compact: Bool) -> some View {
        let first = etaMinute(line.etas, at: 0)
        let flags = line.etas?.flags ?? 0
        let delayed = (flags & 0x04) != 0
        let firstScheduled = line.etas?.isScheduled(at: 0) == true

        HStack(alignment: .firstTextBaseline, spacing: 4) {
            switch first {
            case DashProtocol.etaArriving:
                Text("即將到達")
                    .font(Brand.displayHeavy(compact ? 22 : 34, relativeTo: compact ? .title3 : .largeTitle))
                    .foregroundStyle(Brand.vermilion)
                    .minimumScaleFactor(0.75)
                    .lineLimit(1)
            case DashProtocol.etaNoService:
                Text("尾班已開")
                    .font(Brand.displayExtraBold(compact ? 18 : 26, relativeTo: .title3))
                    .foregroundStyle(Brand.inkMuted)
            case DashProtocol.etaNA:
                if (flags & 0x01) != 0 {
                    Text("原定班次")
                        .font(Brand.displayExtraBold(compact ? 18 : 24, relativeTo: .title3))
                        .foregroundStyle(Brand.inkMuted)
                } else {
                    Text(line.freshness.loadAttempted ? "暫無資料" : "載入中…")
                        .font(Brand.displayExtraBold(compact ? 18 : 24, relativeTo: .title3))
                        .foregroundStyle(Brand.inkMuted)
                }
            default:
                Text("\(first)")
                    .font(Brand.displayHeavy(compact ? 36 : 52, relativeTo: .largeTitle))
                    .monospacedDigit()
                    .foregroundStyle(firstScheduled ? Brand.inkMuted : Brand.ink)
                Text("分鐘")
                    .font(Brand.displayExtraBold(compact ? 14 : 20, relativeTo: .headline))
                    .foregroundStyle(firstScheduled ? Brand.inkMuted : Brand.ink)
            }

            if firstScheduled && first < DashProtocol.etaNoService {
                Text("原定")
                    .font(Brand.textMedium(10, relativeTo: .caption2))
                    .foregroundStyle(Brand.ink)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Brand.sunTop, in: Capsule())
            }

            if delayed {
                Text("延誤")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Brand.vermilion, in: Capsule())
            }
        }
    }

    private func routeBadge(_ text: String, isMTR: Bool, compact: Bool) -> some View {
        Text(text)
            .font(.system(size: compact ? 16 : 24, weight: .heavy, design: .rounded))
            .foregroundStyle(Brand.ivoryCard)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .padding(.horizontal, compact ? 10 : 14)
            .padding(.vertical, compact ? 3 : 5)
            .background(isMTR ? Brand.hkTeal : Brand.vermilion,
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Brand.inkBorder.opacity(0.6), lineWidth: 1.2)
            )
    }

    private func etaMinute(_ etas: TransitService.ETAs?, at index: Int) -> UInt8 {
        guard let mins = etas?.minutes, mins.indices.contains(index) else {
            return DashProtocol.etaNA
        }
        return mins[index]
    }

    private var emptyHeroBody: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Label("巴士／港鐵到站", systemImage: "bus.fill")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(Brand.vermilion)
                Text("未設定路線")
                    .font(.headline.weight(.bold))
                    .foregroundStyle(Brand.ink)
                if let onConfigure {
                    Button(action: onConfigure) {
                        Text("揀巴士／港鐵站")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12).padding(.vertical, 6)
                            .background(Brand.hkTeal, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            Spacer(minLength: 4)
            if !isCompact {
                Image("ArrivalBus")
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 112, maxHeight: 84)
                    .accessibilityHidden(true)
            }
        }
        .padding(isCompact ? 12 : 16)
    }
}

// MARK: - 停車場空位

struct CarparkCardView: View {
    let name: String
    let vacancy: CarparkService.Vacancy?
    let total: UInt16
    var hourlyRate: UInt16 = 0
    var isCompact: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: isCompact ? 6 : 10) {
            HStack(alignment: .top, spacing: 6) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("停車場")
                        .font((isCompact ? Font.subheadline : Font.headline).weight(.bold))
                        .foregroundStyle(Brand.ink)
                    Text(name.isEmpty ? "未設定停車場" : name)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Brand.inkMuted)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Text("P")
                    .font(.system(size: isCompact ? 16 : 18, weight: .heavy, design: .rounded))
                    .foregroundStyle(.white)
                    .frame(width: isCompact ? 28 : 32, height: isCompact ? 28 : 32)
                    .background(Brand.harbourBlue,
                                in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(.white, lineWidth: 1.5)
                    )
            }

            HStack(alignment: .firstTextBaseline) {
                if let v = vacancy {
                    if v.closed {
                        Text("已滿/暫停")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(Brand.vermilion)
                    } else if v.vacant == 0xFFFF {
                        Text("暫無資料")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(Brand.inkMuted)
                    } else {
                        HStack(alignment: .firstTextBaseline, spacing: 3) {
                            Text("\(v.vacant)")
                                .font(.system(size: isCompact ? 34 : 38, weight: .heavy, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(v.vacant == 0 ? Brand.vermilion : Brand.ink)
                            Text("個位")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(Brand.ink)
                            if !isCompact && total > 0 {
                                Text("/ \(total)")
                                    .font(.caption)
                                    .foregroundStyle(Brand.inkMuted)
                            }
                        }
                    }
                } else {
                    Text("載入中…").font(.caption).foregroundStyle(Brand.inkMuted)
                }
                Spacer(minLength: 4)
                if hourlyRate > 0 {
                    Text("$\(hourlyRate)/時")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Brand.harbourBlue)
                }
            }
        }
        .padding(isCompact ? 13 : 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            LinearGradient(colors: [Brand.skyTop, Brand.skyBottom],
                           startPoint: .topLeading, endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: 18, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Brand.inkBorder.opacity(0.85), lineWidth: 1.5)
        )
        .shadow(color: Brand.ink.opacity(0.06), radius: 5, x: 0, y: 2)
    }
}

// MARK: - 恒生指數

struct HSICardView: View {
    let snapshot: FinanceService.HSISnapshot?
    var isCompact: Bool = false

    var body: some View {
        Card(title: "恒生指數", icon: "chart.line.uptrend.xyaxis",
             trailing: (!isCompact && snapshot?.marketOpen == true) ? "開市" : nil,
             isCompact: isCompact) {
            if let s = snapshot {
                let up = s.changeBp >= 0
                if isCompact {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(CityFormat.hsiLevelText(s.levelX100))
                            .font(.system(size: 24, weight: .heavy, design: .rounded))
                            .monospacedDigit().foregroundStyle(Brand.ink)
                        Text(String(format: "%@%.2f%%", up ? "+" : "", Double(s.changeBp) / 100))
                            .font(.subheadline.weight(.bold)).monospacedDigit()
                            .foregroundStyle(up ? Brand.hkTeal : Brand.vermilion)
                    }
                } else {
                    HStack(alignment: .firstTextBaseline) {
                        Text(CityFormat.hsiLevelText(s.levelX100))
                            .font(.system(size: 30, weight: .heavy, design: .rounded))
                            .monospacedDigit().foregroundStyle(Brand.ink)
                        Spacer()
                        Text(String(format: "%@%.2f%%", up ? "+" : "", Double(s.changeBp) / 100))
                            .font(.title3.weight(.bold)).monospacedDigit()
                            .foregroundStyle(up ? Brand.hkTeal : Brand.vermilion)
                    }
                }
            } else {
                Text("載入中…").font(.callout).foregroundStyle(Brand.inkMuted)
            }
        }
    }
}

// MARK: - 匯率

struct FXCardView: View {
    let rates: [UInt8: UInt32]
    var isCompact: Bool = false
    private let order: [(code: UInt8, name: String, short: String)] = [
        (1, "美元 USD", "USD"), (2, "人民幣 CNY", "CNY"), (5, "日圓 JPY/100", "JPY"),
    ]

    var body: some View {
        Card(title: isCompact ? "匯率" : "匯率 (兌港元)",
             icon: "coloncurrencysign.circle.fill",
             trailing: isCompact ? nil : "ECB", isCompact: isCompact) {
            if rates.isEmpty {
                Text("載入中…").font(.callout).foregroundStyle(Brand.inkMuted)
            } else if isCompact {
                VStack(spacing: 4) {
                    ForEach(order, id: \.code) { pair in
                        HStack {
                            Text(pair.short).font(.caption2.weight(.semibold))
                                .foregroundStyle(Brand.inkMuted)
                            Spacer()
                            Text(CityFormat.fxRateText(rates[pair.code]))
                                .font(.caption.weight(.bold)).monospacedDigit()
                                .foregroundStyle(Brand.hkTeal)
                        }
                    }
                }
            } else {
                HStack(spacing: 10) {
                    ForEach(order, id: \.code) { pair in
                        VStack(spacing: 3) {
                            Text(pair.name).font(.caption2).foregroundStyle(Brand.inkMuted)
                                .lineLimit(1).minimumScaleFactor(0.7)
                            Text(CityFormat.fxRateText(rates[pair.code]))
                                .font(.system(size: 18, weight: .bold, design: .rounded))
                                .monospacedDigit().foregroundStyle(Brand.hkTeal)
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
    var isCompact: Bool = false

    var body: some View {
        Card(title: isCompact ? "公眾假期" : "下個公眾假期", icon: "calendar",
             trailing: isCompact ? nil : "1823", isCompact: isCompact) {
            if let h = next {
                if isCompact {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(h.name)
                            .font(.subheadline.weight(.bold)).foregroundStyle(Brand.ink)
                            .lineLimit(1)
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            Text(h.daysUntil == 0 ? "今日" : "\(h.daysUntil)日後")
                                .font(.headline.weight(.heavy)).foregroundStyle(Brand.hkTeal)
                            Text("\(h.month)/\(h.day)")
                                .font(.caption2).foregroundStyle(Brand.inkMuted)
                        }
                    }
                } else {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(h.name).font(.title3.weight(.bold)).foregroundStyle(Brand.ink)
                            Text("\(h.month)月\(h.day)日").font(.caption).foregroundStyle(Brand.inkMuted)
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 0) {
                            if h.daysUntil == 0 {
                                Text("今日").font(.title2.weight(.heavy)).foregroundStyle(Brand.hkTeal)
                            } else {
                                Text("\(h.daysUntil)")
                                    .font(.system(size: 30, weight: .heavy, design: .rounded))
                                    .monospacedDigit().foregroundStyle(Brand.hkTeal)
                                Text("日後").font(.caption2).foregroundStyle(Brand.inkMuted)
                            }
                        }
                    }
                }
            } else {
                Text("載入中…").font(.callout).foregroundStyle(Brand.inkMuted)
            }
        }
    }
}

// MARK: - 特別交通消息

struct TrafficNewsCardView: View {
    let incidents: [TrafficNewsService.Incident]
    var isCompact: Bool = false

    var body: some View {
        Card(title: "特別交通消息", icon: "exclamationmark.triangle.fill",
             trailing: isCompact ? nil : "運輸署", isCompact: isCompact) {
            let active = incidents.filter { $0.status != 2 }
            if incidents.isEmpty {
                Text("載入中…").font(.callout).foregroundStyle(Brand.inkMuted)
            } else if active.isEmpty {
                Label("暫無特別交通消息", systemImage: "checkmark.circle.fill")
                    .font(isCompact ? .caption : .callout).foregroundStyle(Brand.hkTeal)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(active.prefix(isCompact ? 2 : 3), id: \.msgID) { inc in
                        HStack(alignment: .top, spacing: 6) {
                            Circle().fill(Brand.vermilion).frame(width: 6, height: 6).padding(.top, 5)
                            Text(inc.textCht).font(.caption).foregroundStyle(Brand.ink)
                                .lineLimit(2)
                        }
                    }
                    if active.count > (isCompact ? 2 : 3) {
                        Text("＋另外 \(active.count - (isCompact ? 2 : 3)) 宗")
                            .font(.caption2).foregroundStyle(Brand.inkMuted)
                    }
                }
            }
        }
    }
}

// MARK: - 壽司郎排隊（保留原有分店與輪候提醒流程）

struct SushiroCardView: View {
    let stores: [SushiroService.Store]
    var fetchedAt: Date? = nil
    var isCompact: Bool = false
    var isEditing: Bool = false
    @EnvironmentObject var watcher: SushiroWatcher
    @State private var showSheet = false

    var body: some View {
        Group {
            if isEditing {
                cardBody
            } else {
                cardBody
                    .contentShape(Rectangle())
                    .onTapGesture { showSheet = true }
                    .accessibilityAction(named: Text("選擇壽司郎分店及提醒")) {
                        showSheet = true
                    }
                    .accessibilityHint("點兩下揀分店或設定輪候提醒")
            }
        }
        .sheet(isPresented: $showSheet) {
            SushiroWatchView(stores: stores, fetchedAt: fetchedAt).environmentObject(watcher)
        }
    }

    private var cardBody: some View {
        VStack(alignment: .leading, spacing: isCompact ? 8 : 11) {
            HStack(spacing: 6) {
                Image("SushiroNigiri")
                    .resizable()
                    .scaledToFit()
                    .frame(width: isCompact ? 22 : 26, height: isCompact ? 22 : 26)
                    .accessibilityHidden(true)
                Text("壽司郎排隊")
                    .font((isCompact ? Font.caption : Font.subheadline).weight(.bold))
                    .foregroundStyle(Brand.hkTeal)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if !isCompact {
                    Text(SushiroService.updatedLabel(fetchedAt: fetchedAt))
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(Brand.inkMuted)
                        .lineLimit(1)
                }
            }
            content
            footer
        }
        .padding(isCompact ? 12 : 15)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Brand.ivoryCard, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Brand.inkBorder.opacity(0.85), lineWidth: 1.5)
        )
        .shadow(color: Brand.ink.opacity(0.06), radius: 5, x: 0, y: 2)
    }

    @ViewBuilder private var content: some View {
        if let w = watcher.watch {
            VStack(alignment: .leading, spacing: 7) {
                if let s = stores.first(where: { $0.id == w.storeId }) {
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(s.name).font(.subheadline.weight(.semibold)).foregroundStyle(Brand.ink)
                                .lineLimit(1)
                            Text(s.statusLabel).font(.caption2).foregroundStyle(Brand.inkMuted)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 6)
                        waitBadge(s.waitDisplay)
                    }
                } else {
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(w.storeName).font(.subheadline.weight(.semibold)).foregroundStyle(Brand.ink)
                                .lineLimit(1)
                            Text(stores.isEmpty ? "暫未取得分店資料" : "暫未能取得此分店狀態")
                                .font(.caption2).foregroundStyle(Brand.inkMuted)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 6)
                        waitBadge(.unknown)
                    }
                }
                if w.isTracking {
                    Divider()
                    HStack {
                        Text("你嘅籌 \(w.myNumber)").font(.caption).foregroundStyle(Brand.inkMuted)
                        Spacer()
                        if let r = watcher.remaining {
                            Text(r == 0 ? "就到你！" : "仲差 \(r) 個號")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(r <= w.threshold ? Brand.vermilion : Brand.hkTeal)
                        } else {
                            Text("等緊叫號…").font(.caption).foregroundStyle(Brand.inkMuted)
                        }
                    }
                }
            }
        } else {
            switch SushiroService.listSummary(for: stores) {
            case .noData:
                Text("暫未取得分店資料").font(.callout).foregroundStyle(Brand.inkMuted)
            case .allClosed:
                Text("暫時全部分店休息").font(.callout).foregroundStyle(Brand.inkMuted)
            case .statusUnavailable:
                Text("暫未取得營業狀態").font(.callout).foregroundStyle(Brand.inkMuted)
            case .open(let open):
                VStack(spacing: 7) {
                    ForEach(open.prefix(isCompact ? 2 : 3)) { s in
                        HStack {
                            VStack(alignment: .leading, spacing: 0) {
                                Text(s.name).font(.subheadline.weight(.medium)).foregroundStyle(Brand.ink)
                                    .lineLimit(1)
                                if !isCompact && !s.area.isEmpty {
                                    Text(s.area).font(.caption2).foregroundStyle(Brand.inkMuted)
                                        .lineLimit(1)
                                }
                            }
                            Spacer(minLength: 6)
                            waitBadge(s.waitDisplay)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private var footer: some View {
        if isCompact {
            HStack(spacing: 4) {
                Text(SushiroService.updatedLabel(fetchedAt: fetchedAt))
                    .font(.caption2).foregroundStyle(Brand.inkMuted)
                    .lineLimit(1)
                if !isEditing {
                    Spacer(minLength: 2)
                    Text("揀分店")
                        .font(.caption2.weight(.medium)).foregroundStyle(Brand.hkTeal)
                        .lineLimit(1)
                }
            }
        } else if !isEditing {
            Text("撳一下揀分店 / 設定輪候提醒")
                .font(.caption2.weight(.medium)).foregroundStyle(Brand.hkTeal)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private func waitBadge(_ display: SushiroService.WaitDisplay) -> some View {
        switch display {
        case .immediate:
            Text("即座")
                .font(.title3.weight(.bold))
                .foregroundStyle(Brand.hkTeal)
        case .minutes(let m):
            let colour: Color = m < 30 ? Brand.hkTeal : (m < 60 ? Brand.meterAmber : Brand.vermilion)
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text("\(m)")
                    .font(.title3.weight(.bold)).monospacedDigit()
                Text("分").font(.caption2)
            }
            .foregroundStyle(colour)
        case .closed:
            Text("休息")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Brand.inkMuted)
        case .unknown:
            Text("未知")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Brand.inkMuted)
        }
    }
}

// MARK: - 日出日落 / 月出月落

struct AstronomyCardView: View {
    let snapshot: AstronomyService.Snapshot?
    var isCompact: Bool = false

    var body: some View {
        Card(title: "日出日落", icon: "sunrise.fill",
             trailing: isCompact ? nil : "天文台", isCompact: isCompact) {
            if let s = snapshot {
                if isCompact {
                    HStack(spacing: 8) {
                        item("日出", "sunrise.fill", s.sunrise, Brand.meterAmber)
                        item("日落", "sunset.fill", s.sunset, Brand.vermilion)
                    }
                } else {
                    HStack(spacing: 12) {
                        item("日出", "sunrise.fill", s.sunrise, Brand.meterAmber)
                        item("日落", "sunset.fill", s.sunset, Brand.vermilion)
                        item("月出", "moon.stars.fill", s.moonrise, Brand.hkTeal)
                        item("月落", "moon.fill", s.moonset, Brand.inkMuted)
                    }
                }
            } else {
                Text("載入中…").font(.callout).foregroundStyle(Brand.inkMuted)
            }
        }
    }

    private func item(_ label: String, _ icon: String, _ time: String, _ colour: Color) -> some View {
        VStack(spacing: 3) {
            Image(systemName: icon).font(.callout).foregroundStyle(colour)
            Text(time.isEmpty ? "—" : time)
                .font(.subheadline.weight(.bold)).monospacedDigit().foregroundStyle(Brand.ink)
            Text(label).font(.caption2).foregroundStyle(Brand.inkMuted)
        }
        .frame(maxWidth: .infinity)
    }
}

// MARK: - 閃電

struct LightningCardView: View {
    let snapshot: LightningService.Snapshot?
    var isCompact: Bool = false

    var body: some View {
        Card(title: "閃電", icon: "bolt.fill",
             trailing: isCompact ? nil : "天文台", isCompact: isCompact) {
            if let s = snapshot {
                if s.totalCount == 0 {
                    Label(isCompact ? "無閃電" : "過去一小時無閃電", systemImage: "checkmark.circle.fill")
                        .font(isCompact ? .caption.weight(.semibold) : .callout)
                        .foregroundStyle(Brand.hkTeal)
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("\(s.totalCount)")
                            .font(.system(size: isCompact ? 28 : 34, weight: .heavy, design: .rounded))
                            .monospacedDigit().foregroundStyle(Brand.meterAmber)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(isCompact ? "次" : "次 · 過去一小時")
                                .font(.caption).foregroundStyle(Brand.inkMuted)
                            if !s.activeRegions.isEmpty {
                                Text(s.activeRegions.joined(separator: "、"))
                                    .font(.caption2).foregroundStyle(Brand.ink).lineLimit(1)
                            }
                        }
                    }
                }
            } else {
                Text("載入中…").font(.callout).foregroundStyle(Brand.inkMuted)
            }
        }
    }
}
