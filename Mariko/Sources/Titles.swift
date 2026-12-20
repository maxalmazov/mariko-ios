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
        if undo { pushUndo() }
        change(&project.titles[i])
        project.titles[i].style.hlMode = 0
        if project.titles[i].end - project.titles[i].start < 0.2 { project.titles[i].end = project.titles[i].start + 0.2 }
        scheduleAutosave()
    }

    func deleteTitle() {
        guard let i = titleIndex else { return }
        pushUndo()
        project.titles.remove(at: i)
        selectedTitle = nil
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
    @State private var pinchStart: Double?
    /// The largest size at which the title fits the frame, found when the pinch starts.
    @State private var pinchMax: Double = 30
    @State private var liveSize: Double?
    @State private var rotateStart: Double?
    @State private var liveAngle: Double?
    @State private var twoFingers = false
    /// The latest sharp picture drawn in the background while the size changes, and its size. Drawing text
    /// takes longer than a frame, so during a pinch the last picture is scaled on screen and the sharp one
    /// replaces it when ready; drawing on every step dropped frames and made the title jump and flicker.
    @State private var sharp: (size: Double, picture: SubtitleRenderer.Result)?
    @State private var drawing = false
    /// True while any finger is on a title; it also turns false when the system cancels the touch, which
    /// does not call `onEnded`, so the gesture is always saved and cleared.
    @GestureState private var touching = false
    /// Moving stops for the rest of a touch once a second finger joined, so the title does not slide
    /// while it is being resized.
    @State private var dragLocked = false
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
    }

    /// The title with the values of the gesture in progress.
    private func shown(_ title: TextTitle) -> TextTitle {
        guard title.id == editedID else { return title }
        var t = title
        if let p = livePos {
            t.style.posXPct = p.x
            t.style.posPct = p.y
        }
        if let s = liveSize { t.style.sizePct = LiveTransform.rounded(s) }
        if let a = liveAngle { t.style.rotDeg = a }
        return t
    }

    @ViewBuilder
    private func titleView(_ original: TextTitle, at t: Double) -> some View {
        let canvas = CGSize(width: size.width * scale, height: size.height * scale)
        let title = shown(original)
        let editing = editedID == title.id
        let picture = self.picture(original, shown: title, canvas: canvas, resizing: editing && liveSize != nil)
        if let picture {
            let r = picture.0
            let drawnSize = picture.1
            let look = TitleAnimation.look(title, at: t - title.start)
            let selected = ed.selectedTitle == title.id && (ed.panel == .titles || editing)
            let rest = editing ? liveSize.map { $0 / drawnSize } ?? 1 : 1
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
                .gesture(drag(original).simultaneously(with: resize(original)).updating($touching) { _, state, _ in state = true })
                .onTapGesture {
                    ed.pause()
                    ed.selectedTitle = title.id
                    ed.panel = .titles
                }
                .accessibilityElement()
                .accessibilityLabel(localized("Title: %@", title.text))
                .accessibilityHint(localized("Double tap to edit the title."))
                .position(x: r.center.x / scale, y: r.center.y / scale + CGFloat(look.dy) * size.height)
        }
    }

    /// The picture to show and the size it was drawn at. While resizing it is the sharp picture of the size
    /// under the fingers if it is ready, otherwise the latest one (scaled on screen) and never drawn here.
    private func picture(_ original: TextTitle, shown title: TextTitle, canvas: CGSize,
                         resizing: Bool) -> (SubtitleRenderer.Result, Double)? {
        guard resizing else {
            return TitleImages.render(title, canvas: canvas).map { ($0, title.style.sizePct) }
        }
        if let r = TitleImages.cached(title, canvas: canvas) { return (r, title.style.sizePct) }
        if let s = sharp { return (TitleImages.placed(s.picture, title, canvas), s.size) }
        var start = title
        start.style.sizePct = original.style.sizePct
        return TitleImages.render(start, canvas: canvas).map { ($0, pinchStart ?? original.style.sizePct) }
    }

    /// Draws the picture of the size under the fingers in the background, one at a time, until it catches up.
    private func drawSharp(_ original: TextTitle) {
        guard !drawing, let live = liveSize else { return }
        var t = original
        t.style.sizePct = LiveTransform.rounded(live)
        let canvas = CGSize(width: size.width * scale, height: size.height * scale)
        if let s = sharp, s.size == t.style.sizePct { return }
        if let r = TitleImages.cached(t, canvas: canvas) {
            sharp = (t.style.sizePct, r)
            return
        }
        drawing = true
        Task.detached(priority: .userInitiated) {
            let r = TitleImages.render(t, canvas: canvas)
            await MainActor.run {
                drawing = false
                guard liveSize != nil else { return }
                if let r { sharp = (t.style.sizePct, r) }
                drawSharp(original)
            }
        }
    }

    /// The size and angle being set, shown above the title while two fingers are on it.
    private func sizeBadge(_ title: TextTitle) -> some View {
        let deg = title.style.rotDeg
        return Text(verbatim: localized("Size %@", String(format: "%.1f", title.style.sizePct)) + (deg != 0 ? " · \(Int(deg))°" : ""))
            .font(AppFont.semibold(12))
            .foregroundStyle(Theme.onAccent)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(Theme.accent))
            .fixedSize()
    }

    /// Gestures only select the title: the panel opens on a tap. Opening it mid-drag would resize the preview
    /// under the finger and make the title jump.
    private func begin(_ title: TextTitle) {
        guard editedID != title.id else { return }
        ed.pause()
        if ed.selectedTitle != title.id { ed.selectedTitle = title.id }
        editedID = title.id
    }

    private func drag(_ title: TextTitle) -> some Gesture {
        // Global coordinates: the title moves with the finger, so its own coordinates would shift under it.
        DragGesture(minimumDistance: 4, coordinateSpace: .global)
            .onChanged { v in
                if twoFingers { dragLocked = true }
                guard !dragLocked else { return }
                begin(title)
                if dragStart == nil { dragStart = (title.style.posXPct, title.style.posPct) }
                guard let s = dragStart else { return }
                livePos = (LiveTransform.position(from: s.x, moved: Double(v.translation.width), length: Double(size.width)),
                           LiveTransform.position(from: s.y, moved: Double(v.translation.height), length: Double(size.height)))
            }
    }

    /// Pinch and turn as one gesture, so lifting the turn does not restart the resize (that was the jump).
    private func resize(_ title: TextTitle) -> some Gesture {
        MagnifyGesture().simultaneously(with: RotateGesture())
            .onChanged { v in
                begin(title)
                twoFingers = true
                if let m = v.first?.magnification {
                    if pinchStart == nil {
                        pinchMax = ed.largestSize(of: title)
                        pinchStart = min(title.style.sizePct, pinchMax)
                    }
                    liveSize = LiveTransform.size(from: pinchStart ?? title.style.sizePct, magnification: Double(m), in: 2...pinchMax)
                    drawSharp(title)
                }
                if let r = v.second?.rotation {
                    if rotateStart == nil { rotateStart = title.style.rotDeg }
                    liveAngle = LiveTransform.angle(from: rotateStart ?? title.style.rotDeg, turn: r.degrees)
                }
            }
            .onEnded { _ in twoFingers = false }
    }

    /// Saves what the gesture set, as one undo step, and clears the gesture.
    private func commit() {
        if let id = editedID, let old = ed.project.titles.first(where: { $0.id == id }) {
            let new = shown(old)
            if new.style != old.style {
                ed.updateTitle { $0.style = new.style }
            }
        }
        dragStart = nil
        livePos = nil
        pinchStart = nil
        liveSize = nil
        rotateStart = nil
        liveAngle = nil
        sharp = nil
        dragLocked = false
        twoFingers = false
        editedID = nil
    }
}

// MARK: - Panel

struct TitlesPanel: View {
    @ObservedObject var ed: Editor
    @State private var text = ""
    @State private var box: Double = 0
    @State private var animLength: Double = 0.4
    @FocusState private var editing: Bool

    private static let colors: [UInt32] = [0xFFFFFFFF, 0xFF000000, 0xFFFFE600, 0xFFFF4D4D, 0xFF4DA3FF, 0xFF3DDC84, 0xFFE9449F, 0xFFFF8A1F]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let i = ed.titleIndex {
                // The text field comes first, so it is right above the keyboard while typing.
                textField
                ContextBar(title: ed.project.titles[i].text, actions: [
                    ContextAction(id: "start", icon: "ic_back", label: localized("Start here")) {
                        let p = ed.pos
                        ed.updateTitle { if p < $0.end - 0.2 { $0.start = p } }
                    },
                    ContextAction(id: "end", icon: "ic_forward", label: localized("End here")) {
                        let p = ed.pos
                        ed.updateTitle { if p > $0.start + 0.2 { $0.end = p } }
                    },
                    ContextAction(id: "duplicate", icon: "ic_overlay", label: localized("Duplicate")) { ed.duplicateTitle() },
                    ContextAction(id: "delete", icon: "ic_delete", label: localized("Delete"), danger: true) { ed.deleteTitle() },
                ])
                settings(ed.project.titles[i])
            } else {
                MText(localized("Text titles are separate from subtitles: put any text anywhere for any time."), size: 13, color: Theme.text2)
            }
            HStack(spacing: 8) {
                ActionChip(icon: "ic_add", label: localized("Add title")) { ed.addTitle() }
                    .accessibilityLabel(localized("Add a text title at the playhead"))
            }
        }
        .onAppear(perform: sync)
        .onChange(of: ed.selectedTitle) { _, _ in sync() }
        .onChange(of: editing) { _, now in
            if now {
                ed.pause()
                ed.pushUndo()
            } else {
                commitText()
            }
        }
    }

    private func sync() {
        guard let i = ed.titleIndex else { return }
        let t = ed.project.titles[i]
        text = t.text
        box = t.style.boxOpacity
        animLength = t.animDuration
    }

    private func commitText() {
        guard let i = ed.titleIndex, ed.project.titles[i].text != text else { return }
        let value = text
        ed.updateTitle { $0.text = value }
    }

    @ViewBuilder
    /// Typing shows on the video at once; the whole edit is one undo step.
    private var textField: some View {
        TextField(localized("Title text"), text: $text, axis: .vertical)
            .focused($editing)
            .lineLimit(1...4)
            .font(AppFont.regular(16))
            .foregroundStyle(Theme.text)
            .padding(12)
            .background(RoundedRectangle(cornerRadius: Metrics.radiusSmall + 2).fill(Theme.surface2))
            .onSubmit { editing = false }
            .onChange(of: text) { _, v in
                guard editing, let i = ed.titleIndex, ed.project.titles[i].text != v else { return }
                ed.updateTitle(undo: false) { $0.text = v }
            }
            .accessibilityLabel(localized("Title text"))
    }

    @ViewBuilder
    private func settings(_ t: TextTitle) -> some View {
        MText(TimeFmt.clock(t.start) + " – " + TimeFmt.clock(t.end), size: 12, color: Theme.text2)
        MText(localized("Font"), size: 13, color: Theme.text2)
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Presets.fonts.indices, id: \.self) { k in
                    let f = Presets.fonts[k]
                    Chip(label: localized(f.0), selected: t.style.family == f.1) { ed.updateTitle { $0.style.family = f.1 } }
                }
            }
        }
        // The slider ends where the text stops fitting the frame: further numbers would not change it.
        let largest = max(2.1, ed.largestSize(of: t))
        FineSliderRow(title: localized("Size"), range: 2...largest, step: 0.1, value: min(t.style.sizePct, largest),
                      onBegin: { ed.pushUndo() },
                      onChange: { v in ed.updateTitle(undo: false) { $0.style.sizePct = v } },
                      onStep: { v in ed.updateTitle { $0.style.sizePct = v } })
        MText(localized("Color"), size: 13, color: Theme.text2)
        colorRow(selected: t.style.textColor, label: localized("Text color")) { c in ed.updateTitle { $0.style.textColor = c } }
        HStack(spacing: 8) {
            Chip(label: localized("Outline"), selected: t.style.outline) { ed.updateTitle { $0.style.outline.toggle() } }
            Chip(label: localized("Bold"), selected: t.style.bold) { ed.updateTitle { $0.style.bold.toggle() } }
            Chip(label: localized("Italic"), selected: t.style.italic) { ed.updateTitle { $0.style.italic.toggle() } }
        }
        SliderRow(title: localized("Background"), range: 0...100, step: 5, value: $box, format: { "\(Int($0))%" }) {
            let v = box
            ed.updateTitle { $0.style.boxOpacity = v }
        }
        .accessibilityLabel(localized("Title background"))
        if t.style.boxOpacity > 0 {
            colorRow(selected: t.style.boxColor, label: localized("Background color")) { c in ed.updateTitle { $0.style.boxColor = c } }
        }
        MText(localized("Animation"), size: 13, color: Theme.text2)
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(TitleAnimation.names.indices, id: \.self) { k in
                    Chip(label: localized(TitleAnimation.names[k]), selected: t.anim == k) { ed.updateTitle { $0.anim = k } }
                }
            }
        }
        if t.anim != 0 {
            SliderRow(title: localized("Animation length"), range: 0.1...2, step: 0.1, value: $animLength,
                      format: { localized("%@ s", String(format: "%.1f", $0)) }) {
                let v = animLength
                ed.updateTitle { $0.animDuration = v }
            }
            .accessibilityLabel(localized("Animation length"))
        }
        MText(localized("Drag the title on the video to move it, pinch to resize, turn with two fingers."), size: 12, color: Theme.text2)
    }

    private func colorRow(selected: UInt32, label: String, _ pick: @escaping (UInt32) -> Void) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(Self.colors, id: \.self) { c in
                    Button { pick(c) } label: {
                        Circle()
                            .fill(Color(argb: c))
                            .frame(width: 30, height: 30)
                            .overlay(Circle().stroke(selected == c ? Theme.accent : Theme.text2.opacity(0.4), lineWidth: selected == c ? 3 : 1))
                    }
                    .accessibilityLabel(label + " " + String(format: "#%06X", c & 0xFFFFFF))
                }
            }
            .padding(.vertical, 2)
        }
    }
}
