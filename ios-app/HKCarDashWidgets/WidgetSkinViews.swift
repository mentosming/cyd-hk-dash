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

// MARK: - KMB bus-pole board

enum TransitSkin {
    static let poleRed = Color(red: 0xD4 / 255, green: 0x1B / 255, blue: 0x2C / 255)
    static let poleBlue = Color(red: 0x00 / 255, green: 0x53 / 255, blue: 0xA0 / 255)
    static let background = Color(red: 0xF4 / 255, green: 0xF2 / 255, blue: 0xEC / 255)  // off-white sign
}

struct TransitSkinView: View {
    let lines: [(label: String, etas: TransitService.ETAs?)]
    let configured: Bool
    let family: WidgetFamily

    private var rowCount: Int { family == .systemSmall ? 2 : 4 }

    var body: some View {
        if !configured {
            VStack(spacing: 4) {
                Image(systemName: "bus.fill").font(.title2).foregroundStyle(TransitSkin.poleRed)
                Text("喺 App 揀一個到站收藏").font(.caption)
                    .foregroundStyle(.black.opacity(0.6)).multilineTextAlignment(.center)
            }
        } else {
            VStack(spacing: 0) {
                HStack {
                    Text("九巴 KMB").font(.caption2.weight(.heavy))
                        .foregroundStyle(TransitSkin.poleRed)
                    Spacer()
                    Text("分鐘 min").font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white).padding(.horizontal, 6).padding(.vertical, 1)
                        .background(TransitSkin.poleRed, in: RoundedRectangle(cornerRadius: 3))
                }
                .padding(.bottom, 3)
                ForEach(Array(lines.prefix(rowCount).enumerated()), id: \.offset) { _, line in
                    let s = CityFormat.transitSplitLabel(line.label)
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(s.route.isEmpty ? line.label : s.route)
                            .font(.system(size: family == .systemSmall ? 20 : 24,
                                          weight: .heavy, design: .rounded))
                            .foregroundStyle(.black).lineLimit(1)
                        if !s.dest.isEmpty {
                            Text(s.dest).font(.system(size: 11))
                                .foregroundStyle(.black.opacity(0.55)).lineLimit(1)
                        }
                        Spacer(minLength: 2)
                        mins(line.etas?.minutes.first ?? DashProtocol.etaNA)
                    }
                    .frame(maxWidth: .infinity)
                    Divider().overlay(.black.opacity(0.12))
                }
                Spacer(minLength: 0)
            }
        }
    }

    @ViewBuilder private func mins(_ m: UInt8) -> some View {
        let big = family == .systemSmall ? CGFloat(20) : 26
        switch m {
        case DashProtocol.etaNA:
            Text("—").font(.system(size: big, weight: .heavy, design: .rounded))
                .foregroundStyle(.black.opacity(0.3))
        case DashProtocol.etaArriving:
            Text("即到").font(.system(size: 15, weight: .bold)).foregroundStyle(TransitSkin.poleRed)
        case DashProtocol.etaNoService:
            Text("尾班").font(.caption).foregroundStyle(.black.opacity(0.5))
        default:
            Text("\(m)").font(.system(size: big, weight: .heavy, design: .rounded))
                .monospacedDigit().foregroundStyle(TransitSkin.poleBlue)
        }
    }
}
