import SwiftUI

// Shared looks of the modes (docs/design.md, section 11): stepping aside, fading, the bars of focus mode, the header of an
// open tool, small windows. No tool builds its own.

// MARK: - Stepping aside

extension View {
    /// Takes no room, cannot be seen, touched or read, but stays alive: its scroll and choices are the same when it returns.
    func stepsAside(_ aside: Bool) -> some View {
        frame(height: aside ? 0 : nil, alignment: .top)
            .clipped()
            .opacity(aside ? 0 : 1)
            .allowsHitTesting(!aside)
            .accessibilityHidden(aside)
    }
}

private struct HeldControlKey: EnvironmentKey { static let defaultValue: HeldControl? = nil }
private struct HoldKey: EnvironmentKey { static let defaultValue: @MainActor (HeldControl?) -> Void = { _ in } }
private struct ChoiceKey: EnvironmentKey { static let defaultValue: @MainActor () -> Void = {} }
private struct IsFadeHandledKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    /// What a finger holds now.
    var heldControl: HeldControl? {
        get { self[HeldControlKey.self] }
        set { self[HeldControlKey.self] = newValue }
    }
    /// Reports that a finger took or left a slider.
    var hold: @MainActor (HeldControl?) -> Void {
        get { self[HoldKey.self] }
        set { self[HoldKey.self] = newValue }
    }
    /// Something was chosen with a tile, a row or a button: not a slider, a switch or a chip, which are often used several times.
    var onChoice: @MainActor () -> Void {
        get { self[ChoiceKey.self] }
        set { self[ChoiceKey.self] = newValue }
    }
    /// A view around this one fades already, or must stay bright.
    var isFadeHandled: Bool {
        get { self[IsFadeHandledKey.self] }
        set { self[IsFadeHandledKey.self] = newValue }
    }
}

struct FadesWhileHeld: ViewModifier {
    static let opacity = 0.1
    @Environment(\.heldControl) private var held
    @Environment(\.isFadeHandled) private var isHandled

    func body(content: Content) -> some View {
        content
            .environment(\.isFadeHandled, true)
            .opacity(held != nil && !isHandled ? Self.opacity : 1)
            .animation(ModeMotion.fade, value: held)
    }
}

private struct StaysBright: ViewModifier {
    let isHeld: Bool
    @Environment(\.heldControl) private var held
    @Environment(\.isFadeHandled) private var isHandled

    func body(content: Content) -> some View {
        content
            .environment(\.isFadeHandled, true)
            .opacity(held != nil && !isHeld && !isHandled ? FadesWhileHeld.opacity : 1)
            .animation(ModeMotion.fade, value: held)
    }
}

extension View {
    /// Fades while a finger holds a slider or moves an object. Only what is seen changes, never the layout.
    func fadesWhileHeld() -> some View { modifier(FadesWhileHeld()) }

    /// The slider that a finger holds stays bright, with its title and value; any other one fades.
    func staysBrightWhile(_ isHeld: Bool) -> some View { modifier(StaysBright(isHeld: isHeld)) }
}

// MARK: - Focus mode

/// The first row of focus mode: close (or Undo, where every change is applied at once), the name, the check mark.
struct FocusTopBar: View {
    static let height: CGFloat = 48
    let title: String
    /// Nil: every gesture is a step of its own, so there is Undo instead of close.
    let onClose: (() -> Void)?
    var canUndo = false
    var onUndo: () -> Void = {}
    let onDone: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            if let onClose {
                IconButton(icon: "ic_close", action: onClose).accessibilityIdentifier("focus.close")
            } else {
                IconButton(icon: "ic_undo", action: onUndo).disabled(!canUndo).accessibilityIdentifier("focus.undo")
            }
            MText(title, size: TextSize.panelTitle, bold: true)
                .lineLimit(1)
                .frame(maxWidth: .infinity)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("focus.title")
            IconButton(icon: "ic_check", tint: Theme.accent, action: onDone).accessibilityIdentifier("focus.done")
        }
        .padding(.horizontal, 6)
        .frame(height: Self.height)
    }
}

/// The controls under the picture in focus mode: a hint, then few controls; more of them are pages chosen with chips.
struct FocusBar<Content: View>: View {
    var hint: String? = nil
    var pages: [String] = []
    var page = 0
    var onPage: (Int) -> Void = { _ in }
    let maxHeight: CGFloat
    @ViewBuilder let content: () -> Content
    @State private var contentHeight: CGFloat = 0

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                if let hint {
                    MText(hint, size: TextSize.secondary, color: Theme.text2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !pages.isEmpty {
                    ChipRow {
                        ForEach(pages.indices, id: \.self) { k in Chip(label: pages[k], selected: k == page) { onPage(k) } }
                    }
                }
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Metrics.padding)
            .padding(.vertical, 8)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: min(maxHeight, max(44, contentHeight)))
        .panelLook()
    }
}

/// Chips in one row that scrolls sideways when they do not fit.
struct ChipRow<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) { HStack(spacing: Metrics.gap) { content() } }
            .scrollClipDisabled()
    }
}

/// A slider in one row, for the narrow bar of focus mode: name, slider, value.
struct CompactSlider: View {
    let title: String
    let range: ClosedRange<Double>
    var step: Double = 0.01
    let value: Double
    let format: (Double) -> String
    var onChange: (Double) -> Void = { _ in }
    /// With the last value, when the finger is lifted.
    let onEnd: (Double) -> Void
    @State private var live: Double?

    var body: some View {
        HStack(spacing: 10) {
            MText(title, size: TextSize.secondary, color: Theme.text2).lineLimit(1).frame(minWidth: 86, alignment: .leading)
            Slider(value: Binding(get: { live ?? value }, set: { v in
                // The slider can repeat its value after the finger has left.
                guard live != nil || v != value else { return }
                live = v
                onChange(v)
            }), in: range, step: step) { editing in
                if !editing { end() }
            }
            .tint(Theme.accent)
            .accessibilityLabel(title)
            .accessibilityValue(format(live ?? value))
            MText(format(live ?? value), size: TextSize.secondary, bold: true).monospacedDigit().frame(minWidth: 44, alignment: .trailing)
        }
        .frame(minHeight: Metrics.touch)
        .whenReleased(live) { end() }
    }

    private func end() {
        guard let v = live else { return }
        live = nil
        onEnd(v)
    }
}

/// The thin line of time over the bar of focus mode, with play. Marks can be tapped and dragged.
struct TimeBar: View {
    struct Mark: Identifiable {
        let id: Int
        let time: Double
        var isSelected = false
    }

    @ObservedObject var clock: Clock
    let range: ClosedRange<Double>
    let isPlaying: Bool
    var marks: [Mark] = []
    let onPlay: () -> Void
    let onSeek: (Double) -> Void
    var onMark: (Mark) -> Void = { _ in }
    /// The new time of a dragged mark; the second value is true when the finger is lifted.
    var onMoveMark: (Mark, Double, Bool) -> Void = { _, _, _ in }
    @State private var dragged: Mark?

    private var length: Double { max(0.01, range.upperBound - range.lowerBound) }

    var body: some View {
        HStack(spacing: 4) {
            IconButton(icon: isPlaying ? "ic_pause" : "ic_play", action: onPlay)
            GeometryReader { geo in line(geo.size) }
            MText(TimeFmt.tenths(clock.t), size: TextSize.secondary, color: Theme.text2).monospacedDigit()
        }
        .padding(.leading, 6)
        .padding(.trailing, Metrics.padding)
        .frame(height: Metrics.touch)
        .accessibilityElement(children: .contain)
        .accessibilityRepresentation {
            HStack {
                IconButton(icon: isPlaying ? "ic_pause" : "ic_play", action: onPlay)
                Slider(value: Binding(get: { clock.t }, set: onSeek), in: range).accessibilityLabel(localized("Time"))
            }
        }
    }

    private func x(_ t: Double, _ width: CGFloat) -> CGFloat { 8 + CGFloat(min(1, max(0, (t - range.lowerBound) / length))) * max(1, width - 16) }
    private func time(_ x: CGFloat, _ width: CGFloat) -> Double { range.lowerBound + Double(min(1, max(0, (x - 8) / max(1, width - 16)))) * length }

    private func line(_ size: CGSize) -> some View {
        let w = size.width, middle = size.height / 2, now = x(clock.t, w)
        return ZStack {
            Capsule().fill(Theme.surface2).frame(width: max(1, w - 16), height: 4)
            Capsule().fill(Theme.accent).frame(width: max(4, now - 8), height: 4).position(x: 8 + max(4, now - 8) / 2, y: middle)
            ForEach(marks) { m in
                RoundedRectangle(cornerRadius: 2)
                    .fill(m.isSelected ? Theme.accent : Theme.text)
                    .frame(width: 10, height: 10)
                    .rotationEffect(.degrees(45))
                    .position(x: x(m.time, w), y: middle)
            }
            Circle().fill(.white).frame(width: 16, height: 16).position(x: now, y: middle)
        }
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { v in
                if abs(v.translation.width) < 4 {
                    // A mark is taken before the line under it.
                    if dragged == nil { dragged = mark(at: v.startLocation.x, w) }
                    if dragged == nil { onSeek(time(v.location.x, w)) }
                } else if let dragged {
                    onMoveMark(dragged, time(v.location.x, w), false)
                } else {
                    onSeek(time(v.location.x, w))
                }
            }
            .onEnded { v in
                if let dragged {
                    if abs(v.translation.width) < 4 { onMark(dragged) } else { onMoveMark(dragged, time(v.location.x, w), true) }
                }
                dragged = nil
            })
    }

    private func mark(at p: CGFloat, _ width: CGFloat) -> Mark? {
        marks.min { abs(x($0.time, width) - p) < abs(x($1.time, width) - p) }.flatMap { abs(x($0.time, width) - p) < 16 ? $0 : nil }
    }
}

/// A color as a circle.
struct ColorDot: View {
    let color: UInt32

    var body: some View {
        Circle()
            .fill(Color(argb: 0xFF000000 | color))
            .overlay(Circle().stroke(.white, lineWidth: 1.5))
            .frame(width: 32, height: 32)
            .fadesWhileHeld()
            .accessibilityElement()
    }
}

/// A round button over the picture.
struct PictureButton: View {
    let icon: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            MIcon(name: icon, size: 20, tint: .white)
                .frame(width: 34, height: 34)
                .background(Circle().fill(.black.opacity(0.5)))
                .frame(width: 48, height: 48)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel(label)
    }
}

/// A dot on the picture that a finger drags. The place that can be touched is larger than the dot.
struct PictureHandle: View {
    static let touch: CGFloat = 48

    var body: some View {
        Circle()
            .fill(Theme.accent)
            .overlay(Circle().stroke(Color.white, lineWidth: 2))
            .frame(width: 20, height: 20)
            .frame(width: Self.touch, height: Self.touch)
            .contentShape(Rectangle())
    }
}

/// "1:1" over an enlarged picture: the usual size again.
struct ViewZoomChip: View {
    let onReset: () -> Void

    var body: some View {
        Chip(label: "1:1", action: onReset)
            .accessibilityLabel(localized("Usual size of the picture"))
            .padding(8)
    }
}

/// Fingers on the whole picture area of focus mode: one finger works, two fingers resize or enlarge the view.
struct TouchSurface: View {
    struct Touch {
        /// From the middle of the area.
        let start: CGPoint
        let location: CGPoint
        let translation: CGSize
    }

    @Binding var zoom: ViewZoom
    let picture: CGSize
    /// How far a finger moves before it counts as a drag.
    var slop: CGFloat = 4
    /// Asked when the second finger joins: true enlarges the view, false reports the pinch.
    let zoomsView: () -> Bool
    var onTap: (CGPoint) -> Void = { _ in }
    let onDrag: (Touch) -> Void
    var onPinch: (Double?, Double?) -> Void = { _, _ in }
    /// All fingers are lifted, or the two are; true after a drag or a pinch.
    let onEnd: (Bool) -> Void

    @GestureState private var isTouching = false
    @State private var last: Touch?
    @State private var isDragging = false
    @State private var isPinching = false
    @State private var isPinchTold = false
    @State private var isEnlarging = false
    /// Where the finger that is down now started.
    @State private var lastStart: CGPoint?
    /// Where the finger started that does nothing any more, since a second one joined it.
    @State private var lockedStart: CGPoint?
    @State private var zoomStart: (zoom: ViewZoom, anchor: CGPoint, translation: CGSize)?

    var body: some View {
        GeometryReader { geo in
            let area = geo.size
            Color.white.opacity(0.001)
                .contentShape(Rectangle())
                .gesture(drag(area).updating($isTouching) { _, state, _ in state = true })
                .onChange(of: isTouching) { _, now in if !now, !isPinching, !isEnlarging { finish() } }
                .onTwoFingers { _, _ in
                    beginPinch()
                    return true
                } move: { pinch($0, area) } end: { endPinch() }
        }
    }

    private func drag(_ area: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { v in
                func middle(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x - area.width / 2, y: p.y - area.height / 2) }
                let touch = Touch(start: middle(v.startLocation), location: middle(v.location), translation: v.translation)
                last = touch
                lastStart = v.startLocation
                if isPinching || isEnlarging { lockedStart = v.startLocation }
                guard lockedStart != v.startLocation else { return }
                if !isDragging, hypot(v.translation.width, v.translation.height) < slop { return }
                isDragging = true
                onDrag(touch)
            }
    }

    private func beginPinch() {
        if isDragging { onEnd(true); isDragging = false }
        lockedStart = lastStart
        if zoomsView() {
            isEnlarging = true
            zoomStart = (zoom, last?.location ?? .zero, last?.translation ?? .zero)
        } else {
            isPinching = true
        }
    }

    private func pinch(_ pair: FingerPair, _ area: CGSize) {
        if isPinching {
            // The first change is told from its beginning.
            if !isPinchTold { onPinch(1, 0) }
            isPinchTold = true
            onPinch(pair.magnification, pair.degrees)
        } else if let zoomStart {
            let moved = last.map { CGSize(width: $0.translation.width - zoomStart.translation.width, height: $0.translation.height - zoomStart.translation.height) }
            zoom = zoomStart.zoom.changed(by: pair.magnification, around: zoomStart.anchor, moved: moved ?? .zero, picture: picture, area: area)
        }
    }

    private func endPinch() {
        if isPinchTold { onEnd(true) }
        isPinching = false
        isPinchTold = false
        isEnlarging = false
        zoomStart = nil
        if !isTouching { finish() }
    }

    /// The last finger is lifted.
    private func finish() {
        if isDragging {
            onEnd(true)
        } else if lockedStart == nil, let last {
            onTap(last.location)
            onEnd(false)
        }
        last = nil
        lastStart = nil
        isDragging = false
        lockedStart = nil
    }
}

// MARK: - Adjust mode

/// The controls of an open tool in the panel: as high as they are, up to the height a panel may have.
struct ToolControls<Content: View>: View {
    let maxHeight: CGFloat
    /// Takes all the height it needs, up to the largest, whatever the views around it offer.
    var isExpanded = false
    @ViewBuilder let content: () -> Content
    @State private var contentHeight: CGFloat = 0

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) { content() }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, 12)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(minHeight: min(isExpanded ? maxHeight : 80, contentHeight), maxHeight: min(maxHeight, max(80, contentHeight)))
    }
}

// MARK: - Small windows

/// A short choice that takes the place of the panel: the video over it stays bright and moves up. What is chosen is applied at once.
struct SmallWindow: View {
    let content: ActionSheetContent
    let maxHeight: CGFloat
    let onClose: () -> Void
    @State private var contentHeight: CGFloat = 0
    @State private var pull: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            WindowTitle(title: content.title, onClose: onClose)
                .padding(.horizontal, Metrics.padding)
                .padding(.top, 6)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 6)
                    .onChanged { pull = max(0, $0.translation.height) }
                    .onEnded { v in
                        if v.translation.height > 50 { onClose() }
                        pull = 0
                    })
            ScrollView {
                VStack(alignment: .leading, spacing: Metrics.gap) {
                    ForEach(content.actions()) { a in
                        ListRow(icon: a.icon, title: a.title, subtitle: a.subtitle, danger: a.danger, selected: a.selected) {
                            if !a.keepsOpen { onClose() }
                            a.run()
                        }
                    }
                    if let more = content.more() {
                        MText(more.title, size: TextSize.secondary, color: Theme.text2)
                        ChipRow {
                            ForEach(more.actions()) { a in Chip(label: a.title, selected: a.selected, action: a.run) }
                        }
                    }
                }
                .padding(.horizontal, Metrics.padding)
                .padding(.vertical, 8)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: min(max(60, contentHeight), maxHeight - Metrics.touch - 6))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .panelLook()
        .offset(y: pull)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("window")
    }
}
