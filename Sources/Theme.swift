import SwiftUI

/// Magpie 风格配色 —— 取自 yetone/magpie 的 app.css 精确色值
/// 亮色: bg #f4f4f6 / card #ffffff / accent #4f46e5
/// 暗色: bg #1a1a1e / card #232327 / accent #a5b4fc
struct MagpieTheme {
    let dark: Bool

    var bg: Color        { dark ? Color(hex: "#1a1a1e") : Color(hex: "#f4f4f6") }
    var card: Color      { dark ? Color(hex: "#232327") : Color(hex: "#ffffff") }
    var card2: Color     { dark ? Color(hex: "#1f1f23") : Color(hex: "#f9f9fb") }
    var pill: Color      { dark ? Color(hex: "#2d2d33") : Color(hex: "#f1f1f4") }
    var pillHover: Color { dark ? Color(hex: "#36363d") : Color(hex: "#e9e9ee") }
    var line: Color      { dark ? Color(hex: "#333339") : Color(hex: "#e3e3e8") }
    var line2: Color     { dark ? Color(hex: "#2c2c32") : Color(hex: "#ececf0") }
    var fg: Color        { dark ? Color(hex: "#ededf1") : Color(hex: "#1c1c21") }
    var fg2: Color       { dark ? Color(hex: "#b9b9c1") : Color(hex: "#4b4b53") }
    var muted: Color     { dark ? Color(hex: "#8b8b94") : Color(hex: "#85858d") }
    var faint: Color     { dark ? Color(hex: "#56565f") : Color(hex: "#b9b9c2") }
    var accent: Color    { dark ? Color(hex: "#a5b4fc") : Color(hex: "#4f46e5") }
    var accentSoft: Color{ dark ? Color(hex: "#2b2c47") : Color(hex: "#eeedfd") }
    var accentFG: Color  { dark ? Color(hex: "#14142a") : Color(hex: "#ffffff") }
    var sel: Color       { dark ? Color(hex: "#33345a") : Color(hex: "#ecebfb") }
    var green: Color     { dark ? Color(hex: "#6fd99b") : Color(hex: "#189a58") }
    var red: Color       { dark ? Color(hex: "#f28b82") : Color(hex: "#d64545") }
    var amber: Color     { dark ? Color(hex: "#f2b544") : Color(hex: "#b45309") }
}

extension Color {
    init(hex: String) {
        let s = hex.trimmingCharacters(in: .init(charactersIn: "#"))
        var v: UInt64 = 0
        Scanner(string: s).scanHexInt64(&v)
        let r = Double((v >> 16) & 0xFF) / 255
        let g = Double((v >> 8) & 0xFF) / 255
        let b = Double(v & 0xFF) / 255
        self.init(.sRGB, red: r, green: g, blue: b, opacity: 1)
    }
}

/// 主题环境键，全局注入
struct ThemeKey: EnvironmentKey {
    static let defaultValue = MagpieTheme(dark: true)
}
extension EnvironmentValues {
    var theme: MagpieTheme {
        get { self[ThemeKey.self] }
        set { self[ThemeKey.self] = newValue }
    }
}
