import CoreImage
import SwiftUI
import os

/// A free text title on the video: its own element with its own time, place and look. Unlike
/// subtitles it is not tied to speech, is not exported as a subtitle track and is not recognized.
struct TextTitle: Codable, Identifiable, Equatable {
    var id = UUID()
    var text: String
    var start: Double
    var end: Double
    /// Font, size, color, outline, box, position (posXPct, posPct) and rotation. Word highlighting is off.
    var style: StyleSettings
    /// Appearance and disappearance: see `TitleAnimation.names`.
    var anim = 1
    var animDuration = 0.4

    init(text: String, start: Double, end: Double, style: StyleSettings = TextTitle.defaultStyle) {
        self.text = text
        self.start = start
        self.end = end
        var s = style
        s.hlMode = 0
        self.style = s
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        start = try c.decodeIfPresent(Double.self, forKey: .start) ?? 0
        end = try c.decodeIfPresent(Double.self, forKey: .end) ?? start + 3
        style = try c.decodeIfPresent(StyleSettings.self, forKey: .style) ?? TextTitle.defaultStyle
        style.hlMode = 0
        anim = try c.decodeIfPresent(Int.self, forKey: .anim) ?? 1
        animDuration = try c.decodeIfPresent(Double.self, forKey: .animDuration) ?? 0.4
    }

    static var defaultStyle: StyleSettings {
        var s = StyleSettings()
        s.family = "asset:Montserrat-ExtraBold"
        s.bold = true
        s.sizePct = 8
        s.posPct = 30
        s.posXPct = 50
        s.maxWidthPct = 85
        s.hlMode = 0
        s.outline = true
        s.boxOpacity = 0
        return s
    }

    func isVisible(at t: Double) -> Bool { t >= start && t < end && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

/// Appearance and disappearance of titles; the same numbers drive preview and export.
enum TitleAnimation {
    static let names = ["No animation", "Fade", "Rise", "Pop"]

    struct Look: Equatable {
        var alpha: Double = 1
        var scale: Double = 1
        /// Shift down, fraction of the frame height.
        var dy: Double = 0
    }

    /// How a title looks `t` seconds after its start.
    static func look(_ title: TextTitle, at t: Double) -> Look {
        let length = max(0.01, title.end - title.start)
        let d = min(max(0.05, title.animDuration), length / 2)
        // 0 at the edges of the title, 1 after the appearance and before the disappearance.
        let k = max(0, min(1, min(t / d, (length - t) / d)))
        let e = 1 - pow(1 - k, 3)
        switch title.anim {
        case 1: return Look(alpha: e)
        case 2: return Look(alpha: e, dy: 0.04 * (1 - e))
        case 3: return Look(alpha: min(1, k * 2), scale: 0.6 + 0.4 * e + 0.08 * sin(.pi * e))
        default: return Look()
        }
    }
}

/// Title pictures, made by the subtitle renderer and kept for a few titles and sizes.
enum TitleImages {
    static let capacity = 24

    private struct State {
        var items: [String: SubtitleRenderer.Result] = [:]
        var order: [String] = []
    }

    /// `uncheckedState`: results hold immutable CGImages; the dictionary is only touched under the lock.
    private static let state = OSAllocatedUnfairLock(uncheckedState: State())

    /// Sorted keys: without them the encoder writes fields in a different order from call to call, the key
    /// changed for the same title and the picture was drawn again on every frame.
    private static let keyEncoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = .sortedKeys
        return e
    }()

    /// The picture does not depend on where the title is or how it is turned, so moving it reuses the picture.
    static func key(_ title: TextTitle, _ canvas: CGSize) -> String? {
        var s = title.style
        s.posXPct = 0
        s.posPct = 0
        s.rotDeg = 0
        guard let data = try? keyEncoder.encode(s) else { return nil }
        return "\(title.text.hashValue)|\(data.hashValue)|\(Int(canvas.width))x\(Int(canvas.height))"
    }

    /// The cached picture placed by the title's own position and rotation (as the renderer places it).
    static func placed(_ r: SubtitleRenderer.Result, _ title: TextTitle, _ canvas: CGSize) -> SubtitleRenderer.Result {
        let cx = max(0, min(canvas.width, canvas.width * CGFloat(title.style.posXPct) / 100))
        let cy = max(0, min(canvas.height, canvas.height * CGFloat(title.style.posPct) / 100))
        return SubtitleRenderer.Result(image: r.image, size: r.size, center: CGPoint(x: cx, y: cy), rotation: title.style.rotDeg)
    }

    /// The cached picture of a title, if it was drawn already; never draws.
    static func cached(_ title: TextTitle, canvas: CGSize) -> SubtitleRenderer.Result? {
        guard let k = key(title, canvas), let r = state.withLockUnchecked({ $0.items[k] }) else { return nil }
        return placed(r, title, canvas)
    }

    /// The picture of a title on a canvas of `canvas` pixels, positioned by its style.
    static func render(_ title: TextTitle, canvas: CGSize) -> SubtitleRenderer.Result? {
        let k = key(title, canvas)
        if let k, let hit = state.withLockUnchecked({ s -> SubtitleRenderer.Result? in
            guard let r = s.items[k] else { return nil }
            s.order.removeAll { $0 == k }
            s.order.append(k)
            return r
        }) { return placed(hit, title, canvas) }
        guard let r = SubtitleRenderer.render(title.text, style: title.style, canvas: canvas, active: -1) else { return nil }
        if let k {
            state.withLockUnchecked { s in
                s.items[k] = r
                s.order.removeAll { $0 == k }
                s.order.append(k)
                while s.order.count > capacity { s.items.removeValue(forKey: s.order.removeFirst()) }
            }
        }
        return placed(r, title, canvas)
    }

    static var count: Int { state.withLockUnchecked { $0.items.count } }

    static func purge() {
        state.withLockUnchecked { s in
            s.items.removeAll()
            s.order.removeAll()
        }
    }
}

/// Titles drawn by the export compositor.
final class TitleTrack: Sendable {
    let titles: [TextTitle]

    init(_ titles: [TextTitle]) { self.titles = titles }

    func draw(over base: CIImage, at t: Double, canvas size: CGSize) -> CIImage {
        var out = base
        for title in titles where title.isVisible(at: t) {
            guard let r = TitleImages.render(title, canvas: size) else { continue }
            let look = TitleAnimation.look(title, at: t - title.start)
            guard look.alpha > 0.001 else { continue }
            var img = CIImage(cgImage: r.image)
            // Core Image origin is bottom-left; rotation is clockwise on screen.
            let cy = size.height - r.center.y - CGFloat(look.dy) * size.height
            img = img.transformed(by: CGAffineTransform(translationX: -r.size.width / 2, y: -r.size.height / 2)
                .concatenating(CGAffineTransform(scaleX: look.scale, y: look.scale))
                .concatenating(CGAffineTransform(rotationAngle: -r.rotation * .pi / 180))
                .concatenating(CGAffineTransform(translationX: r.center.x, y: cy)))
            if look.alpha < 0.999 {
                img = img.applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: CGFloat(look.alpha))])
            }
            out = img.composited(over: out)
        }
        return out
    }
}

// MARK: - Editing

extension Editor {
    var titleIndex: Int? { selectedTitle.flatMap { id in project.titles.firstIndex { $0.id == id } } }

    /// Title at the playhead, preferring the selected one.
    var titleAtPlayhead: Int? {
        if let i = titleIndex, project.titles[i].isVisible(at: pos) { return i }
        return project.titles.indices.last { project.titles[$0].isVisible(at: pos) }
    }

    func addTitle() {
        guard !project.clips.isEmpty else {
            showToast(localized("Add a video first"))
            return
        }
        pause()
        pushUndo()
        let start = min(pos, max(0, total - 0.5))
        var style = TextTitle.defaultStyle
        // A new title goes a little lower than the last one so they do not cover each other.
        if let last = project.titles.last(where: { $0.end > start && $0.start < start + 3 }) {
            style.posPct = min(90, last.style.posPct + 12)
        }
        let t = TextTitle(text: localized("Title"), start: start, end: min(total, start + 3), style: style)
        project.titles.append(t)
        selectedTitle = t.id
        scheduleAutosave()
    }

    func updateTitle(undo: Bool = true, _ change: (inout TextTitle) -> Void) {
        guard let i = titleIndex else { return }
        var changed = project.titles[i]
        change(&changed)
        changed.style.hlMode = 0
        if changed.end - changed.start < 0.2 { changed.end = changed.start + 0.2 }
        guard changed != project.titles[i] else { return }
        if undo { pushUndo() }
        project.titles[i] = changed
        scheduleAutosave()
    }

    func deleteTitle() {
        guard let i = titleIndex else { return }
        pushUndo()
        project.titles.remove(at: i)
        selectedLayer = nil
        scheduleAutosave()
    }

    func duplicateTitle() {
        guard let i = titleIndex else { return }
        pushUndo()
        var copy = project.titles[i]
        copy.id = UUID()
        let len = copy.end - copy.start
        copy.start = min(project.titles[i].end, max(0, total - 0.2))
        copy.end = min(total, copy.start + len)
        project.titles.append(copy)
        selectedTitle = copy.id
        scheduleAutosave()
    }
}

// MARK: - Preview

/// Titles over the player, drawn from the same pictures and animation numbers as the export.
/// The selected title can be moved, resized and turned with gestures.
struct TitleOverlay: View {
    @ObservedObject var ed: Editor
    @ObservedObject private var clock: Clock
    let size: CGSize
    @Environment(\.displayScale) private var scale

    /// Values of the gesture in progress. The title is drawn from them and saved once, when every finger
    /// is lifted; saving on every step re-laid the whole editor and made the title jump.
    @State private var dragStart: (x: Double, y: Double)?
    @State private var livePos: (x: Double, y: Double)?
    /// Zoom under the fingers. Like in Instagram stories, two fingers zoom the laid-out text as a whole:
    /// line breaks stay, nothing is redrawn while the fingers move, and the sharp picture is drawn once
    /// on release. The font size (and so the line breaks) is set with the slider in the panel.
    @State private var zoomStart: Double?
    @State private var zoomMax: Double = 8
    @State private var liveZoom: Double?
    @State private var rotateStart: Double?
    @State private var liveAngle: Double?
    @State private var twoFingers = false
    /// True while any finger is on a title; it also turns false when the system cancels the touch, which
    /// does not call `onEnded`, so the gesture is always saved and cleared.
    @GestureState private var touching = false
    /// Moving stops for the rest of a touch once a second finger joined, so the title does not slide
    /// while it is being resized.
    @State private var lockedDrag: CGPoint?
    @State private var editedID: UUID?

    init(ed: Editor, size: CGSize) {
        _ed = ObservedObject(wrappedValue: ed)
        _clock = ObservedObject(wrappedValue: ed.clock)
        self.size = size
    }

    var body: some View {
        let t = clock.t
        ZStack {
            ForEach(ed.project.titles.filter { $0.isVisible(at: t) }) { title in
                titleView(title, at: t)
            }
        }
        .frame(width: size.width, height: size.height)
        .onChange(of: touching) { _, now in
            if !now { commit() }
        }
        .onReceive(ed.layerTouches) { touch in
            guard case .title(let id) = touch.layer, let title = ed.project.titles.first(where: { $0.id == id }) else { return }
            switch touch.phase {
            case .move(let d): move(title, by: d)
            case .pinch(let magnification, let degrees): resize(title, magnification, degrees)
            case .end: commit()
            }
        }
    }

    /// The title with the values of the gesture in progress.
    private func shown(_ title: TextTitle) -> TextTitle {
        guard title.id == editedID else { return title }
        var t = title
        if let p = livePos {
            t.style.posXPct = p.x
            t.style.posPct = p.y
        }
        if let z = liveZoom { t.style.scale = z }
        if let a = liveAngle { t.style.rotDeg = a }
        return t
    }

    @ViewBuilder
    private func titleView(_ original: TextTitle, at t: Double) -> some View {
        let canvas = CGSize(width: size.width * scale, height: size.height * scale)
        let title = shown(original)
        let editing = editedID == title.id
        if let r = TitleImages.render(drawn(title, editing: editing), canvas: canvas) {
            let look = TitleAnimation.look(title, at: t - title.start)
            let selected = ed.focus == nil ? ed.isOpen(.title(title.id)) || editing : ed.arranged == .title(title.id)
            let rest = editing && liveZoom != nil ? (liveZoom ?? 1) / max(0.01, zoomStart ?? 1) : 1
            Image(decorative: r.image, scale: scale)
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(selected ? Theme.accent : .clear, lineWidth: 1.5))
                .scaleEffect(look.scale * rest)
                .rotationEffect(.degrees(r.rotation))
                .opacity(look.alpha)
                .overlay(alignment: .top) {
                    if editing && twoFingers { sizeBadge(title).offset(y: -30) }
                }
                // A larger touch area, so small titles can be caught with two fingers.
                .padding(28)
                .contentShape(Rectangle())
                // Before its animation has shown it, a title must not catch the finger meant for a sticker under it.
                .allowsHitTesting(look.alpha > 0.05 || ed.isOpen(.title(title.id)) || editing)
                .gesture(drag(original).simultaneously(with: resize(original)).updating($touching) { _, state, _ in state = true })
                .onTapGesture {
                    ed.pause()
                    ed.selectOnVideo(.title(title.id))
                }
                .accessibilityElement()
                .accessibilityLabel(localized("Title: %@", title.text))
                .accessibilityHint(localized("Double tap to edit the title."))
                .position(x: r.center.x / scale, y: r.center.y / scale + CGFloat(look.dy) * size.height)
        }
    }

    /// The title as drawn: while zooming, at the zoom from before the gesture, enlarged on screen.
    private func drawn(_ title: TextTitle, editing: Bool) -> TextTitle {
        guard editing, let z = zoomStart else { return title }
        var t = title
        t.style.scale = z
        return t
    }

    /// The zoom and angle being set, shown above the title while two fingers are on it.
    private func sizeBadge(_ title: TextTitle) -> some View {
        let deg = title.style.rotDeg
        return Badge(text: localized("Scale %d%%", Int((title.style.scale * 100).rounded())) + (deg != 0 ? " · \(Int(deg))°" : ""))
    }

    /// Gestures only select the title: the panel opens on a tap. Opening it mid-drag would resize the preview
    /// under the finger and make the title jump.
    private func begin(_ title: TextTitle) {
        guard editedID != title.id else { return }
        ed.pause()
        ed.setMoving(true, .title(title.id))
        editedID = title.id
    }

    private func drag(_ title: TextTitle) -> some Gesture {
        // Global coordinates: the title moves with the finger, so its own coordinates would shift under it.
        DragGesture(minimumDistance: 4, coordinateSpace: .global)
            .onChanged { v in
                if twoFingers { lockedDrag = v.startLocation }
                guard lockedDrag != v.startLocation else { return }
                move(title, by: v.translation)
            }
    }

    private func move(_ title: TextTitle, by d: CGSize) {
        begin(title)
        if dragStart == nil { dragStart = (title.style.posXPct, title.style.posPct) }
        guard let s = dragStart else { return }
        livePos = (LiveTransform.position(from: s.x, moved: Double(d.width), length: Double(size.width)),
                   LiveTransform.position(from: s.y, moved: Double(d.height), length: Double(size.height)))
    }

    /// Pinch and turn as one gesture, so lifting the turn does not restart the resize (that was the jump).
    private func resize(_ title: TextTitle) -> some Gesture {
        pinchAndTurn { resize(title, $0, $1) } onEnded: {
            if twoFingers { commit() }
        }
    }

    private func resize(_ title: TextTitle, _ magnification: Double?, _ degrees: Double?) {
        begin(title)
        twoFingers = true
        if let magnification {
            if zoomStart == nil {
                let canvas = CGSize(width: size.width * scale, height: size.height * scale)
                zoomMax = SubtitleRenderer.maxScale(title.text, style: title.style, canvas: canvas)
                // The picture is drawn at most at the largest zoom, so the gesture starts from there.
                zoomStart = min(title.style.scale, zoomMax)
            }
            liveZoom = LiveTransform.zoom(from: zoomStart ?? 1, magnification: magnification, upTo: zoomMax)
        }
        if let degrees {
            if rotateStart == nil { rotateStart = title.style.rotDeg }
            liveAngle = LiveTransform.angle(from: rotateStart ?? title.style.rotDeg, turn: degrees)
        }
    }

    /// Saves what the gesture set, as one undo step, and clears the gesture.
    private func commit() {
        ed.setMoving(false)
        if let id = editedID, let old = ed.project.titles.first(where: { $0.id == id }) {
            let new = shown(old)
            if new.style != old.style {
                ed.updateTitle { $0.style = new.style }
            }
        }
        dragStart = nil
        livePos = nil
        zoomStart = nil
        liveZoom = nil
        rotateStart = nil
        liveAngle = nil
        twoFingers = false
        editedID = nil
    }
}

// MARK: - Panel

/// The selected title: its text first, right above the keyboard while typing, then its actions.
struct TitlePanel: View {
    @ObservedObject var ed: Editor
    @State private var text = ""
    @FocusState private var editing: Bool
    /// The undo step of this typing is already there.
    @State private var typed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let i = ed.titleIndex {
                let t = ed.project.titles[i]
                textField
                ObjectActions(kind: .title) { tile($0, t) }
                MText(localized("On the video from %@ to %@", TimeFmt.precise(t.start), TimeFmt.precise(t.end)), size: TextSize.secondary, color: Theme.text2)
                MText(localized("Drag the title on the video to move it, pinch to resize, turn with two fingers."), size: TextSize.secondary, color: Theme.text2)
            }
        }
        .onAppear(perform: sync)
        .onChange(of: ed.selectedTitle) { _, _ in sync() }
        // Undo changes the text while the field is open: without this the old text would be put back on closing it.
        .onChange(of: ed.titleIndex.map { ed.project.titles[$0].text }) { _, now in
            guard let now, now != text else { return }
            text = now
            typed = false
        }
        .onChange(of: editing) { _, now in
            if now {
                ed.pause()
                // The undo step comes with the first changed letter: opening the keyboard alone changes nothing.
                typed = false
            } else {
                commitText()
            }
        }
    }

    private func tile(_ action: ObjectAction, _ t: TextTitle) -> ContextAction {
        switch action {
        case .text: return action.tile { ed.open(.titleText) }
        case .duplicate: return action.tile { ed.duplicateTitle() }
        case .delete: return action.tile { ed.deleteTitle() }
        case .look: return action.tile { ed.open(.titleLook) }
        case .appear: return action.tile { ed.open(.titleAppear) }
        case .start:
            return action.tile {
                let p = ed.pos
                ed.updateTitle { if p < $0.end - 0.2 { $0.start = p } }
            }
        case .end:
            return action.tile {
                let p = ed.pos
                ed.updateTitle { if p > $0.start + 0.2 { $0.end = p } }
            }
        default:
            assertionFailure("\(action) does not belong to a title")
            return action.tile(isEnabled: false) {}
        }
    }

    private func sync() {
        guard let i = ed.titleIndex else { return }
        text = ed.project.titles[i].text
    }

    private func commitText() {
        guard let i = ed.titleIndex, ed.project.titles[i].text != text else { return }
        let value = text
        ed.updateTitle { $0.text = value }
    }

    /// Typing shows on the video at once; the whole edit is one undo step.
    private var textField: some View {
        TextField(localized("Title text"), text: $text, axis: .vertical)
            .focused($editing)
            .lineLimit(1...4)
            .fieldLook()
            .onSubmit { editing = false }
            .onChange(of: text) { _, v in
                guard editing, let i = ed.titleIndex, ed.project.titles[i].text != v else { return }
                ed.updateTitle(undo: !typed) { $0.text = v }
                typed = true
            }
            .accessibilityLabel(localized("Title text"))
    }
}

/// Font and size of the selected title.
struct TitleTextControls: View {
    @ObservedObject var ed: Editor

    var body: some View {
        if let i = ed.titleIndex {
            let t = ed.project.titles[i]
            VStack(alignment: .leading, spacing: 8) {
                ChipRow {
                    ForEach(Presets.fonts.indices, id: \.self) { k in
                        let f = Presets.fonts[k]
                        Chip(label: localized(f.0), selected: t.style.family == f.1) { ed.updateTitle { $0.style.family = f.1 } }
                    }
                }
                HStack(spacing: 8) {
                    Chip(label: localized("Bold"), selected: t.style.bold) { ed.updateTitle { $0.style.bold.toggle() } }
                    Chip(label: localized("Italic"), selected: t.style.italic) { ed.updateTitle { $0.style.italic.toggle() } }
                }
                // The slider ends where the text stops fitting the frame: further numbers would not change it.
                let largest = max(2.1, ed.largestSize(of: t))
                FineSliderRow(title: localized("Size"), range: 2...largest, step: 0.1, value: min(t.style.sizePct, largest),
                              onBegin: { ed.pushUndo() },
                              onChange: { v in ed.updateTitle(undo: false) { $0.style.sizePct = v } },
                              onStep: { v in ed.updateTitle { $0.style.sizePct = v } })
                // Scale enlarges the laid-out text without changing its line breaks, like two fingers on the video.
                FineSliderRow(title: localized("Scale"), range: 20...800, step: 1, value: t.style.scale * 100,
                              format: { TimeFmt.decimal($0, places: 0) + "%" },
                              onBegin: { ed.pushUndo() },
                              onChange: { v in ed.updateTitle(undo: false) { $0.style.scale = v / 100 } },
                              onStep: { v in ed.updateTitle { $0.style.scale = v / 100 } })
            }
        }
    }
}

/// Color, outline and background of the selected title.
struct TitleLookControls: View {
    @ObservedObject var ed: Editor
    @State private var box: Double = 0

    private static let colors: [UInt32] = [0xFFFFFFFF, 0xFF000000, 0xFFFFE600, 0xFFFF4D4D, 0xFF4DA3FF, 0xFF3DDC84, 0xFFE9449F, 0xFFFF8A1F]

    var body: some View {
        if let i = ed.titleIndex {
            let t = ed.project.titles[i]
            VStack(alignment: .leading, spacing: 8) {
                MText(localized("Text color"), size: TextSize.secondary, color: Theme.text2)
                colorRow(selected: t.style.textColor, label: localized("Text color")) { c in ed.updateTitle { $0.style.textColor = c } }
                Chip(label: localized("Outline"), selected: t.style.outline) { ed.updateTitle { $0.style.outline.toggle() } }
                SliderRow(title: localized("Background"), range: 0...100, step: 5, value: $box, format: { "\(Int($0))%" }) {
                    let v = box
                    ed.updateTitle { $0.style.boxOpacity = v }
                }
                .accessibilityLabel(localized("Title background"))
                if t.style.boxOpacity > 0 {
                    colorRow(selected: t.style.boxColor, label: localized("Background color")) { c in ed.updateTitle { $0.style.boxColor = c } }
                }
            }
            .onAppear { box = t.style.boxOpacity }
            .onChange(of: t.style.boxOpacity) { _, now in box = now }
        }
    }

    private func colorRow(selected: UInt32, label: String, _ pick: @escaping (UInt32) -> Void) -> some View {
        Swatches(colors: Self.colors, selected: selected, allowsCustom: false, onPick: pick).accessibilityElement(children: .contain).accessibilityLabel(label)
    }
}

/// How the selected title appears and leaves.
struct TitleAppearanceControls: View {
    @ObservedObject var ed: Editor
    @State private var length: Double = 0.4

    var body: some View {
        if let i = ed.titleIndex {
            let t = ed.project.titles[i]
            VStack(alignment: .leading, spacing: 8) {
                FlowLayout(spacing: 8) {
                    ForEach(TitleAnimation.names.indices, id: \.self) { k in
                        Chip(label: localized(TitleAnimation.names[k]), selected: t.anim == k) { ed.updateTitle { $0.anim = k } }
                    }
                }
                if t.anim != 0 {
                    SliderRow(title: localized("Animation length"), range: 0.1...2, step: 0.1, value: $length,
                              format: { localized("%@ s", TimeFmt.decimal($0)) }) {
                        let v = length
                        ed.updateTitle { $0.animDuration = v }
                    }
                    .accessibilityLabel(localized("Animation length"))
                }
            }
            .onAppear { length = t.animDuration }
            .onChange(of: t.animDuration) { _, now in length = now }
        }
    }
}
