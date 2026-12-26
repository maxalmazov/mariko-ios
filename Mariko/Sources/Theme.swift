import SwiftUI
import os
import UIKit

/// Localized UI string. Keys are English; the Russian texts live in ru.lproj/Localizable.strings.
func localized(_ key: String) -> String {
    NSLocalizedString(key, comment: "")
}

/// Localized format string, e.g. localized("Part %d of %d", 1, 3).
func localized(_ key: String, _ args: CVarArg...) -> String {
    String(format: NSLocalizedString(key, comment: ""), locale: Locale(identifier: "ru_RU"), arguments: args)
}

extension Color {
    init(argb: UInt32) {
        self.init(.sRGB,
                  red: Double((argb >> 16) & 0xFF) / 255,
                  green: Double((argb >> 8) & 0xFF) / 255,
                  blue: Double(argb & 0xFF) / 255,
                  opacity: Double((argb >> 24) & 0xFF) / 255)
    }
}

extension UIColor {
    convenience init(argb: UInt32) {
        self.init(red: CGFloat((argb >> 16) & 0xFF) / 255,
                  green: CGFloat((argb >> 8) & 0xFF) / 255,
                  blue: CGFloat(argb & 0xFF) / 255,
                  alpha: CGFloat((argb >> 24) & 0xFF) / 255)
    }

    var argb: UInt32 {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        getRed(&r, green: &g, blue: &b, alpha: &a)
        func c(_ v: CGFloat) -> UInt32 { UInt32(max(0, min(255, (v * 255).rounded()))) }
        return (c(a) << 24) | (c(r) << 16) | (c(g) << 8) | c(b)
    }
}

/// Mariko palette: deep graphite plus the brand gradient purple → pink → coral.
enum Theme {
    /// Text and icons on accent fills: white where it reads well (Mariko pink), the theme's dark background
    /// on light accents (blue, mint, orange, cream), where white would fall below 3:1 contrast.
    static var onAccent: Color { Color(argb: onAccentARGB(theme: index)) }

    static func onAccentARGB(theme i: Int) -> UInt32 {
        let t = themes[max(0, min(themes.count - 1, i))]
        return contrast(0xFFFFFFFF, t[3]) >= 3 ? 0xFFFFFFFF : t[0]
    }

    /// WCAG contrast ratio of two colors.
    static func contrast(_ a: UInt32, _ b: UInt32) -> Double {
        func lum(_ c: UInt32) -> Double {
            func ch(_ s: UInt32) -> Double {
                let v = Double((c >> s) & 0xFF) / 255
                return v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * ch(16) + 0.7152 * ch(8) + 0.0722 * ch(0)
        }
        let x = lum(a), y = lum(b)
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }
    /// App themes: BG, SURFACE, SURFACE2, ACCENT, ACCENT2, TEXT, TEXT2.
    static let themes: [[UInt32]] = [
        [0xFF0B0C10, 0xFF15171E, 0xFF21242D, 0xFFE9449F, 0xFF6A3DFF, 0xFFF4F5F8, 0xFF9AA0AD],
        [0xFF000000, 0xFF0E0E10, 0xFF1B1B1F, 0xFFE9449F, 0xFF6A3DFF, 0xFFF4F5F8, 0xFF9AA0AD],
        [0xFF080E1C, 0xFF111A2E, 0xFF1B2745, 0xFF4DA3FF, 0xFF6A5CFF, 0xFFEAF1FF, 0xFF93A3C4],
        [0xFF08110E, 0xFF101C17, 0xFF1A2B24, 0xFF3DDBA4, 0xFF1AA37A, 0xFFEAF7F1, 0xFF8FA89D],
        [0xFF140B0B, 0xFF21130F, 0xFF33201A, 0xFFFF8A4C, 0xFFE5484D, 0xFFFFF1EA, 0xFFBFA298],
        [0xFF15110E, 0xFF211B16, 0xFF312922, 0xFFF2C879, 0xFFD98E5B, 0xFFFBF3E6, 0xFFB5A794],
    ]
    static let themeNames = ["Mariko (main)", "AMOLED black", "Midnight", "Forest", "Sunset", "Creamy night"]
    static let themeDescriptions = ["Graphite, pink-purple accent", "Pure black, saves battery", "Deep blue, light blue accent",
                                    "Dark green, mint accent", "Warm dark, orange accent", "Soft brown, cream accent"]
    static let themeKey = "app.theme"

    /// The selected theme, cached: colors are read thousands of times per frame.
    static var index: Int {
        _ = defaultsObserver
        if let i = cachedIndex.withLock({ $0 }) { return i }
        let i = max(0, min(themes.count - 1, UserDefaults.standard.integer(forKey: themeKey)))
        cachedIndex.withLock { $0 = i }
        return i
    }

    private static let cachedIndex = OSAllocatedUnfairLock<Int?>(initialState: nil)
    /// A new theme written through @AppStorage drops the cached index.
    private static let defaultsObserver: NSObjectProtocol = NotificationCenter.default.addObserver(
        forName: UserDefaults.didChangeNotification, object: nil, queue: nil
    ) { _ in
        cachedIndex.withLock { $0 = nil }
    }
    private static func c(_ k: Int) -> Color { Color(argb: themes[index][k]) }

    static var bg: Color { c(0) }
    static var surface: Color { c(1) }
    static var surface2: Color { c(2) }
    static var surface2ARGB: UInt32 { themes[index][2] }
    static var accent: Color { c(3) }
    static var accent2: Color { c(4) }
    static var text: Color { c(5) }
    static var text2: Color { c(6) }
    static let danger = Color(argb: 0xFFFF6B7A)
    static let coral = Color(argb: 0xFFFF8A4C)
    /// Colors of the timeline.
    static let cue = Color(argb: 0xFF3C4A7A)
    static let overlay = Color(argb: 0xFF7B4DFF)
    static let sticker = Color(argb: 0xFFFF8A1F)
    static let title = Color(argb: 0xFF3A7BD5)
    static let music = Color(argb: 0xFF1F7A6B)
    static let voice = Color(argb: 0xFFE5484D)
    static let speech = Color(argb: 0xFF3DDC84)
    static let pause = Color(argb: 0xFFFFA23A)
    static let filler = Color(argb: 0xFFFFE600)

    static var uiBG: UIColor { UIColor(argb: themes[index][0]) }

    static var brandGradient: LinearGradient {
        LinearGradient(colors: index == 0 || index == 1 ? [accent2, accent, coral] : [accent2, accent],
                       startPoint: .leading, endPoint: .trailing)
    }

    /// Text color palette used by color swatches.
    static let palette: [UInt32] = [
        0xFFFFFFFF, 0xFFFFEB3B, 0xFFFFC107, 0xFFFF9800, 0xFFFF5722, 0xFFF44336, 0xFFE91E63, 0xFFB388FF,
        0xFF3F51B5, 0xFF2196F3, 0xFF00E5FF, 0xFF35D0BA, 0xFF4CAF50, 0xFFCDDC39,
        0xFF000000, 0xFF424242, 0xFF9E9E9E, 0xFFD7CCC8,
    ]
}

/// Shared sizes so the same kind of element looks the same on every screen.
enum Metrics {
    /// Corner radii: small controls and thumbnails, cards and tiles, sheets and panels.
    static let radiusSmall: CGFloat = 12
    static let radiusTile: CGFloat = 14
    static let radius: CGFloat = 16
    static let radiusLarge: CGFloat = 24
    /// Spacing inside cards and between rows.
    static let padding: CGFloat = 14
    static let gap: CGFloat = 8
    /// Apple's minimum touch target.
    static let touch: CGFloat = 44
    /// Opacity of disabled controls (all controls dim the same way).
    static let disabledOpacity: Double = 0.4
}

/// Text sizes: titles, section headers, body, secondary, captions. Nothing smaller than 11 pt. Views use only these.
enum TextSize {
    static let screenTitle: CGFloat = 20
    static let panelTitle: CGFloat = 16
    static let body: CGFloat = 15
    static let secondary: CGFloat = 13
    static let caption: CGFloat = 11
    /// Inside the shared components only: chips and messages, action tiles and tabs.
    static let chip: CGFloat = 14
    static let tile: CGFloat = 12
    static let logo: CGFloat = 28
}

/// Onest for the interface (Cyrillic + Latin), Unbounded for the logo and titles.
enum AppFont {
    static func regular(_ size: CGFloat) -> Font { .custom("Onest-Regular", fixedSize: size) }
    static func semibold(_ size: CGFloat) -> Font { .custom("Onest-SemiBold", fixedSize: size) }
    static func extraBold(_ size: CGFloat) -> Font { .custom("Onest-ExtraBold", fixedSize: size) }
    static func brand(_ size: CGFloat) -> Font { .custom("Unbounded-Bold", fixedSize: size) }
    static func ui(_ size: CGFloat, bold: Bool) -> Font { bold ? semibold(size) : regular(size) }
}

// MARK: - Time formatting

enum TimeFmt {
    /// 1,4
    static func decimal(_ v: Double, places: Int = 1) -> String {
        String(format: "%.\(places)f", v).replacingOccurrences(of: ".", with: ",")
    }

    /// 1:05
    static func clock(_ s: Double) -> String {
        let t = max(0, Int(s.rounded(.down)))
        return String(format: "%d:%02d", t / 60, t % 60)
    }

    /// 1:05,4
    static func tenths(_ s: Double) -> String {
        let v = max(0, s)
        let t = Int(v)
        return String(format: "%d:%02d,%d", t / 60, t % 60, Int((v - Double(t)) * 10))
    }

    /// 1:05,42
    static func precise(_ s: Double) -> String {
        let v = max(0, s)
        let t = Int(v)
        return String(format: "%d:%02d,%02d", t / 60, t % 60, Int((v - Double(t)) * 100))
    }
}
