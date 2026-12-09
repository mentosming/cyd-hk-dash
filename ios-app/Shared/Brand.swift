// Shared design tokens (app + widgets). Teal matches HKeToll's brand colour so
// the toll pills read as "the same thing you see on the road signs".
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

enum Brand {
    static let appDisplayName = "香港有格"

    static let teal = Color(red: 0x18 / 255, green: 0xAD / 255, blue: 0x8E / 255)
    static let tealDark = Color(red: 0x0F / 255, green: 0x8A / 255, blue: 0x70 / 255)
    static let amber = Color(red: 0xFF / 255, green: 0xB0 / 255, blue: 0x20 / 255)
    static let red = Color(red: 0xFF / 255, green: 0x4D / 255, blue: 0x4F / 255)
    static let green = Color(red: 0x34 / 255, green: 0xC7 / 255, blue: 0x59 / 255)

    // Phase 1A Hong Kong editorial cartoon palette (warm ivory, ink, vermilion, teal).
    static let ivory = Color(red: 0xFA / 255, green: 0xF5 / 255, blue: 0xEB / 255)
    static let ivoryCard = Color(red: 0xFF / 255, green: 0xFD / 255, blue: 0xF7 / 255)
    static let ivoryWarm = Color(red: 0xF3 / 255, green: 0xEB / 255, blue: 0xDB / 255)
    static let ink = Color(red: 0x15 / 255, green: 0x26 / 255, blue: 0x2E / 255)
    static let inkNavy = Color(red: 0x14 / 255, green: 0x31 / 255, blue: 0x4A / 255)
    static let inkMuted = Color(red: 0x52 / 255, green: 0x64 / 255, blue: 0x6E / 255)
    static let inkBorder = Color(red: 0x1C / 255, green: 0x30 / 255, blue: 0x3A / 255)
    static let vermilion = Color(red: 0xC9 / 255, green: 0x33 / 255, blue: 0x2B / 255)
    static let vermilionSoft = Color(red: 0xE3 / 255, green: 0x4E / 255, blue: 0x42 / 255)
    static let hkTeal = Color(red: 0x0F / 255, green: 0x6D / 255, blue: 0x62 / 255)
    static let hkTealLight = Color(red: 0xE1 / 255, green: 0xF2 / 255, blue: 0xEE / 255)
    static let harbourBlue = Color(red: 0x19 / 255, green: 0x60 / 255, blue: 0xAA / 255)
    static let skyTop = Color(red: 0xB9 / 255, green: 0xDF / 255, blue: 0xF5 / 255)
    static let skyBottom = Color(red: 0xE5 / 255, green: 0xF4 / 255, blue: 0xFD / 255)
    static let sunTop = Color(red: 0xFF / 255, green: 0xE1 / 255, blue: 0x94 / 255)
    static let sunBottom = Color(red: 0xFF / 255, green: 0xF3 / 255, blue: 0xCF / 255)
    static let sunDisc = Color(red: 0xF5 / 255, green: 0xA4 / 255, blue: 0x1E / 255)
    static let meterAmber = Color(red: 0xE5 / 255, green: 0x8A / 255, blue: 0x19 / 255)

    // Phase A 香港有格 KMB pink station-board palette.
    static let stationPink = Color(red: 0xFD / 255, green: 0xEC / 255, blue: 0xEF / 255)
    static let stationPinkSoft = Color(red: 0xFA / 255, green: 0xDC / 255, blue: 0xE3 / 255)
    static let stationPinkPill = Color(red: 0xF7 / 255, green: 0xCF / 255, blue: 0xDA / 255)
    static let stationPinkBorder = Color(red: 0xD8 / 255, green: 0x6E / 255, blue: 0x84 / 255)
    static let kmbRed = Color(red: 0xC8 / 255, green: 0x20 / 255, blue: 0x26 / 255)

    // MARK: Typography (YauGak static fonts in Shared/BrandFonts with safe fallback)

    enum BrandFontFace: String {
        case displayHeavy = "YauGakDisplay-Heavy"           // 900
        case displayExtraBold = "YauGakDisplay-ExtraBold"   // 800
        case textMedium = "YauGakText-Medium"               // 500
        case textRegular = "YauGakText-Regular"             // 400

        var fallbackWeight: Font.Weight {
            switch self {
            case .displayHeavy: return .heavy
            case .displayExtraBold: return .bold
            case .textMedium: return .medium
            case .textRegular: return .regular
            }
        }

        var fallbackDesign: Font.Design {
            switch self {
            case .displayHeavy, .displayExtraBold: return .rounded
            case .textMedium, .textRegular: return .default
            }
        }
    }

    private static let availableFontNames: Set<String> = {
        #if canImport(UIKit)
        var names = Set<String>()
        for family in UIFont.familyNames {
            for font in UIFont.fontNames(forFamilyName: family) {
                names.insert(font)
            }
        }
        return names
        #else
        return []
        #endif
    }()

    static func font(_ face: BrandFontFace, size: CGFloat,
                     relativeTo textStyle: Font.TextStyle = .body) -> Font {
        if availableFontNames.contains(face.rawValue) {
            return .custom(face.rawValue, size: size, relativeTo: textStyle)
        }
        return .system(size: size, weight: face.fallbackWeight, design: face.fallbackDesign)
    }

    static func displayHeavy(_ size: CGFloat, relativeTo: Font.TextStyle = .title2) -> Font {
        font(.displayHeavy, size: size, relativeTo: relativeTo)
    }

    static func displayExtraBold(_ size: CGFloat, relativeTo: Font.TextStyle = .headline) -> Font {
        font(.displayExtraBold, size: size, relativeTo: relativeTo)
    }

    static func textMedium(_ size: CGFloat, relativeTo: Font.TextStyle = .body) -> Font {
        font(.textMedium, size: size, relativeTo: relativeTo)
    }

    static func textRegular(_ size: CGFloat, relativeTo: Font.TextStyle = .caption) -> Font {
        font(.textRegular, size: size, relativeTo: relativeTo)
    }

    /// TD COLOUR_ID → SwiftUI colour (1 red, 2 amber, 3 green).
    static func journeyColour(_ id: UInt8) -> Color {
        switch id {
        case 1: return vermilion
        case 2: return meterAmber
        case 3: return hkTeal
        default: return .secondary
        }
    }
}

enum WidgetFormat {
    static let hkTimeZone = TimeZone(identifier: "Asia/Hong_Kong")!

    /// Journey minutes → display text, handling the protocol's sentinels.
    static func minutesText(_ m: UInt8) -> String {
        switch m {
        case DashProtocol.minutesNA: return "--"
        case DashProtocol.minutesCongestion: return "擠塞"
        case DashProtocol.minutesClosed: return "封閉"
        default: return "\(m)"
        }
    }

    static func isLiveMinutes(_ m: UInt8) -> Bool { m < DashProtocol.minutesClosed }

    /// Next toll change: imminent → count down; hours away → wall-clock time.
    /// ("283 分後" is true and useless.) Kept identical across the app, the
    /// widgets, the firmware and the web demo.
    static func nextTollText(_ r: TollEngine.Result, secOfDay: Int) -> String? {
        guard r.nextChangeSec < 86400 else { return nil }
        let mins = (r.nextChangeSec - secOfDay + 59) / 60
        if mins < 60 { return "\(mins)分後 $\(r.nextDollars)" }
        let h = r.nextChangeSec / 3600, m = (r.nextChangeSec % 3600) / 60
        return String(format: "%02d:%02d $%d", h, m, r.nextDollars)
    }

    static func ageText(_ date: Date?, now: Date = Date()) -> String {
        guard let d = date else { return "--" }
        let mins = max(0, Int(now.timeIntervalSince(d) / 60))
        if mins < 1 { return "啱啱更新" }
        if mins < 60 { return "\(mins) 分鐘前" }
        return "\(mins / 60) 小時前"
    }

    /// Wall-clock HH:mm in Asia/Hong_Kong — truthful on frozen WidgetKit snapshots.
    static func clockTimeText(_ date: Date?) -> String {
        guard let date else { return "--:--" }
        let df = DateFormatter()
        df.calendar = Calendar(identifier: .gregorian)
        df.timeZone = hkTimeZone
        df.dateFormat = "HH:mm"
        return df.string(from: date)
    }
}
