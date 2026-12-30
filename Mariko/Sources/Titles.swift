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
    /// The text with its look as it was written. Nil in titles of older versions, which are broken into lines by the width of the frame
    /// until they are edited.
    var rich: RichText?
    /// Motion by keys, times from the start of the title.
    var keys: [MotionKey] = []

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
        rich = try c.decodeIfPresent(RichText.self, forKey: .rich)
        keys = try c.decodeIfPresent([MotionKey].self, forKey: .keys) ?? []
    }

    init(_ rich: RichText, start: Double, end: Double, style: StyleSettings = TextTitle.defaultStyle) {
        self.init(text: rich.text, start: start, end: end, style: style)
        self.rich = rich
    }

    /// Puts another text in.
    mutating func write(_ text: RichText) {
        rich = text
        self.text = text.text
        if let color = text.color { style.textColor = color }
    }

    /// The color of the whole text; nil when it has several.
    var color: UInt32? { rich == nil ? style.textColor : rich?.color }

    mutating func setColor(_ color: UInt32) {
        style.textColor = color
        rich = rich?.colored(color)
    }

    /// Changes the zoom, and that of every key by as much.
    mutating func setScale(_ scale: Double) {
        let k = scale / max(0.01, style.scale)
        style.scale = scale
        for i in keys.indices { keys[i].scale *= k }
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

extension TextTitle {
    /// Place, zoom, turn and opacity at `t` seconds after the start.
    func motionState(at t: Double) -> MotionState {
        Motion.state(of: keys, at: t, fallback: MotionState(cx: style.posXPct / 100, cy: style.posPct / 100, scale: style.scale, rot: style.rotDeg, alpha: 1))
    }

    /// Puts the title as `state` says; with keys, one is written at `t`.
    mutating func place(_ state: MotionState, at t: Double) {
        style.posXPct = state.cx * 100
        style.posPct = state.cy * 100
        style.scale = state.scale
        style.rotDeg = state.rot
        if !keys.isEmpty { keys = Motion.setting(state, at: t, in: keys, length: end - start) }
    }

    /// Moves the beginning; the keys stay at their moments of the video.
    mutating func moveStart(to time: Double) {
        for i in keys.indices { keys[i].t -= time - start }
        start = time
    }

    func hasKey(near t: Double) -> Bool { keys.contains { abs($0.t - t) < 0.1 } }

    /// The largest zoom on a frame of `canvas` pixels.
    func maxScale(canvas: CGSize) -> Double { rich?.maxScale(canvas: canvas) ?? SubtitleRenderer.maxScale(text, style: style, canvas: canvas) }

    /// The largest zoom fingers and the slider give; a title that is larger already keeps its size.
    func usefulScale(canvas: CGSize) -> Double {
        let largest = maxScale(canvas: canvas)
        return max(rich?.usefulScale(canvas: canvas) ?? largest, min(largest, style.scale))
    }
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
    /// Large texts take tens of megabytes each.
    static let memoryLimit = 96 << 20

    private struct State {
        var items: [String: SubtitleRenderer.Result] = [:]
        var order: [String] = []

        var memory: Int { items.values.reduce(0) { $0 + $1.image.bytesPerRow * $1.image.height } }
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
        // The whole data, never its `hashValue`: that of `Data` looks only at the first 80 bytes, and the zoom stands after them. Titles
        // of 125 % and 137 % had one key, and the text was shown in the size of another one until the number got a digit more or less.
        let rich = title.rich.flatMap { try? keyEncoder.encode($0) } ?? Data()
        return "\(Int(canvas.width))x\(Int(canvas.height))|\(String(decoding: data, as: UTF8.self))|\(String(decoding: rich, as: UTF8.self))|\(title.text)"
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
        let drawn = title.rich.map { $0.render(style: title.style, canvas: canvas) }
            ?? SubtitleRenderer.render(title.text, style: title.style, canvas: canvas, active: -1)
        guard let r = drawn else { return nil }
        if let k {
            state.withLockUnchecked { s in
                s.items[k] = r
                s.order.removeAll { $0 == k }
                s.order.append(k)
                while s.order.count > capacity || s.order.count > 1 && s.memory > memoryLimit { s.items.removeValue(forKey: s.order.removeFirst()) }
            }
        }
        return placed(r, title, canvas)
    }

    /// A title at a moment of its motion: its picture and how it lies on the frame.
    struct Posed {
        let image: CGImage
        /// The size of the picture in pixels, before `factor`.
        let size: CGSize
        let center: CGPoint
        let rotation: Double
        /// The picture is drawn once for all sizes of a motion and enlarged or made smaller by this.
        let factor: Double
        let alpha: Double
    }

    /// - Parameters:
    ///   - pose: Where the title is, if not where its motion puts it `t` seconds after its start.
    ///   - drawnScale: The zoom of the picture to use, so that it is not drawn again while fingers change the zoom.
    static func posed(_ title: TextTitle, at t: Double, canvas: CGSize, pose: MotionState? = nil, drawnScale: Double? = nil) -> Posed? {
        let s = pose ?? title.motionState(at: t)
        var drawn = title
        drawn.style.scale = drawnScale ?? title.keys.map(\.scale).max() ?? title.style.scale
        guard let r = render(drawn, canvas: canvas) else { return nil }
        // The picture can be smaller than asked for, see `maxScale`; for the usual case there is nothing to measure.
        var factor = 1.0
        if s.scale != drawn.style.scale {
            let cap = title.maxScale(canvas: canvas)
            factor = min(s.scale, cap) / max(0.01, min(drawn.style.scale, cap))
        }
        return Posed(image: r.image, size: r.size, center: CGPoint(x: canvas.width * CGFloat(s.cx), y: canvas.height * CGFloat(s.cy)),
                     rotation: s.rot, factor: factor, alpha: max(0, min(1, s.alpha)))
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
            guard let r = TitleImages.posed(title, at: t - title.start, canvas: size) else { continue }
            let look = TitleAnimation.look(title, at: t - title.start), alpha = look.alpha * r.alpha
            guard alpha > 0.001 else { continue }
            var img = CIImage(cgImage: r.image)
            // Core Image origin is bottom-left; rotation is clockwise on screen.
            let cy = size.height - r.center.y - CGFloat(look.dy) * size.height
            img = img.transformed(by: CGAffineTransform(translationX: -r.size.width / 2, y: -r.size.height / 2)
                .concatenating(CGAffineTransform(scaleX: look.scale * r.factor, y: look.scale * r.factor))
                .concatenating(CGAffineTransform(rotationAngle: -r.rotation * .pi / 180))
                .concatenating(CGAffineTransform(translationX: r.center.x, y: cy)))
            if alpha < 0.999 {
                img = img.applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: CGFloat(alpha))])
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

    /// How a title looks at the playhead. A paused selected title is shown whole: at its first and last moments its appearance would
    /// hide it, and a new title would not be seen at all.
    func look(of title: TextTitle, at t: Double) -> TitleAnimation.Look {
        let isChosen = focus == nil ? isOpen(.title(title.id)) : arranged == .title(title.id)
        return isChosen && !playing ? TitleAnimation.Look() : TitleAnimation.look(title, at: t - title.start)
    }

    /// Puts a new title at the playhead and selects it.
    func addTitle(_ text: RichText = RichText(localized("Title"))) {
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
        if let color = text.color { style.textColor = color }
        style.scale = text.fittingScale(canvas: fitCanvas)
        let t = TextTitle(text, start: start, end: min(total, start + 3), style: style)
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

    /// The title under the fingers. It is drawn from `live` and saved once, when every finger is lifted; saving on every step re-laid the
    /// whole editor and made the title jump. Two fingers zoom the text as a whole: nothing is laid out or drawn again while they move.
    @State private var editedID: UUID?
    @State private var taken: MotionState?
    @State private var live: MotionState?
    @State private var way = FingerWay()
    @State private var maxZoom: Double = 8
    @State private var twoFingers = false
    /// True while any finger is on a title; it also turns false when the system cancels the touch, which
    /// does not call `onEnded`, so the gesture is always saved and cleared.
    @GestureState private var touching = false
    /// Moving stops for the rest of a touch once a second finger joined, so the title does not slide
    /// while it is being resized.
    @State private var lockedDrag: CGPoint?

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
            if !now, ed.pinched == nil { commit() }
        }
        .onReceive(ed.layerTouches) { touch in
            guard case .title(let id) = touch.layer, let title = ed.project.titles.first(where: { $0.id == id }) else { return }
            switch touch.phase {
            case .move(let d): move(title, by: d)
            case .pinch(let magnification, let degrees): resize(title, magnification, degrees)
            case .zoom(let scale): zoom(title, to: scale)
            case .end: commit()
            }
        }
    }

    @ViewBuilder
    private func titleView(_ title: TextTitle, at t: Double) -> some View {
        let canvas = CGSize(width: size.width * scale, height: size.height * scale)
        let editing = editedID == title.id
        // While fingers are on it: the picture from before, stretched on the screen; with keys there is one picture for all sizes.
        if let r = TitleImages.posed(title, at: t - title.start, canvas: canvas, pose: editing ? live : nil,
                                     drawnScale: editing && title.keys.isEmpty ? drawnZoom : nil) {
            let look = editing ? TitleAnimation.Look() : ed.look(of: title, at: t)
            let selected = ed.focus == nil ? ed.isOpen(.title(title.id)) || editing : ed.arranged == .title(title.id)
            // A motion can hide the title too; the selected one stays in sight while it is edited.
            let alpha = look.alpha * (selected && !ed.playing ? max(0.35, r.alpha) : r.alpha)
            Image(decorative: r.image, scale: scale)
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(selected ? Theme.accent : .clear, lineWidth: 1.5 / max(0.2, r.factor)))
                .scaleEffect(look.scale * r.factor)
                .rotationEffect(.degrees(r.rotation))
                .opacity(alpha)
                .overlay {
                    if editing && twoFingers, let live {
                        Badge(text: badge(live)).offset(y: -(r.size.height * r.factor / scale / 2 + 18))
                    }
                }
                // The size follows the fingers at once, whatever else is being animated on the screen.
                .transaction { if editing { $0.animation = nil } }
                // A larger touch area, so small titles can be caught with two fingers.
                .padding(28)
                .contentShape(Rectangle())
                // Before its animation has shown it, a title must not catch the finger meant for a sticker under it.
                .allowsHitTesting(alpha > 0.05 || ed.isOpen(.title(title.id)) || editing)
                .gesture(drag(title).updating($touching) { _, state, _ in state = true })
                .onTapGesture {
                    ed.pause()
                    // The selected title is opened for writing by one more tap.
                    if ed.focus == nil && ed.isOpen(.title(title.id)) { ed.editTitle() } else { ed.selectOnVideo(.title(title.id)) }
                }
                .accessibilityElement()
                .accessibilityLabel(localized("Title: %@", title.text))
                .accessibilityHint(localized("Double tap to edit the title."))
                .position(x: r.center.x / scale, y: r.center.y / scale + CGFloat(look.dy) * size.height)
        }
    }

    /// The zoom and angle being set, shown above the title while two fingers are on it.
    private func badge(_ s: MotionState) -> String {
        localized("Scale %d%%", Int((s.scale * 100).rounded())) + (s.rot != 0 ? " · \(Int(s.rot))°" : "")
    }

    /// Gestures only select the title: the panel opens on a tap. Opening it mid-drag would resize the preview
    /// under the finger and make the title jump.
    private func begin(_ title: TextTitle, byHand: Bool = true) {
        guard editedID != title.id || taken == nil else { return }
        ed.pause()
        if byHand { ed.setMoving(true, .title(title.id)) }
        editedID = title.id
        let canvas = CGSize(width: size.width * scale, height: size.height * scale)
        maxZoom = title.usefulScale(canvas: canvas)
        var state = title.motionState(at: ed.pos - title.start)
        // The picture is drawn at most at the largest zoom, so the gesture starts from there.
        state.scale = min(state.scale, title.maxScale(canvas: canvas))
        maxZoom = max(maxZoom, state.scale)
        taken = state
        live = state
        way = FingerWay()
    }

    private func drag(_ title: TextTitle) -> some Gesture {
        // Global coordinates: the title moves with the finger, so its own coordinates would shift under it.
        DragGesture(minimumDistance: 4, coordinateSpace: .global)
            .onChanged { v in
                if ed.pinched != nil { lockedDrag = v.startLocation }
                guard lockedDrag != v.startLocation else { return }
                move(title, by: v.translation)
            }
    }

    private func move(_ title: TextTitle, by translation: CGSize) {
        begin(title)
        guard let taken else { return }
        let d = way.moved(translation)
        live?.cx = LiveTransform.position(from: taken.cx * 100, moved: Double(d.width), length: Double(size.width)) / 100
        live?.cy = LiveTransform.position(from: taken.cy * 100, moved: Double(d.height), length: Double(size.height)) / 100
    }

    /// The zoom of the picture that is stretched while the title is being changed.
    private var drawnZoom: Double? {
        guard let taken, let live else { return nil }
        return min(maxZoom, LiveTransform.drawnZoom(from: taken.scale, now: live.scale))
    }

    /// The slider is held: the title is drawn from `live`, as under fingers, and saved when the slider is let go.
    private func zoom(_ title: TextTitle, to scale: Double) {
        begin(title, byHand: false)
        live?.scale = min(maxZoom, scale)
    }

    private func resize(_ title: TextTitle, _ magnification: Double?, _ degrees: Double?) {
        begin(title)
        twoFingers = true
        guard let taken else { return }
        if let magnification { live?.scale = LiveTransform.zoom(from: taken.scale, magnification: way.magnified(magnification), upTo: maxZoom) }
        if let degrees { live?.rot = LiveTransform.angle(from: taken.rot, turn: way.turned(degrees)) }
    }

    /// Saves what the gesture set, as one undo step, and clears the gesture.
    private func commit() {
        ed.setMoving(false)
        if let id = editedID, let live, live != taken, let i = ed.project.titles.firstIndex(where: { $0.id == id }) {
            var title = ed.project.titles[i]
            title.place(live, at: ed.pos - title.start)
            if title != ed.project.titles[i] {
                ed.pushUndo()
                ed.project.titles[i] = title
                ed.scheduleAutosave()
            }
        }
        taken = nil
        live = nil
        twoFingers = false
        editedID = nil
    }
}

// MARK: - Panel

/// The selected title with its actions. Its text is written in a window of its own, see `TitleEditorWindow`.
struct TitlePanel: View {
    @ObservedObject var ed: Editor

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let i = ed.titleIndex {
                let t = ed.project.titles[i]
                ObjectActions(kind: .title) { tile($0, t) }
                MText(localized("On the video from %@ to %@", TimeFmt.precise(t.start), TimeFmt.precise(t.end)), size: TextSize.secondary, color: Theme.text2)
                MText(localized("Drag the title on the video to move it, pinch to resize, turn with two fingers."), size: TextSize.secondary, color: Theme.text2)
            }
        }
    }

    private func tile(_ action: ObjectAction, _ t: TextTitle) -> ContextAction {
        switch action {
        case .text: return action.tile { ed.editTitle() }
        case .motion: return action.tile(isOn: !t.keys.isEmpty) { ed.open(.titleMotion) }
        case .duplicate: return action.tile { ed.duplicateTitle() }
        case .delete: return action.tile { ed.deleteTitle() }
        case .look: return action.tile { ed.open(.titleLook) }
        case .appear: return action.tile { ed.open(.titleAppear) }
        case .start:
            return action.tile {
                let p = ed.pos
                ed.updateTitle { if p < $0.end - 0.2 { $0.moveStart(to: p) } }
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
}

/// Zoom, color, outline and background of the selected title.
struct TitleLookControls: View {
    @ObservedObject var ed: Editor
    @State private var box: Double = 0

    static let colors: [UInt32] = [0xFFFFFFFF, 0xFF000000, 0xFFFFE600, 0xFFFF4D4D, 0xFF4DA3FF, 0xFF3DDC84, 0xFFE9449F, 0xFFFF8A1F]

    var body: some View {
        if let i = ed.titleIndex {
            let t = ed.project.titles[i]
            VStack(alignment: .leading, spacing: 8) {
                // Enlarges the text as a whole, like two fingers on the video. The slider ends where the text does not get larger.
                let largest = max(0.3, t.usefulScale(canvas: ed.fitCanvas)), state = t.motionState(at: ed.pos - t.start)
                FineSliderRow(title: localized("Scale"), range: 20...(largest * 100), step: 1, value: min(state.scale, largest) * 100,
                              format: { TimeFmt.decimal($0, places: 0) + "%" }, isGeometric: true,
                              onChange: { ed.zoom(.title(t.id), to: $0 / 100) },
                              onStep: { setScale($0) },
                              onEnd: { ed.endZoom(.title(t.id)) })
                MText(localized("Text color"), size: TextSize.secondary, color: Theme.text2)
                colorRow(selected: t.color, label: localized("Text color")) { c in ed.updateTitle { $0.setColor(c) } }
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

    private func setScale(_ percent: Double) {
        ed.updateTitle { t in
            let at = ed.pos - t.start
            var state = t.motionState(at: at)
            state.scale = percent / 100
            t.place(state, at: at)
        }
    }

    private func colorRow(selected: UInt32?, label: String, _ pick: @escaping (UInt32) -> Void) -> some View {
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

/// Motion of the selected title by keys.
struct TitleMotionControls: View {
    @ObservedObject var ed: Editor

    var body: some View {
        if let i = ed.titleIndex {
            let title = ed.project.titles[i], t = ed.pos - title.start
            VStack(alignment: .leading, spacing: 8) {
                MotionKeyTiles(hasKey: title.hasKey(near: t), hasMotion: !title.keys.isEmpty) {
                    guard title.isVisible(at: ed.pos) else {
                        ed.showToast(localized("Put the playhead where the text is visible"))
                        return
                    }
                    ed.updateTitle { $0.keys = Motion.setting($0.motionState(at: t), at: t, in: $0.keys, length: $0.end - $0.start) }
                } onRemove: {
                    ed.updateTitle { title in
                        // The last key leaves the title where it was.
                        let state = title.motionState(at: t)
                        title.keys.removeAll { abs($0.t - t) < 0.1 }
                        if title.keys.isEmpty { title.place(state, at: t) }
                    }
                } onClear: {
                    ed.updateTitle { title in
                        let state = title.motionState(at: t)
                        title.keys = []
                        title.place(state, at: t)
                    }
                }
                MText(title.keys.isEmpty
                      ? localized("Set a key, move further in time and move the text: it travels between the keys by itself.")
                      : localized("Keys: %d. Move, resize or turn the text at any moment: a key is created by itself.", title.keys.count),
                      size: TextSize.caption, color: Theme.text2)
                SectionLabel(text: localized("Ready-made motions"))
                MotionPresetTiles { kind in
                    ed.updateTitle { $0.keys = Motion.preset(kind, for: $0.motionState(at: max(0, t)), length: max(0.4, $0.end - $0.start)) }
                }
            }
        }
    }
}
