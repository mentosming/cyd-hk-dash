// Widget appearance: 經典 (the neutral card) vs Skin (mirrors the ESP display's
// full-screen skins — KMB bus-pole, 易通行 toll board, sky-gradient weather…).
// Long-press a widget → Edit Widget → 樣式 to switch.
import AppIntents
import SwiftUI
import WidgetKit

enum WidgetSkinStyle: String, AppEnum {
    case classic
    case skin

    static var typeDisplayRepresentation: TypeDisplayRepresentation { "樣式" }
    static var caseDisplayRepresentations: [WidgetSkinStyle: DisplayRepresentation] {
        [.classic: "經典", .skin: "Skin（似顯示屏）"]
    }
}

/// Style-only configuration intent, shared by widgets whose sole option is the
/// look (收費 / 天氣). Widgets that already pick a favourite (交通 / 泊車) add a
/// `style` parameter to their own intent instead.
struct StyleIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource { "樣式" }
    static var description: IntentDescription { "揀經典卡片或似顯示屏嘅 Skin 樣式。" }

    @Parameter(title: "樣式", default: .classic) var style: WidgetSkinStyle

    init() {}
}
