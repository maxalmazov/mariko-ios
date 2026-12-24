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
    static var accent: Color { c(3) }
    static var accent2: Color { c(4) }
    static var text: Color { c(5) }
    static var text2: Color { c(6) }
    static let danger = Color(argb: 0xFFFF6B7A)
    static let coral = Color(argb: 0xFFFF8A4C)
    static let cue = Color(argb: 0xFF3C4A7A)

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

/// Text sizes: titles, section headers, body, secondary, captions. Nothing smaller than 11 pt.
enum TextSize {
    static let screenTitle: CGFloat = 20
    static let panelTitle: CGFloat = 16
    static let body: CGFloat = 15
    static let secondary: CGFloat = 13
    static let caption: CGFloat = 11
}

/// Onest for the interface (Cyrillic + Latin), Unbounded for the logo and titles.
enum AppFont {
    static func regular(_ size: CGFloat) -> Font { .custom("Onest-Regular", fixedSize: size) }
    static func semibold(_ size: CGFloat) -> Font { .custom("Onest-SemiBold", fixedSize: size) }
    static func extraBold(_ size: CGFloat) -> Font { .custom("Onest-ExtraBold", fixedSize: size) }
    static func brand(_ size: CGFloat) -> Font { .custom("Unbounded-Bold", fixedSize: size) }
    static func ui(_ size: CGFloat, bold: Bool) -> Font { bold ? semibold(size) : regular(size) }
}

// MARK: - Basic building blocks

struct MText: View {
    let text: String
    var size: CGFloat = 15
    var color: Color = Theme.text
    var bold = false

    init(_ text: String, size: CGFloat = 15, color: Color = Theme.text, bold: Bool = false) {
        self.text = text
        self.size = size
        self.color = color
        self.bold = bold
    }

    var body: some View {
        Text(verbatim: text).font(AppFont.ui(size, bold: bold)).foregroundStyle(color)
    }
}

/// An icon is decoration next to its text; buttons made only of an icon set their own label.
struct MIcon: View {
    let name: String
    var size: CGFloat = 24
    var tint: Color = Theme.text

    var body: some View {
        Image(name)
            .renderingMode(.template)
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            .foregroundStyle(tint)
            .accessibilityHidden(true)
    }
}

struct IconButton: View {
    let icon: String
    var tint: Color = Theme.text
    /// What VoiceOver says; by default a name for the icon.
    var label: String? = nil
    let action: () -> Void

    /// Spoken names of the icons used as buttons.
    static func spokenName(for icon: String) -> String {
        switch icon {
        case "ic_close": return localized("Close")
        case "ic_back": return localized("Back")
        case "ic_check": return localized("Done")
        case "ic_delete": return localized("Delete")
        case "ic_settings": return localized("Settings")
        case "ic_text": return localized("Rename")
        case "ic_undo": return localized("Undo")
        case "ic_redo": return localized("Redo")
        case "ic_download": return localized("Export video")
        case "ic_more": return localized("Actions")
        case "ic_play": return localized("Play")
        case "ic_pause": return localized("Pause")
        default: return icon.replacingOccurrences(of: "ic_", with: "")
        }
    }

    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            MIcon(name: icon, size: 24, tint: tint)
                .frame(width: Metrics.touch, height: Metrics.touch)
                .contentShape(Rectangle())
                .opacity(enabled ? 1 : Metrics.disabledOpacity)
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel(label ?? Self.spokenName(for: icon))
    }
}

/// Slight dimming on press, like Android ripples.
struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.6 : 1)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// Rounded pill; the selected one is filled with the accent color.
struct Chip: View {
    let label: String
    var selected = false
    var size: CGFloat = 15
    var height: CGFloat = 46
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            Text(verbatim: label)
                .font(AppFont.ui(size, bold: selected))
                .foregroundStyle(selected ? Theme.onAccent : Theme.text)
                .lineLimit(1)
                .padding(.horizontal, 18)
                .frame(minHeight: max(height, 32))
                .background(Capsule().fill(selected ? Theme.accent : Theme.surface2))
                .contentShape(Capsule().inset(by: -6))
                .opacity(enabled ? 1 : Metrics.disabledOpacity)
        }
        .buttonStyle(PressStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct ActionChip: View {
    let icon: String
    let label: String
    var danger = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ChipLabel(icon: icon, label: label, danger: danger)
        }
        .buttonStyle(PressStyle())
    }
}

/// The look of `ActionChip`, for controls that bring their own action (pickers, links).
struct ChipLabel: View {
    let icon: String
    let label: String
    var danger = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        HStack(spacing: 8) {
            MIcon(name: icon, size: 20, tint: danger ? Theme.danger : Theme.text)
            Text(verbatim: label)
                .font(AppFont.regular(15))
                .foregroundStyle(danger ? Theme.danger : Theme.text)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.leading, 16)
        .padding(.trailing, 18)
        .frame(minHeight: 46)
        .background(Capsule().fill(Theme.surface2))
        .opacity(enabled ? 1 : Metrics.disabledOpacity)
    }
}

struct PrimaryButton: View {
    let label: String
    var height: CGFloat = 52
    var fullWidth = false
    /// Shows a spinner instead of the label and ignores taps.
    var loading = false
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            ZStack {
                Text(verbatim: label)
                    .font(AppFont.semibold(15))
                    .foregroundStyle(Theme.onAccent)
                    .lineLimit(1)
                    .opacity(loading ? 0 : 1)
                if loading { ProgressView().tint(Theme.onAccent) }
            }
            .padding(.horizontal, 18)
            .frame(maxWidth: fullWidth ? .infinity : nil, minHeight: height)
            .background(Capsule().fill(Theme.brandGradient))
            .opacity(enabled ? 1 : Metrics.disabledOpacity)
        }
        .buttonStyle(PressStyle())
        .disabled(loading)
        .accessibilityLabel(label)
        .accessibilityValue(loading ? localized("In progress") : "")
    }
}

/// Bottom toolbar item: icon on top, caption below.
struct ToolItem: View {
    let icon: String
    let label: String
    /// The open tool: tinted pill, bold label and a bar under it (not color alone).
    var selected = false
    /// Smaller look while a panel is open.
    var compact = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: compact ? 2 : 3) {
                MIcon(name: icon, size: compact ? 22 : 26, tint: selected ? Theme.accent : Theme.text)
                Text(verbatim: label)
                    .font(AppFont.ui(12, bold: selected))
                    .foregroundStyle(selected ? Theme.text : Theme.text2)
                    .lineLimit(1)
                    .fixedSize()
                Capsule()
                    .fill(selected ? Theme.accent : .clear)
                    .frame(width: 18, height: 3)
            }
            .frame(maxWidth: .infinity, minHeight: Metrics.touch)
            .padding(.vertical, compact ? 4 : 7)
            .background(RoundedRectangle(cornerRadius: Metrics.radius - 2).fill(selected ? Theme.accent.opacity(0.16) : .clear))
            .contentShape(Rectangle())
            .animation(.easeOut(duration: 0.18), value: selected)
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Large square action: icon and caption on a surface tile.
struct BigAction: View {
    let icon: String
    let label: String
    var danger = false
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                MIcon(name: icon, size: 24, tint: danger ? Theme.danger : Theme.text)
                MText(label, size: 13, color: danger ? Theme.danger : Theme.text)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, minHeight: Metrics.touch)
            .padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: Metrics.radius).fill(Theme.surface2))
            .opacity(enabled ? 1 : Metrics.disabledOpacity)
        }
        .buttonStyle(PressStyle())
    }
}

/// Tile: an icon or a large glyph on top, a caption below. The selected one is highlighted.
struct Tile: View {
    var icon: String? = nil
    var glyph: String? = nil
    var glyphFont: Font? = nil
    let label: String
    var selected = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                if let icon {
                    MIcon(name: icon, size: 22, tint: selected ? Theme.accent : Theme.text)
                } else if let glyph {
                    Text(verbatim: glyph)
                        .font(glyphFont ?? AppFont.regular(22))
                        .foregroundStyle(selected ? Theme.accent : Theme.text)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                MText(label, size: 12, color: selected ? Theme.text : Theme.text2, bold: selected)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, minHeight: 64)
            .padding(.horizontal, 4)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: Metrics.radiusSmall + 2)
                    .fill(selected ? Theme.accent.opacity(0.2) : Theme.surface2)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Metrics.radiusSmall + 2)
                    .stroke(selected ? Theme.accent : .clear, lineWidth: 2)
            )
        }
        .buttonStyle(PressStyle())
    }
}

struct Segmented: View {
    let names: [String]
    let selected: Int
    let onSelect: (Int) -> Void

    var body: some View {
        HStack(spacing: 0) {
            ForEach(names.indices, id: \.self) { i in
                let on = i == selected
                Button {
                    onSelect(i)
                } label: {
                    Text(verbatim: names[i])
                        .font(AppFont.ui(14, bold: on))
                        .foregroundStyle(on ? Theme.onAccent : Theme.text)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, minHeight: 42)
                        .background(RoundedRectangle(cornerRadius: 13).fill(on ? Theme.accent : .clear))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(RoundedRectangle(cornerRadius: Metrics.radius).fill(Theme.surface2))
    }
}

struct SliderRow: View {
    let title: String
    let range: ClosedRange<Double>
    var step: Double = 1
    @Binding var value: Double
    var format: (Double) -> String = { "\(Int($0.rounded()))" }
    /// Called when the finger is lifted.
    var onEnd: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 2) {
            HStack {
                MText(title, size: 13, color: Theme.text2)
                Spacer()
                MText(format(value), size: 13, color: Theme.text, bold: true)
            }
            Slider(value: $value, in: range, step: step) { editing in
                if !editing { onEnd?() }
            }
            .tint(Theme.accent)
            .padding(.horizontal, 4)
            .frame(minHeight: Metrics.touch)
            .accessibilityLabel(title)
            .accessibilityValue(format(value))
        }
    }
}

/// A slider for values that need precision (text size): the picture follows the finger at once, without
/// steps, and the −/+ buttons change the value by one fine step.
struct FineSliderRow: View {
    let title: String
    let range: ClosedRange<Double>
    /// Step of the −/+ buttons; the shown value is rounded to it.
    var step: Double = 0.1
    let value: Double
    var format: (Double) -> String = { String(format: "%.1f", $0) }
    /// Before the first change of a slider move (for one undo step).
    var onBegin: () -> Void = {}
    /// Every change, live.
    let onChange: (Double) -> Void
    /// One −/+ press (its own undo step).
    var onStep: ((Double) -> Void)? = nil
    /// After a slider move, when the finger is lifted.
    var onEnd: () -> Void = {}

    @State private var moving = false
    @State private var live: Double = 0

    var body: some View {
        VStack(spacing: 2) {
            HStack {
                MText(title, size: 13, color: Theme.text2)
                Spacer()
                MText(format(moving ? live : value), size: 13, color: Theme.text, bold: true)
                    .monospacedDigit()
            }
            HStack(spacing: 4) {
                stepButton(-1)
                Slider(value: Binding(get: { moving ? live : value }, set: { v in
                    let r = Self.snapped(v, step: step, in: range)
                    if !moving {
                        moving = true
                        live = value
                        onBegin()
                    }
                    if abs(r - live) >= step / 2 {
                        live = r
                        onChange(r)
                    }
                }), in: range) { editing in
                    if !editing && moving {
                        moving = false
                        onEnd()
                    }
                }
                .tint(Theme.accent)
                .accessibilityLabel(title)
                .accessibilityValue(format(value))
                stepButton(1)
            }
            .frame(minHeight: Metrics.touch)
        }
    }

    /// `value` rounded to the nearest multiple of `step` and kept inside `range`.
    static func snapped(_ value: Double, step: Double, in range: ClosedRange<Double>) -> Double {
        let r = ((value / step).rounded() * step * 1000).rounded() / 1000
        return min(range.upperBound, max(range.lowerBound, r))
    }

    /// The value one −/+ press away from `value`.
    static func stepped(_ value: Double, by direction: Double, step: Double, in range: ClosedRange<Double>) -> Double {
        snapped(value + direction * step, step: step, in: range)
    }

    private func stepButton(_ dir: Double) -> some View {
        Button {
            (onStep ?? onChange)(Self.stepped(value, by: dir, step: step, in: range))
        } label: {
            Text(verbatim: dir < 0 ? "−" : "+")
                .font(AppFont.semibold(20))
                .foregroundStyle(Theme.text)
                .frame(width: 40, height: 40)
                .background(Circle().fill(Theme.surface2))
                .frame(width: Metrics.touch, height: Metrics.touch)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .disabled(dir < 0 ? value <= range.lowerBound : value >= range.upperBound)
        .accessibilityLabel(dir < 0 ? localized("Smaller") : localized("Bigger"))
    }
}

struct SwitchRow: View {
    let title: String
    var subtitle: String? = nil
    @Binding var isOn: Bool

    var body: some View {
        Button {
            isOn.toggle()
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    MText(title, size: 15, bold: true)
                    if let subtitle { MText(subtitle, size: 12, color: Theme.text2) }
                }
                Spacer(minLength: 0)
                Toggle("", isOn: $isOn).labelsHidden().tint(Theme.accent)
            }
            .padding(.leading, 16)
            .padding(.trailing, 12)
            .padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: Metrics.radius).fill(Theme.surface2))
        }
        .buttonStyle(.plain)
    }
}

struct SectionLabel: View {
    let text: String
    var body: some View {
        Text(verbatim: text.uppercased())
            .font(AppFont.semibold(11))
            .tracking(0.9)
            .foregroundStyle(Theme.text2)
            .padding(.top, 12)
            .padding(.bottom, 4)
    }
}

/// A row of color circles. The first (optional) is "none", the last opens a custom color picker.
struct Swatches: View {
    let selected: UInt32?
    var withNone = false
    var onNone: () -> Void = {}
    let onPick: (UInt32) -> Void
    @State private var custom: Color = .white

    var body: some View {
        FlowLayout(spacing: 8) {
            if withNone {
                Button(action: onNone) {
                    ZStack {
                        Circle().stroke(selected == nil ? Theme.accent : Color.white.opacity(0.4),
                                        lineWidth: selected == nil ? 3 : 1)
                        Path { p in
                            p.move(to: CGPoint(x: 9, y: 29))
                            p.addLine(to: CGPoint(x: 29, y: 9))
                        }
                        .stroke(Theme.danger, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    }
                    .frame(width: 38, height: 38)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(localized("None"))
            }
            ForEach(Theme.palette, id: \.self) { col in
                let sel = selected.map { ($0 & 0xFFFFFF) == (col & 0xFFFFFF) } ?? false
                Button {
                    onPick(col)
                } label: {
                    Circle()
                        .fill(Color(argb: col))
                        .overlay(Circle().stroke(sel ? Theme.accent : Color.white.opacity(0.4), lineWidth: sel ? 3 : 1))
                        .frame(width: 38, height: 38)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(localized("Color") + " " + String(format: "#%06X", col & 0xFFFFFF))
                .accessibilityAddTraits(sel ? .isSelected : [])
            }
            ColorPicker(localized("Another color"), selection: Binding(
                get: { custom },
                set: { c in
                    custom = c
                    onPick(UIColor(c).argb | 0xFF000000)
                }), supportsOpacity: false)
                .labelsHidden()
                .frame(width: 38, height: 38)
        }
    }
}

/// Lays children out left to right, wrapping to a new row when needed.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0, used: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > 0 && x + s.width > maxW {
                y += rowH + spacing
                x = 0
                rowH = 0
            }
            x += s.width + spacing
            used = max(used, x - spacing)
            rowH = max(rowH, s.height)
        }
        return CGSize(width: proposal.width ?? used, height: y + rowH)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > 0 && x + s.width > bounds.width {
                y += rowH + spacing
                x = 0
                rowH = 0
            }
            v.place(at: CGPoint(x: bounds.minX + x, y: bounds.minY + y), proposal: ProposedViewSize(s))
            x += s.width + spacing
            rowH = max(rowH, s.height)
        }
    }
}

/// Equal-width tiles in `columns` columns.
struct TileGrid<Content: View>: View {
    let columns: Int
    @ViewBuilder let content: () -> Content

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: columns), spacing: 6) {
            content()
        }
    }
}

// MARK: - Action sheet in the app style

struct SheetAction: Identifiable {
    let id = UUID()
    let icon: String
    let title: String
    var subtitle: String? = nil
    var danger = false
    var selected = false
    let run: () -> Void
}

struct ActionSheetContent: Identifiable {
    let id = UUID()
    let title: String
    let actions: [SheetAction]
}

struct ActionSheetView: View {
    let content: ActionSheetContent
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            MText(content.title, size: 17, bold: true)
                .padding(.horizontal, 20)
                .padding(.top, 22)
                .padding(.bottom, 10)
            ScrollView {
                VStack(spacing: 6) {
                    ForEach(content.actions) { a in
                        Button {
                            dismiss()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { a.run() }
                        } label: {
                            HStack(spacing: 14) {
                                MIcon(name: a.icon, size: 22, tint: a.danger ? Theme.danger : (a.selected ? Theme.accent : Theme.text))
                                    .frame(width: 44, height: 44)
                                    .background(RoundedRectangle(cornerRadius: Metrics.radiusSmall + 2).fill(Theme.surface2))
                                VStack(alignment: .leading, spacing: 2) {
                                    MText(a.title, size: 15, color: a.danger ? Theme.danger : Theme.text, bold: true)
                                    if let s = a.subtitle { MText(s, size: 12, color: Theme.text2) }
                                }
                                Spacer(minLength: 0)
                                if a.selected { MIcon(name: "ic_check", size: 22, tint: Theme.accent) }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(PressStyle())
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 20)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Theme.surface)
    }
}

// MARK: - Time formatting

enum TimeFmt {
    /// 1:05
    static func clock(_ s: Double) -> String {
        let t = max(0, Int(s.rounded(.down)))
        return String(format: "%d:%02d", t / 60, t % 60)
    }

    /// 1:05.4
    static func tenths(_ s: Double) -> String {
        let v = max(0, s)
        let t = Int(v)
        return String(format: "%d:%02d.%d", t / 60, t % 60, Int((v - Double(t)) * 10))
    }

    /// 1:05,42
    static func precise(_ s: Double) -> String {
        let v = max(0, s)
        let t = Int(v)
        return String(format: "%d:%02d,%02d", t / 60, t % 60, Int((v - Double(t)) * 100))
    }
}

/// The editor's tool tabs. When every tab fits at a readable width they share the row evenly; on narrow
/// screens the row scrolls sideways with fixed widths (the next tab peeks out) and keeps the open one in view.
struct ToolTabs<ID: Hashable>: View {
    struct Item {
        let id: ID
        let icon: String
        let label: String
    }

    let items: [Item]
    let selected: ID?
    let compact: Bool
    let onTap: (ID) -> Void

    /// Narrowest tab that shows the longest Russian label in 12 pt without shrinking.
    static var minWidth: CGFloat { 68 }

    var body: some View {
        GeometryReader { geo in
            let even = geo.size.width / CGFloat(max(1, items.count))
            if even >= Self.minWidth {
                HStack(spacing: 0) {
                    ForEach(items.indices, id: \.self) { k in tab(items[k]).frame(width: even) }
                }
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 0) {
                            ForEach(items.indices, id: \.self) { k in
                                tab(items[k]).frame(width: Self.minWidth).id(k)
                            }
                        }
                        .padding(.horizontal, 2)
                    }
                    .onChange(of: selected) { _, s in
                        if let k = items.firstIndex(where: { $0.id == s }) {
                            withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(k, anchor: .center) }
                        }
                    }
                }
            }
        }
        .frame(height: compact ? 58 : 66)
    }

    private func tab(_ it: Item) -> some View {
        ToolItem(icon: it.icon, label: it.label, selected: selected == it.id, compact: compact) { onTap(it.id) }
            .accessibilityIdentifier("tool.\(it.icon)")
    }
}
