import SwiftUI
import UIKit

// The shared look of the app (docs/design.md, sections 1, 3, 9). Screens only assemble these components:
// tools/check_design.py fails when a view makes a button, a background or a text size of its own.

// MARK: - Text and icons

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
        Text(verbatim: text).font(AppFont.ui(size, bold: bold)).foregroundStyle(color).fadesWhileHeld()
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

// MARK: - Buttons

/// Every button dims the same way while it is pressed.
struct PressStyle: ButtonStyle {
    static let pressedOpacity = 0.6

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? Self.pressedOpacity : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// A part of a screen that can be tapped but is not a button to look at: a card, a word, a picture.
struct PressArea<Content: View>: View {
    let action: () -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        Button(action: action, label: content).buttonStyle(PressStyle()).fadesWhileHeld()
    }
}

/// The main action of a panel or a window. At most one of them is on the screen.
struct PrimaryButton: View {
    static let height: CGFloat = 52
    let label: String
    var fullWidth = false
    /// Shows a spinner instead of the label and ignores taps.
    var loading = false
    let action: () -> Void

    var body: some View {
        Button(action: action) { PrimaryLabel(label: label, fullWidth: fullWidth, loading: loading) }
            .buttonStyle(PressStyle())
            .fadesWhileHeld()
            .disabled(loading)
            .accessibilityLabel(label)
            .accessibilityValue(loading ? localized("In progress") : "")
    }
}

/// The look of `PrimaryButton`, for controls that bring their own action (sharing).
struct PrimaryLabel: View {
    var icon: String? = nil
    let label: String
    var fullWidth = false
    var loading = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        ZStack {
            HStack(spacing: Metrics.gap) {
                if let icon { MIcon(name: icon, size: 20, tint: Theme.onAccent) }
                MText(label, color: Theme.onAccent, bold: true).multilineTextAlignment(.center)
            }
            .opacity(loading ? 0 : 1)
            if loading { ProgressView().tint(Theme.onAccent) }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 6)
        .frame(maxWidth: fullWidth ? .infinity : nil, minHeight: PrimaryButton.height)
        .background(Capsule().fill(Theme.brandGradient))
        .opacity(enabled ? 1 : Metrics.disabledOpacity)
    }
}

/// Any other action with words. The red one deletes or removes.
struct SecondaryButton: View {
    static let height: CGFloat = 46
    var icon: String? = nil
    let label: String
    var danger = false
    let action: () -> Void

    @Environment(\.onChoice) private var onChoice

    var body: some View {
        Button {
            action()
            onChoice()
        } label: { SecondaryLabel(icon: icon, label: label, danger: danger) }.buttonStyle(PressStyle()).fadesWhileHeld()
    }
}

/// The look of `SecondaryButton`, for controls that bring their own action (pickers, links).
struct SecondaryLabel: View {
    var icon: String? = nil
    let label: String
    var danger = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        HStack(spacing: Metrics.gap) {
            if let icon { MIcon(name: icon, size: 20, tint: danger ? Theme.danger : Theme.text) }
            MText(label, color: danger ? Theme.danger : Theme.text).multilineTextAlignment(.leading)
            Spacer(minLength: 0)
        }
        .padding(.leading, 16)
        .padding(.trailing, 18)
        .padding(.vertical, 5)
        .frame(minHeight: SecondaryButton.height)
        .background(Capsule().fill(Theme.surface2))
        .opacity(enabled ? 1 : Metrics.disabledOpacity)
    }
}

/// Words in the accent color, in dialogs only.
struct TextButton: View {
    let label: String
    var danger = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            MText(label, color: danger ? Theme.danger : Theme.accent, bold: true)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, minHeight: Metrics.touch)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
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
        .fadesWhileHeld()
        .accessibilityLabel(label ?? Self.spokenName(for: icon))
    }
}

/// One of several choices, or something that is on or off.
/// A button with a sign of the system, for formatting text: everybody knows these from other apps.
struct SymbolButton: View {
    let symbol: String
    let label: String
    var isOn = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(isOn ? Theme.onAccent : Theme.text)
                .frame(width: Metrics.touch, height: 38)
                .background(RoundedRectangle(cornerRadius: Metrics.radiusSmall).fill(isOn ? Theme.accent : Theme.surface2))
                .frame(height: Metrics.touch)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel(label)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// Color circles in one row that scrolls sideways, with any other color at the end.
struct ColorRow: View {
    let colors: [UInt32]
    let selected: UInt32?
    let onPick: (UInt32) -> Void
    @State private var custom: Color = .white

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 2) {
                ForEach(colors, id: \.self) { c in
                    let isSelected = selected.map { $0 & 0xFFFFFF == c & 0xFFFFFF } ?? false
                    Button { onPick(c) } label: {
                        Circle()
                            .fill(Color(argb: c))
                            .overlay(Circle().stroke(isSelected ? Theme.accent : Color.white.opacity(0.4), lineWidth: isSelected ? 3 : 1))
                            .frame(width: 32, height: 32)
                            .frame(width: 40, height: Metrics.touch)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PressStyle())
                    .accessibilityLabel(localized("Color") + " " + String(format: "#%06X", c & 0xFFFFFF))
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
                ColorPicker(localized("Another color"), selection: Binding(get: { custom }, set: { c in
                    custom = c
                    onPick(UIColor(c).argb | 0xFF000000)
                }), supportsOpacity: false)
                    .labelsHidden()
                    .frame(width: 40, height: Metrics.touch)
            }
        }
    }
}

struct Chip: View {
    static let height: CGFloat = 40
    let label: String
    var selected = false
    var danger = false
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            Text(verbatim: label)
                .font(AppFont.ui(TextSize.chip, bold: selected))
                .foregroundStyle(selected ? Theme.onAccent : danger ? Theme.danger : Theme.text)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 16)
                .frame(minHeight: Self.height)
                .background(Capsule().fill(selected ? Theme.accent : Theme.surface2))
                .contentShape(Capsule().inset(by: (Self.height - Metrics.touch) / 2))
                .opacity(enabled ? 1 : Metrics.disabledOpacity)
        }
        .buttonStyle(PressStyle())
        .fadesWhileHeld()
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Two to four equal choices in one row.
struct Segmented: View {
    static let height: CGFloat = 48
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
                        .font(AppFont.ui(TextSize.chip, bold: on))
                        .foregroundStyle(on ? Theme.onAccent : Theme.text)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, minHeight: Self.height - 6)
                        .background(RoundedRectangle(cornerRadius: Metrics.radius - 3).fill(on ? Theme.accent : .clear))
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressStyle())
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(3)
        .background(RoundedRectangle(cornerRadius: Metrics.radius).fill(Theme.surface2))
        .fadesWhileHeld()
    }
}

// MARK: - Action tiles

/// One action of a panel: an icon, or large letters, with a name under it.
struct ContextAction: Identifiable {
    let id: String
    let icon: String
    let label: String
    var danger = false
    var enabled = true
    /// The object is already changed by this action.
    var isOn = false
    /// False for a button that shows only its icon; the label is still read by VoiceOver.
    var showsLabel = true
    let perform: () -> Void
}

struct ActionTile: View {
    static let minHeight: CGFloat = 64
    /// Space beside the label inside the tile.
    static let inset: CGFloat = 4
    var icon: String? = nil
    /// Shown instead of an icon, in a font of its own: samples of fonts.
    var glyph: String? = nil
    var glyphFont: Font? = nil
    let label: String
    var danger = false
    var selected = false
    var showsLabel = true
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled

    private var tint: Color { danger ? Theme.danger : selected ? Theme.accent : Theme.text }

    @Environment(\.onChoice) private var onChoice

    var body: some View {
        Button {
            action()
            onChoice()
        } label: {
            VStack(spacing: 6) {
                if let icon {
                    MIcon(name: icon, size: showsLabel ? 22 : 28, tint: tint)
                } else if let glyph {
                    Text(verbatim: glyph).font(glyphFont ?? AppFont.semibold(22)).foregroundStyle(tint).lineLimit(1)
                }
                if showsLabel {
                    MText(label, size: TextSize.tile, color: danger ? Theme.danger : Theme.text, bold: selected)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, Self.inset)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: Self.minHeight, maxHeight: .infinity)
            .choiceLook(selected)
            .opacity(enabled ? 1 : Metrics.disabledOpacity)
        }
        .buttonStyle(PressStyle())
        .fadesWhileHeld()
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Tiles in up to four columns, or up to three when a name does not fit: words are never broken or cut. There are no empty
/// places: the tiles are shared out among the rows, and each row takes the whole width.
struct TileLayout: Layout {
    static let spacing: CGFloat = Metrics.gap
    let labels: [String]

    /// How many tiles each row has: 5 are 3 and 2, 8 are 4 and 4, or 3, 3 and 2 in three columns.
    static func rows(_ count: Int, columns: Int) -> [Int] {
        guard count > 0 else { return [] }
        let n = (count + columns - 1) / columns
        return (0..<n).map { count / n + ($0 < count % n ? 1 : 0) }
    }

    static func cell(_ row: Int, width: CGFloat) -> CGFloat { max(1, (width - CGFloat(row - 1) * spacing) / CGFloat(row)) }

    static func columns(for labels: [String], width: CGFloat) -> Int {
        func fit(_ columns: Int) -> Bool {
            var k = 0
            for row in rows(labels.count, columns: columns) {
                let room = cell(row, width: width) - 2 * ActionTile.inset
                for label in labels[k..<(k + row)] where !fits(label, in: room) { return false }
                k += row
            }
            return true
        }
        return fit(4) ? 4 : fit(3) ? 3 : 2
    }

    /// The label takes at most two lines and every word of it is whole.
    static func fits(_ label: String, in width: CGFloat) -> Bool {
        // Selected tiles are set in the wider semibold.
        let font = UIFont(name: "Onest-SemiBold", size: TextSize.tile) ?? .systemFont(ofSize: TextSize.tile, weight: .semibold)
        func length(_ s: String) -> CGFloat { (s as NSString).size(withAttributes: [.font: font]).width.rounded(.up) }
        var lines = 1, line = ""
        for word in label.split(separator: " ").map(String.init) {
            if length(word) > width { return false }
            let longer = line.isEmpty ? word : line + " " + word
            if length(longer) <= width { line = longer } else { lines += 1; line = word }
        }
        return lines <= 2
    }

    /// Rows with the height of their highest tile.
    private func grid(_ width: CGFloat, _ subviews: Subviews) -> [(range: Range<Int>, cell: CGFloat, height: CGFloat)] {
        let names = labels.count == subviews.count ? labels : labels + Array(repeating: "", count: max(0, subviews.count - labels.count))
        var k = 0
        return Self.rows(subviews.count, columns: Self.columns(for: names, width: width)).map { n in
            let cell = Self.cell(n, width: width), range = k..<(k + n)
            k += n
            return (range, cell, range.map { subviews[$0].sizeThatFits(ProposedViewSize(width: cell, height: nil)).height }.max() ?? 0)
        }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.replacingUnspecifiedDimensions(by: CGSize(width: 340, height: 0)).width
        guard width.isFinite, !subviews.isEmpty else { return .zero }
        let g = grid(width, subviews)
        return CGSize(width: width, height: g.reduce(0) { $0 + $1.height } + CGFloat(g.count - 1) * Self.spacing)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in grid(bounds.width, subviews) {
            for (c, k) in row.range.enumerated() {
                subviews[k].place(at: CGPoint(x: bounds.minX + CGFloat(c) * (row.cell + Self.spacing), y: y),
                                  proposal: ProposedViewSize(width: row.cell, height: row.height))
            }
            y += row.height + Self.spacing
        }
    }
}

/// The actions of the selected object or of a group.
struct ActionGrid: View {
    let actions: [ContextAction]

    var body: some View {
        TileLayout(labels: actions.map { $0.showsLabel ? $0.label : "" }) {
            ForEach(actions) { a in
                ActionTile(icon: a.icon, label: a.label, danger: a.danger, selected: a.isOn, showsLabel: a.showsLabel, action: a.perform)
                    .disabled(!a.enabled)
                    .accessibilityIdentifier("action.\(a.id)")
            }
        }
    }
}

/// The first line of a panel: what its actions apply to.
struct SelectedLine: View {
    let text: String

    var body: some View {
        MText(text, size: TextSize.secondary, color: Theme.text2)
            .lineLimit(1)
            .accessibilityLabel(localized("Selected: %@", text))
    }
}

/// A titled group of actions.
struct ToolGroup: View {
    let title: String
    let actions: [ContextAction]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            SectionLabel(text: title).accessibilityAddTraits(.isHeader)
            ActionGrid(actions: actions)
        }
    }
}

// MARK: - Pictures, words and rows to choose

/// Something to choose by its look: a sticker, an emoji, a filter, a style. `label` goes under it when it is given.
struct PictureTile<Content: View>: View {
    var label: String? = nil
    let width: CGFloat
    var height: CGFloat = 64
    var selected = false
    let action: () -> Void
    @ViewBuilder let content: () -> Content

    @Environment(\.onChoice) private var onChoice

    var body: some View {
        Button {
            action()
            onChoice()
        } label: {
            VStack(spacing: 3) {
                content()
                    .frame(width: width, height: height)
                    .clipShape(RoundedRectangle(cornerRadius: Metrics.radiusTile))
                    .choiceLook(selected)
                if let label {
                    MText(label, size: TextSize.caption, color: selected ? Theme.text : Theme.text2, bold: selected)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .frame(width: width + 6)
                }
            }
        }
        .buttonStyle(PressStyle())
        .fadesWhileHeld()
        .accessibilityLabel(label ?? "")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// One line of a list that can be chosen: a track, a project setting, a choice in a small window.
struct ListRow<Leading: View>: View {
    let title: String
    var subtitle: String? = nil
    var danger = false
    var selected = false
    /// Icon at the right end; a selected row has a check mark there.
    var trailing: String? = nil
    var fill: Color = Theme.surface2
    let action: () -> Void
    @ViewBuilder let leading: () -> Leading

    @Environment(\.onChoice) private var onChoice

    var body: some View {
        Button {
            action()
            onChoice()
        } label: {
            HStack(spacing: 12) {
                leading()
                VStack(alignment: .leading, spacing: 2) {
                    MText(title, color: danger ? Theme.danger : Theme.text, bold: true)
                    if let subtitle, !subtitle.isEmpty { MText(subtitle, size: TextSize.secondary, color: Theme.text2) }
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                if selected {
                    MIcon(name: "ic_check", size: 22, tint: Theme.accent)
                } else if let trailing {
                    MIcon(name: trailing, size: 20, tint: Theme.text2)
                }
            }
            .padding(.horizontal, Metrics.padding)
            .padding(.vertical, 8)
            .frame(minHeight: 56)
            .rowLook(selected, fill: fill)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .fadesWhileHeld()
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
    }
}

extension ListRow where Leading == MIcon {
    init(icon: String, title: String, subtitle: String? = nil, danger: Bool = false, selected: Bool = false, trailing: String? = nil,
         fill: Color = Theme.surface2, action: @escaping () -> Void) {
        self.init(title: title, subtitle: subtitle, danger: danger, selected: selected, trailing: trailing, fill: fill, action: action) {
            MIcon(name: icon, size: 22, tint: danger ? Theme.danger : selected ? Theme.accent : Theme.text)
        }
    }
}

extension ListRow where Leading == EmptyView {
    init(title: String, subtitle: String? = nil, danger: Bool = false, selected: Bool = false, trailing: String? = nil,
         fill: Color = Theme.surface2, action: @escaping () -> Void) {
        self.init(title: title, subtitle: subtitle, danger: danger, selected: selected, trailing: trailing, fill: fill, action: action) { EmptyView() }
    }
}

// MARK: - Backgrounds

extension View {
    /// A tile to choose: the selected one is tinted and framed.
    func choiceLook(_ selected: Bool) -> some View {
        background(RoundedRectangle(cornerRadius: Metrics.radiusTile).fill(selected ? Theme.accent.opacity(0.2) : Theme.surface2))
            .overlay(RoundedRectangle(cornerRadius: Metrics.radiusTile).strokeBorder(selected ? Theme.accent : .clear, lineWidth: 2))
    }

    /// A row or a card to choose: the selected one is framed.
    func rowLook(_ selected: Bool, fill: Color = Theme.surface2) -> some View {
        background(RoundedRectangle(cornerRadius: Metrics.radius).fill(fill))
            .overlay(RoundedRectangle(cornerRadius: Metrics.radius).strokeBorder(selected ? Theme.accent : .clear, lineWidth: 2))
    }

    /// A card with its content.
    func card(_ fill: Color = Theme.surface2, padding: CGFloat = Metrics.padding) -> some View {
        self.padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: Metrics.radius).fill(fill))
    }

    /// The panel at the bottom of the editor.
    func panelLook() -> some View {
        background(UnevenRoundedRectangle(topLeadingRadius: Metrics.radiusLarge, topTrailingRadius: Metrics.radiusLarge, style: .continuous)
            .fill(Theme.surface)
            .ignoresSafeArea(edges: .bottom)
            .fadesWhileHeld())
    }

    /// A small window over the screen.
    func windowCard() -> some View { background(RoundedRectangle(cornerRadius: Metrics.radiusLarge).fill(Theme.surface)) }

    /// A word of a text to choose; a marked one is underlined in yellow.
    func wordLook(selected: Bool, isMarked: Bool) -> some View {
        background(RoundedRectangle(cornerRadius: 6).fill(selected ? Theme.accent : isMarked ? Theme.filler.opacity(0.33) : .clear))
            .overlay(alignment: .bottom) {
                if isMarked && !selected { Rectangle().fill(Theme.filler).frame(height: 2) }
            }
    }

    /// A note that must not be missed.
    func warningLook() -> some View {
        padding(10).background(RoundedRectangle(cornerRadius: Metrics.radiusSmall).fill(Theme.coral.opacity(0.15)))
    }

    /// The field of a drawn curve.
    func graphLook() -> some View { background(RoundedRectangle(cornerRadius: Metrics.radiusTile).fill(Theme.surface2)) }

    /// A field to type in.
    /// The sheet a title is written on: light for dark letters.
    func writingSheetLook(isLight: Bool) -> some View {
        background(RoundedRectangle(cornerRadius: Metrics.radius).fill(isLight ? Color(argb: 0xFFD9DCE4) : Theme.surface2))
    }

    func fieldLook() -> some View {
        font(AppFont.regular(TextSize.panelTitle))
            .foregroundStyle(Theme.text)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(minHeight: Metrics.touch)
            .background(RoundedRectangle(cornerRadius: Metrics.radiusSmall).fill(Theme.surface2))
    }
}

/// A small value over the picture or in a card.
struct Badge: View {
    let text: String

    var body: some View {
        // The dark background of the theme: white, and all the more pink, is hard to read on pink over a moving picture.
        Text(verbatim: text).font(AppFont.semibold(TextSize.caption)).foregroundStyle(Theme.bg)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(Theme.accent))
            .fixedSize()
    }
}

// MARK: - Sliders and switches

struct SliderRow: View {
    let title: String
    let range: ClosedRange<Double>
    var step: Double = 1
    @Binding var value: Double
    var format: (Double) -> String = { "\(Int($0.rounded()))" }
    /// Called when the finger is lifted.
    var onEnd: (() -> Void)? = nil
    @State private var id = UUID()
    @State private var isHeld = false
    /// Changed, but `onEnd` does not know yet.
    @State private var isChanged = false
    @Environment(\.hold) private var hold

    var body: some View {
        VStack(spacing: 2) {
            HStack {
                MText(title, size: TextSize.secondary, color: Theme.text2)
                Spacer()
                MText(format(value), size: TextSize.secondary, bold: true).monospacedDigit()
            }
            Slider(value: Binding(get: { value }, set: { v in
                guard v != value else { return }
                value = v
                isChanged = true
            }), in: range, step: step) { editing in
                if editing { begin() } else { end() }
            }
            .tint(Theme.accent)
            .padding(.horizontal, 4)
            .frame(minHeight: Metrics.touch)
            .accessibilityLabel(title)
            .accessibilityValue(format(value))
        }
        .staysBrightWhile(isHeld)
        .whenReleased(value) { end() }
    }

    private func begin() {
        guard TouchWatch.isTouching else { return }
        isHeld = true
        hold(.slider(id))
    }

    /// The watch over the fingers and the slider itself both tell about the end, in any order; a value is reported once.
    private func end() {
        if isHeld {
            isHeld = false
            hold(nil)
        }
        guard isChanged else { return }
        isChanged = false
        onEnd?()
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
    var format: (Double) -> String = { TimeFmt.decimal($0) }
    /// Equal ways of the finger multiply the value equally: for zooms, where half and double are equally far from 100 %.
    var isGeometric = false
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
    @State private var id = UUID()
    @State private var isHeld = false
    @Environment(\.hold) private var hold

    var body: some View {
        VStack(spacing: 2) {
            HStack {
                MText(title, size: TextSize.secondary, color: Theme.text2)
                Spacer()
                MText(format(moving ? live : value), size: TextSize.secondary, bold: true)
                    .monospacedDigit()
            }
            HStack(spacing: 4) {
                stepButton(-1)
                Slider(value: Binding(get: { onTrack(moving ? live : value) }, set: { v in
                    let r = Self.snapped(isGeometric ? exp(v) : v, step: step, in: range)
                    if !moving {
                        // The slider can repeat its value after the finger has left.
                        guard abs(r - value) >= step / 2 else { return }
                        moving = true
                        live = value
                        onBegin()
                    }
                    if abs(r - live) >= step / 2 {
                        live = r
                        onChange(r)
                    }
                }), in: onTrack(range.lowerBound)...onTrack(range.upperBound)) { editing in
                    guard editing else { return end() }
                    guard TouchWatch.isTouching else { return }
                    isHeld = true
                    hold(.slider(id))
                }
                .tint(Theme.accent)
                .accessibilityLabel(title)
                .accessibilityValue(format(value))
                stepButton(1)
            }
            .frame(minHeight: Metrics.touch)
        }
        .staysBrightWhile(isHeld)
        .whenReleased(live) { end() }
    }

    /// Where a value is on the slider.
    private func onTrack(_ value: Double) -> Double { isGeometric ? log(max(0.001, min(range.upperBound, max(range.lowerBound, value)))) : value }

    private func end() {
        if isHeld {
            isHeld = false
            hold(nil)
        }
        guard moving else { return }
        moving = false
        onEnd()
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
                    MText(title, bold: true)
                    if let subtitle { MText(subtitle, size: TextSize.secondary, color: Theme.text2) }
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                Toggle("", isOn: $isOn).labelsHidden().tint(Theme.accent)
            }
            .padding(.leading, 16)
            .padding(.trailing, 12)
            .padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: Metrics.radius).fill(Theme.surface2))
        }
        .buttonStyle(PressStyle())
        .fadesWhileHeld()
    }
}

struct SectionLabel: View {
    let text: String
    var body: some View {
        Text(verbatim: text.uppercased())
            .font(AppFont.semibold(TextSize.caption))
            .tracking(0.9)
            .foregroundStyle(Theme.text2)
            .padding(.top, 12)
            .padding(.bottom, 4)
            .fadesWhileHeld()
    }
}

/// A row of color circles. The first (optional) is "none", the last opens a custom color picker.
struct Swatches: View {
    private static let size: CGFloat = 38
    var colors = Theme.palette
    let selected: UInt32?
    var withNone = false
    var onNone: () -> Void = {}
    var allowsCustom = true
    let onPick: (UInt32) -> Void
    @State private var custom: Color = .white

    var body: some View {
        FlowLayout(spacing: Metrics.gap) {
            if withNone {
                Button(action: onNone) {
                    ZStack {
                        Circle().stroke(selected == nil ? Theme.accent : Color.white.opacity(0.4), lineWidth: selected == nil ? 3 : 1)
                        Path { p in
                            p.move(to: CGPoint(x: 9, y: 29))
                            p.addLine(to: CGPoint(x: 29, y: 9))
                        }
                        .stroke(Theme.danger, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    }
                    .frame(width: Self.size, height: Self.size)
                }
                .buttonStyle(PressStyle())
                .accessibilityLabel(localized("None"))
            }
            ForEach(colors, id: \.self) { col in
                let sel = selected.map { ($0 & 0xFFFFFF) == (col & 0xFFFFFF) } ?? false
                Button {
                    onPick(col)
                } label: {
                    Circle()
                        .fill(Color(argb: col))
                        .overlay(Circle().stroke(sel ? Theme.accent : Color.white.opacity(0.4), lineWidth: sel ? 3 : 1))
                        .frame(width: Self.size, height: Self.size)
                }
                .buttonStyle(PressStyle())
                .accessibilityLabel(localized("Color") + " " + String(format: "#%06X", col & 0xFFFFFF))
                .accessibilityAddTraits(sel ? .isSelected : [])
            }
            if allowsCustom {
                ColorPicker(localized("Another color"), selection: Binding(
                    get: { custom },
                    set: { c in
                        custom = c
                        onPick(UIColor(c).argb | 0xFF000000)
                    }), supportsOpacity: false)
                    .labelsHidden()
                    .frame(width: Self.size, height: Self.size)
            }
        }
        .fadesWhileHeld()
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

// MARK: - Tool tabs

/// The tabs of the editor: always there, equally wide, with names that are never cut.
struct ToolTabs<ID: Hashable>: View {
    struct Item {
        let id: ID
        let icon: String
        let label: String
    }

    let items: [Item]
    let selected: ID?
    /// A panel is open: smaller icons.
    let compact: Bool
    let onTap: (ID) -> Void

    static func height(compact: Bool) -> CGFloat { compact ? 58 : 66 }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(items, id: \.id) { item in
                let on = selected == item.id
                Button {
                    onTap(item.id)
                } label: {
                    VStack(spacing: compact ? 2 : 3) {
                        MIcon(name: item.icon, size: compact ? 22 : 26, tint: on ? Theme.accent : Theme.text)
                        MText(item.label, size: TextSize.tile, color: on ? Theme.text : Theme.text2, bold: on).lineLimit(1).fixedSize()
                        Capsule().fill(on ? Theme.accent : .clear).frame(width: 18, height: 3)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(RoundedRectangle(cornerRadius: Metrics.radiusTile).fill(on ? Theme.accent.opacity(0.16) : .clear))
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressStyle())
                .accessibilityLabel(item.label)
                .accessibilityAddTraits(on ? .isSelected : [])
                .accessibilityIdentifier("tool.\(item.icon)")
            }
        }
        .animation(.easeOut(duration: 0.18), value: selected)
        .frame(height: Self.height(compact: compact))
    }
}

/// The first row of the tool panel; an inner page has an arrow back. The small handle folds the panel to this row: a tap on
/// it, or a swipe down on the row; a swipe up or another tap brings the panel back.
struct PanelHeader: View {
    let title: String
    var isFolded = false
    var isExpanded = false
    /// Nil: the panel cannot be folded now.
    var onFold: ((Bool) -> Void)? = nil
    var onExpand: ((Bool) -> Void)? = nil
    var onBack: (() -> Void)? = nil
    let onDone: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                if let onBack { IconButton(icon: "ic_back", action: onBack).padding(.leading, -10).accessibilityIdentifier("panel.back") }
                MText(title, size: TextSize.panelTitle, bold: true).accessibilityAddTraits(.isHeader)
                Spacer()
                if let onExpand {
                    IconButton(icon: isExpanded ? "ic_down" : "ic_up", tint: Theme.text2,
                               label: isExpanded ? localized("Make the panel smaller") : localized("Make the panel larger")) { onExpand(!isExpanded) }
                        .accessibilityIdentifier("panel.expand")
                }
                IconButton(icon: "ic_check", tint: Theme.accent, label: localized("Done"), action: onDone).accessibilityIdentifier("panel.done")
            }
            .frame(height: Metrics.touch)
            .contentShape(Rectangle())
            .overlay(alignment: .top) { if onFold != nil || onExpand != nil { handle } }
            .simultaneousGesture(DragGesture(minimumDistance: 12).onEnded { v in
                guard abs(v.translation.height) > max(14, abs(v.translation.width)) else { return }
                // One height at a time: folded, usual, over the video.
                if v.translation.height > 0 {
                    if isExpanded { onExpand?(false) } else if !isFolded { onFold?(true) }
                } else {
                    if isFolded { onFold?(false) } else if !isExpanded { onExpand?(true) }
                }
            })
            if !isFolded {
                Rectangle().fill(Theme.text2.opacity(0.15)).frame(height: 1).padding(.bottom, 8)
            }
        }
        .fadesWhileHeld()
    }

    /// Folds and unfolds the panel. An expanded one, and that of a tool, which cannot be folded, changes between the larger heights.
    private var handle: some View {
        Button {
            if let onFold, !isExpanded { onFold(!isFolded) } else { onExpand?(!isExpanded) }
        } label: {
            Capsule().fill(Theme.text2.opacity(0.5)).frame(width: 36, height: 4)
                .frame(width: 120, height: Metrics.touch, alignment: .top)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel(isFolded ? localized("Unfold the panel") : isExpanded ? localized("Make the panel smaller")
                            : onFold != nil ? localized("Fold the panel") : localized("Make the panel larger"))
        .accessibilityIdentifier("panel.handle")
    }
}

// MARK: - Messages

/// A short message about what has just happened. It never catches a finger.
struct MessageView: View {
    let text: String

    var body: some View {
        MText(text, size: TextSize.chip)
            .multilineTextAlignment(.center)
            .lineLimit(2)
            .minimumScaleFactor(0.85)
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            .background(Capsule().fill(Theme.surface2).shadow(color: .black.opacity(0.35), radius: 6, y: 2))
            .padding(.horizontal, 16)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

extension View {
    /// Shows the messages of the editor at the top: of the video on the main screen, of the window in a window.
    func showsMessages(of ed: Editor, top: CGFloat = 8) -> some View {
        overlay(alignment: .top) {
            if let text = ed.toast {
                MessageView(text: text).padding(.top, top).transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: ed.toast)
    }
}

/// The large round sign over a resting video. A tap goes through it to the video, which plays.
struct PlayMark: View {
    var body: some View {
        MIcon(name: "ic_play", size: 34, tint: .white)
            .frame(width: 64, height: 64)
            .background(Circle().fill(.black.opacity(0.45)))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

// MARK: - Windows

/// The first row of every window.
struct WindowTitle: View {
    private let title: String
    private let closeLabel: String
    private let onClose: (() -> Void)?
    private let onBack: (() -> Void)?

    init(title: String, closeLabel: String = localized("Close"), onClose: @escaping () -> Void) {
        self.title = title
        self.closeLabel = closeLabel
        self.onClose = onClose
        onBack = nil
    }

    /// An inner page: an arrow before the title instead of the close button.
    init(title: String, onBack: @escaping () -> Void) {
        self.title = title
        closeLabel = ""
        onClose = nil
        self.onBack = onBack
    }

    var body: some View {
        HStack(spacing: 4) {
            if let onBack { IconButton(icon: "ic_back", action: onBack).padding(.leading, -10) }
            MText(title, size: TextSize.screenTitle, bold: true)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            if let onClose { IconButton(icon: "ic_close", label: closeLabel, action: onClose).padding(.trailing, -10) }
        }
        .frame(minHeight: Metrics.touch)
    }
}

/// A choice in a small window.
struct SheetAction: Identifiable {
    var id: String { title }
    let icon: String
    let title: String
    var subtitle: String? = nil
    var danger = false
    var selected = false
    /// A choice that is seen on the video at once: the window stays, so the next one can be tried.
    var keepsOpen = false
    let run: () -> Void
}

/// What a small window offers. The choices are made anew each time it is drawn, so the marked one is always the current one.
struct ActionSheetContent: Identifiable {
    struct More {
        let title: String
        let actions: () -> [SheetAction]
    }

    let id = UUID()
    let title: String
    let actions: () -> [SheetAction]
    /// A second choice that depends on the first, as a row of chips.
    let more: () -> More?

    init(title: String, actions: @escaping @autoclosure () -> [SheetAction], more: @escaping () -> More? = { nil }) {
        self.title = title
        self.actions = actions
        self.more = more
    }
}

extension View {
    /// Runs what was chosen in a window once the window is gone. Many choices open another window, and one that
    /// comes while the first is still closing is lost; a fixed delay was too short on a busy phone.
    func runsWhenClosed(_ chosen: (() -> Void)?) -> some View {
        onDisappear {
            guard let chosen else { return }
            DispatchQueue.main.async(execute: chosen)
        }
    }
}

// MARK: - Dialogs

/// One answer in a dialog.
struct DialogAction {
    enum Kind { case normal, danger, cancel }

    let label: String
    var kind = Kind.normal
    var run: () -> Void = {}

    static func cancel(_ run: @escaping () -> Void = {}) -> DialogAction { DialogAction(label: localized("Cancel"), kind: .cancel, run: run) }
}

/// A question that needs an answer before going on.
struct DialogView: View {
    let title: String
    var message = ""
    var placeholder: String? = nil
    var text: Binding<String>? = nil
    let actions: [DialogAction]
    let onAnswer: (DialogAction) -> Void
    @FocusState private var typing: Bool

    var body: some View {
        ZStack {
            Color.black.opacity(0.55).ignoresSafeArea()
            VStack(spacing: 10) {
                MText(title, size: TextSize.panelTitle, bold: true).accessibilityAddTraits(.isHeader)
                if !message.isEmpty { MText(message, size: TextSize.secondary, color: Theme.text2) }
                if let text {
                    TextField(placeholder ?? "", text: text).fieldLook().focused($typing).accessibilityLabel(placeholder ?? title)
                }
                VStack(spacing: 0) {
                    ForEach(actions.indices, id: \.self) { i in
                        TextButton(label: actions[i].label, danger: actions[i].kind == .danger) { onAnswer(actions[i]) }
                    }
                }
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(20)
            .frame(maxWidth: 340)
            .windowCard()
            .padding(24)
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
            .accessibilityIdentifier("dialog")
        }
        .preferredColorScheme(.dark)
        .onAppear { typing = text != nil }
    }
}

extension View {
    /// Asks a question over the whole screen. The answer runs after the dialog is gone, so it may open a window; values of the
    /// screen it needs are captured by its closure.
    func dialog(_ title: String, isPresented: Binding<Bool>, message: String = "", placeholder: String? = nil, text: Binding<String>? = nil,
                actions: [DialogAction]) -> some View {
        fullScreenCover(isPresented: isPresented) {
            DialogView(title: title, message: message, placeholder: placeholder, text: text, actions: actions) { action in
                isPresented.wrappedValue = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { action.run() }
            }
            .presentationBackground(.clear)
        }
        // It appears at once instead of sliding up like a screen.
        .transaction(value: isPresented.wrappedValue) { $0.disablesAnimations = true }
    }
}
