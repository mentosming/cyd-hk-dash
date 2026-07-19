// Hardware catalog for the in-app shop. Two assembled, pre-flashed CYD-DASH
// display versions. Physical goods → sold via Apple Pay / external payment, not
// StoreKit IAP (App Store Guideline 3.1.5(a); Apple takes no cut).
import SwiftUI

struct HardwareProduct: Identifiable, Equatable {
    let id: String
    let name: String
    let subtitle: String
    let priceHKD: Int
    let screenSize: String      // e.g. "2.8 吋"
    let resolution: String      // e.g. "320 × 240"
    let touch: String           // e.g. "電阻觸控"
    let accent: Color
    let flagship: Bool
    let features: [Feature]
    let highlights: [String]    // one-liners for the compare row / detail
    /// Logical screen aspect for the SwiftUI device mockup (landscape).
    let screenW: CGFloat
    let screenH: CGFloat

    struct Feature: Identifiable, Equatable {
        let id = UUID()
        let icon: String
        let text: String
    }

    static let standard = HardwareProduct(
        id: "cyd-2432s028",
        name: "CYD-DASH 標準版",
        subtitle: "2.8 吋 · 入門之選",
        priceHKD: 288,
        screenSize: "2.8 吋",
        resolution: "320 × 240",
        touch: "電阻觸控",
        accent: Brand.teal,
        flagship: false,
        features: [
            .init(icon: "bolt.fill", text: "插車 USB 即用"),
            .init(icon: "antenna.radiowaves.left.and.right", text: "藍牙連手機，零上網"),
            .init(icon: "hand.tap.fill", text: "觸控揭頁"),
            .init(icon: "qrcode", text: "掃 QR 一次配對"),
        ],
        highlights: ["最抵玩", "細巧慳位", "電阻觸控"],
        screenW: 320, screenH: 240)

    static let large = HardwareProduct(
        id: "jc4827w543",
        name: "CYD-DASH 大屏版",
        subtitle: "4.3 吋 · 旗艦體驗",
        priceHKD: 588,
        screenSize: "4.3 吋",
        resolution: "480 × 272",
        touch: "電容觸控",
        accent: Brand.tealDark,
        flagship: true,
        features: [
            .init(icon: "rectangle.on.rectangle.angled", text: "大 4.3 吋，一眼睇晒"),
            .init(icon: "hand.draw.fill", text: "電容觸控，順滑跟手"),
            .init(icon: "memorychip.fill", text: "ESP32-S3 + 8MB PSRAM"),
            .init(icon: "sparkles", text: "更靚色彩、更多卡片"),
        ],
        highlights: ["大屏", "電容觸控", "旗艦效能"],
        screenW: 480, screenH: 272)

    static let all: [HardwareProduct] = [.standard, .large]
}
