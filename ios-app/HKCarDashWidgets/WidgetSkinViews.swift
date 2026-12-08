// Skin-style widget renderers — mirror the ESP display's full-screen skins so a
// widget can look like the real dashboard. Selected via the 樣式 parameter.
import SwiftUI
import WidgetKit

// MARK: - 易通行 toll gantry

enum TollSkin {
    static let bright = Color(red: 0x2E / 255, green: 0xE6 / 255, blue: 0xC0 / 255)  // gantry LED teal
    static var background: some View {
        LinearGradient(colors: [Color(red: 0x0A / 255, green: 0x16 / 255, blue: 0x15 / 255),
                                Color(red: 0x08 / 255, green: 0x1F / 255, blue: 0x1B / 255)],
                       startPoint: .top, endPoint: .bottom)
    }
}

struct TollSkinView: View {
    let entry: TollEntry
    let family: WidgetFamily

    private var ticker: String {
        let soonest = entry.tolls
            .filter { $0.result.nextChangeSec < 86400 }
            .min { $0.result.nextChangeSec < $1.result.nextChangeSec }
        if let s = soonest,
           let txt = WidgetFormat.nextTollText(s.result, secOfDay: entry.secOfDay) {
            return "\(s.crossing.name) \(txt)"
        }
        return "今日冇再轉價"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: family == .systemSmall ? 6 : 9) {
            HStack(spacing: 5) {
                Image(systemName: "wave.3.right.circle.fill").font(.caption)
                Text("易通行").font(.caption.weight(.heavy))
                Text("時段收費").font(.caption2)
                    .foregroundStyle(TollSkin.bright.opacity(0.7))
            }
            .foregroundStyle(TollSkin.bright)

            if family == .systemSmall {
                ForEach(entry.tolls, id: \.crossing.name) { t in
                    HStack {
                        Text(t.crossing.name).font(.subheadline.weight(.medium))
                            .foregroundStyle(.white)
                        Spacer()
                        Text("$\(t.result.dollars)")
                            .font(.system(size: 20, weight: .heavy, design: .rounded))
                            .monospacedDigit().foregroundStyle(TollSkin.bright)
                    }
                }
            } else {
                HStack(spacing: 8) {
                    ForEach(entry.tolls, id: \.crossing.name) { t in
                        VStack(spacing: 3) {
                            Text(t.crossing.name).font(.caption2)
                                .foregroundStyle(.white.opacity(0.6))
                            Text("$\(t.result.dollars)")
                                .font(.system(size: 26, weight: .heavy, design: .rounded))
                                .monospacedDigit().foregroundStyle(TollSkin.bright)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(RoundedRectangle(cornerRadius: 10).fill(.white.opacity(0.05)))
                        .overlay(RoundedRectangle(cornerRadius: 10)
                            .strokeBorder(TollSkin.bright.opacity(0.25), lineWidth: 1))
                    }
                }
            }
            Spacer(minLength: 0)
            Text(ticker).font(.system(size: family == .systemSmall ? 10 : 11))
                .foregroundStyle(.white.opacity(0.55)).lineLimit(1)
        }
    }
}

// MARK: - 天氣 sky

enum WeatherSkin {
    /// Sky gradient: clear/day → blue, rain → slate, warning → amber tint.
    static func background(icon: Int, warn: Bool) -> LinearGradient {
        let top: Color, bottom: Color
        if warn {
            top = Color(red: 0x4A / 255, green: 0x3A / 255, blue: 0x12 / 255)
            bottom = Color(red: 0x1A / 255, green: 0x16 / 255, blue: 0x0A / 255)
        } else if (60...69).contains(icon) || (75...85).contains(icon) {  // rain/storm codes
            top = Color(red: 0x2B / 255, green: 0x3A / 255, blue: 0x4A / 255)
            bottom = Color(red: 0x12 / 255, green: 0x1A / 255, blue: 0x24 / 255)
        } else {
            top = Color(red: 0x1C / 255, green: 0x4E / 255, blue: 0x7A / 255)
            bottom = Color(red: 0x0C / 255, green: 0x1E / 255, blue: 0x30 / 255)
        }
        return LinearGradient(colors: [top, bottom], startPoint: .top, endPoint: .bottom)
    }
}

struct WeatherSkinView: View {
    let entry: WeatherEntry
    let family: WidgetFamily

    var body: some View {
        if let s = entry.snapshot {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text("\(Int(s.tempC))°")
                            .font(.system(size: 52, weight: .bold, design: .rounded))
                            .monospacedDigit().foregroundStyle(.white)
                        Text("\(Int(s.tmax))° / \(Int(s.tmin))°")
                            .font(.caption).foregroundStyle(.white.opacity(0.7))
                    }
                    Spacer()
                    Image(systemName: CityFormat.weatherSymbol(s.icon))
                        .font(.system(size: 40)).symbolRenderingMode(.multicolor)
                        .shadow(color: .black.opacity(0.3), radius: 3)
                }
                if family != .systemSmall {
                    Text(CityFormat.weatherCondition(s.icon)).font(.subheadline)
                        .foregroundStyle(.white.opacity(0.85)).lineLimit(1)
                }
                let warnings = CityFormat.weatherWarnings(s.warnMask)
                if let w = warnings.first {
                    Text(w).font(.caption.weight(.bold)).foregroundStyle(.black)
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .background(Brand.amber, in: Capsule()).lineLimit(1)
                }
                Spacer(minLength: 0)
                Text("天文台 · \(WidgetFormat.ageText(entry.fetchedAt))")
                    .font(.system(size: 9)).foregroundStyle(.white.opacity(0.5))
            }
        } else {
            Text("開一次 App 攞天氣").font(.caption).foregroundStyle(.white.opacity(0.7))
        }
    }
}

// MARK: - Hong Kong station-board transit skin (matches Today hero style)

enum TransitSkin {
    static let poleRed = Brand.vermilion
    static let poleBlue = Brand.inkNavy
    static let background = Brand.ivory
}

struct TransitSkinView: View {
    let lines: [TransitWidgetLine]
    let configured: Bool
    let family: WidgetFamily
    var freshness: TransitFreshness = TransitFreshness(fetchedAt: nil, isFallbackCache: false, loadAttempted: true)
    var entryDate: Date = Date()

    private var rowCount: Int { family == .systemSmall ? 2 : 3 }

    var body: some View {
        if !configured || lines.isEmpty {
            VStack(spacing: 6) {
                Image("ArrivalBus")
                    .resizable()
                    .scaledToFit()
                    .frame(height: 36)
                    .accessibilityHidden(true)
                Text("喺 App 揀一個到站收藏")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Brand.inkMuted)
                    .multilineTextAlignment(.center)
            }
        } else {
            let isStale = freshness.isStale(now: entryDate)
            VStack(spacing: 4) {
                HStack(spacing: 5) {
                    Text("到站站牌")
                        .font(.caption2.weight(.heavy))
                        .foregroundStyle(Brand.vermilion)
                    Spacer(minLength: 2)
                    Image("ArrivalBus")
                        .resizable()
                        .scaledToFit()
                        .frame(height: family == .systemSmall ? 18 : 22)
                        .accessibilityHidden(true)
                    Text("預計到站")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Brand.ivoryCard)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Brand.vermilion, in: RoundedRectangle(cornerRadius: 4))
                }

                ForEach(Array(lines.prefix(rowCount).enumerated()), id: \.offset) { idx, line in
                    if idx > 0 {
                        Divider().overlay(Brand.ink.opacity(0.14))
                    }
                    let s = CityFormat.transitSplitLabel(line.label)
                    let arrival = TransitWidgetArrival.resolve(
                        minutes: line.etas?.minutes.first ?? DashProtocol.etaNA,
                        flags: line.etas?.flags ?? 0,
                        observedAt: line.observedAt,
                        displayDate: entryDate)
                    HStack(alignment: .center, spacing: 6) {
                        Text(s.route.isEmpty ? line.label : s.route)
                            .font(.system(size: family == .systemSmall ? 14 : 17,
                                          weight: .heavy, design: .rounded))
                            .foregroundStyle(Brand.ivoryCard)
                            .lineLimit(1)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Brand.vermilion, in: RoundedRectangle(cornerRadius: 5))
                        if !s.dest.isEmpty {
                            Text(s.dest)
                                .font(.system(size: family == .systemSmall ? 10 : 12, weight: .semibold))
                                .foregroundStyle(Brand.ink)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 2)
                        arrivalView(arrival)
                    }
                    .frame(maxWidth: .infinity)
                }

                Spacer(minLength: 0)

                // Truthful last successful refresh / stale snapshot bar
                HStack(spacing: 4) {
                    if family != .systemSmall, let nextText = secondArrivalLabel {
                        Text(nextText)
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(Brand.ivoryCard)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 2)
                    Text(freshness.widgetStatusText(now: entryDate))
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(isStale || freshness.hasMissingSource
                                         ? Brand.sunTop : Brand.ivoryCard.opacity(0.9))
                        .lineLimit(1)
                }
                .padding(.horizontal, 8).padding(.vertical, 4)
                .frame(maxWidth: .infinity)
                .background(Brand.inkNavy, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
        }
    }

    private var secondArrivalLabel: String? {
        guard let first = lines.first,
              let mins = first.etas?.minutes, mins.count > 1 else { return nil }
        let second = TransitWidgetArrival.resolve(
            minutes: mins[1],
            flags: first.etas?.flags ?? 0,
            observedAt: first.observedAt,
            displayDate: entryDate)
        switch second.kind {
        case .absoluteTime, .arriving:
            return "下一班 \(second.text)"
        case .noService, .scheduled, .unknown:
            return nil
        }
    }

    private func arrivalView(_ arrival: TransitWidgetArrival) -> some View {
        let size: CGFloat = family == .systemSmall ? 15 : 19
        let colour: Color
        switch arrival.kind {
        case .arriving:
            colour = arrival.isElapsed ? Brand.inkMuted : Brand.vermilion
        case .absoluteTime:
            colour = arrival.isElapsed ? Brand.inkMuted : Brand.ink
        case .noService, .scheduled, .unknown:
            colour = Brand.inkMuted
        }
        return Text(arrival.text)
            .font(.system(size: size, weight: .heavy, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(colour)
            .lineLimit(1)
    }
}
