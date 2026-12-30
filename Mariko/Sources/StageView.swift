import AVFoundation
import SwiftUI
import UIKit

/// AVPlayerLayer host.
struct PlayerLayerView: UIViewRepresentable {
    let player: AVPlayer

    final class Host: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        /// `layerClass` makes this layer an AVPlayerLayer, so the cast cannot fail.
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }

    func makeUIView(context: Context) -> Host {
        let v = Host()
        v.backgroundColor = .black
        v.playerLayer.videoGravity = .resizeAspect
        v.playerLayer.player = player
        return v
    }

    func updateUIView(_ uiView: Host, context: Context) {
        if uiView.playerLayer.player !== player { uiView.playerLayer.player = player }
    }
}

/// A drawn text on the preview, stretched to the frame it is given.
///
/// An `Image` of SwiftUI goes on showing the picture from before when it gets one of another size, until something else changes on the
/// screen: a text that was being resized stood still and then leapt. Here the picture is handed to the screen directly.
struct DrawnPicture: UIViewRepresentable {
    let image: CGImage

    func makeUIView(context: Context) -> UIView {
        let v = UIView()
        v.isUserInteractionEnabled = false
        v.backgroundColor = .clear
        v.layer.contentsGravity = .resize
        v.layer.contents = image
        return v
    }

    func updateUIView(_ view: UIView, context: Context) { view.layer.contents = image }

    /// Any size: the frame around it says how large the text is.
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIView, context: Context) -> CGSize? { proposal.replacingUnspecifiedDimensions() }
}

/// Preview: the video in the output frame plus the live subtitle that can be dragged,
/// pinched (size) and rotated, like in stories.
struct StageView: View {
    @ObservedObject var ed: Editor
    let onPickVideo: () -> Void
    @Environment(\.displayScale) private var scale

    var body: some View {
        GeometryReader { geo in
            let aspect = ed.canvasAspect
            let avail = geo.size
            let fit = avail.width / max(1, avail.height) > aspect
                ? CGSize(width: avail.height * aspect, height: avail.height)
                : CGSize(width: avail.width, height: avail.width / aspect)
            ZStack {
                if ed.project.clips.isEmpty {
                    EmptyStateView(onPick: onPickVideo)
                        .frame(width: avail.width, height: avail.height)
                } else {
                    ZStack {
                        PlayerLayerView(player: ed.player)
                            .contentShape(Rectangle())
                            .onTapGesture { if !ed.isTapOfAPinch { ed.togglePlay() } }
                            .onLongPressGesture(minimumDuration: 0.2) {
                                ed.isComparing = ed.adjust?.withoutEffect(ed.project, at: ed.selectedClipIndex) != nil
                            } onPressingChanged: { pressing in
                                if !pressing { ed.isComparing = false }
                            }
                            .accessibilityElement()
                            .accessibilityLabel(localized("Preview"))
                            .accessibilityHint(localized("Double tap to play or pause."))
                            .accessibilityAddTraits(.startsMediaSession)
                            // An enlarged picture reaches under the other rows and would take their taps.
                            .allowsHitTesting(ed.focus == nil)
                        // In a mode that edits one object on the picture the others are not in the way.
                        if ed.focus == nil || ed.focus == .arrange {
                            Group {
                                OverlayHandles(ed: ed, size: fit)
                                StickerOverlay(ed: ed, size: fit)
                                TitleOverlay(ed: ed, size: fit)
                                if ed.project.burn || ed.project.subtitleTrack {
                                    SubtitleOverlay(ed: ed, size: fit)
                                }
                            }
                            .allowsHitTesting(ed.focus == nil)
                        }
                        // Only over a resting picture: nothing that is being edited is ever under it.
                        if ed.panel == nil && ed.focus == nil && !ed.playing && ed.work == nil { PlayMark() }
                        if case .mask(let target) = ed.focus { MaskHandles(ed: ed, target: target, size: fit) }
                        if ed.focus == .zoom { ZoomHandles(ed: ed, size: fit) }
                    }
                    .frame(width: fit.width, height: fit.height)
                    .background(Color.black)
                    .clipShape(RoundedRectangle(cornerRadius: ed.focus == nil ? 26 : 0))
                    .overlay(alignment: .bottomTrailing) {
                        if ed.panel != nil && ed.focus == nil && ed.work == nil {
                            PictureButton(icon: "ic_expand", label: localized("Arrange")) {
                                if !ed.isTapOfAPinch { ed.open(.arrange) }
                            }
                                .fadesWhileHeld()
                                .accessibilityHint(localized("Shows the whole picture large, to move things on it."))
                                .accessibilityIdentifier("stage.expand")
                        }
                    }
                    .scaleEffect(ed.viewZoom.scale)
                    .offset(ed.viewZoom.offset)
                    if ed.focus == .arrange { ArrangeSurface(ed: ed, picture: fit) }
                    if case .frame(let target) = ed.focus { FrameEditor(ed: ed, target: target) }
                    if case .chromaColor(let i) = ed.focus, ed.pages.chroma == .color { ChromaColorPicker(ed: ed, index: i) }
                    if case .chromaColor(let i) = ed.focus, ed.pages.chroma == .result {
                        TouchSurface(zoom: $ed.viewZoom, picture: fit, zoomsView: { true }, onDrag: { _ in }, onEnd: { _ in })
                            .onAppear { show(window: i, picture: fit, area: avail) }
                            .accessibilityHidden(true)
                    }
                }
            }
            .frame(width: avail.width, height: avail.height)
            .onTwoFingers { a, b in
                func onPicture(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x - (avail.width - fit.width) / 2, y: p.y - (avail.height - fit.height) / 2) }
                return ed.startPinch(onPicture(a), onPicture(b), on: fit, scale: scale)
            } move: { ed.movePinch($0) } end: { ed.endPinch() }
            .overlay(alignment: .topTrailing) {
                if ed.focus != nil && ed.viewZoom.isEnlarged { ViewZoomChip { withAnimation(ModeMotion.change) { ed.viewZoom = ViewZoom() } } }
            }
            .clipped()
            .showsMessages(of: ed)
        }
    }

    /// Enlarges the view so that a window fills it.
    private func show(window i: Int, picture: CGSize, area: CGSize) {
        guard let o = ed.project.overlays[safe: i] else { return }
        let p = PicturePlacement(of: o, at: ed.pos - o.start, canvas: picture)
        let part = CGRect(x: (p.center.x - p.size.width / 2) / picture.width, y: (p.center.y - p.size.height / 2) / picture.height,
                          width: p.size.width / picture.width, height: p.size.height / picture.height)
        withAnimation(ModeMotion.change) { ed.viewZoom = .showing(part, of: picture, in: area) }
    }
}

/// Invisible handle over the active video window: drag to move it, pinch to resize, turn with two fingers.
/// With keyframes, every change writes a key at the playhead.
struct OverlayHandles: View {
    @ObservedObject var ed: Editor
    @ObservedObject private var clock: Clock
    let size: CGSize
    @State private var start: MotionState?
    @State private var way = FingerWay()
    /// Turns false also when the system cancels the touch, so nothing stays faded or unsaved.
    @GestureState private var isTouching = false

    init(ed: Editor, size: CGSize) {
        _ed = ObservedObject(wrappedValue: ed)
        _clock = ObservedObject(wrappedValue: ed.clock)
        self.size = size
    }

    var body: some View {
        if let i = ed.overlayAtPlayhead {
            let o = ed.project.overlays[i]
            let st = o.motionState(at: clock.t - o.start)
            let w = size.width * st.scale
            let h = o.shape == 2 ? w : w * o.effH / max(1, o.effW)
            Rectangle()
                .fill(Color.white.opacity(0.001))
                .overlay(
                    RoundedRectangle(cornerRadius: o.shape == 2 ? w / 2 : (o.shape == 1 ? min(w, h) * 0.12 : 0))
                        .stroke(ed.isOpen(.window(i)) && ed.focus == nil || ed.arranged == .window(i) ? Theme.accent : .clear, lineWidth: 2)
                )
                .frame(width: w, height: h)
                .rotationEffect(.degrees(st.rot))
                .contentShape(Rectangle())
                .gesture(drag(i).updating($isTouching) { _, state, _ in state = true })
                .onChange(of: isTouching) { _, now in if !now, ed.pinched == nil { finish() } }
                .onTapGesture {
                    ed.pause()
                    ed.selectOnVideo(.window(i))
                }
                .position(x: CGFloat(st.cx) * size.width, y: CGFloat(st.cy) * size.height)
                .frame(width: size.width, height: size.height)
                .onReceive(ed.layerTouches) { touch in
                    guard case .window(let w) = touch.layer else { return }
                    switch touch.phase {
                    case .move(let d): move(w, by: d)
                    case .pinch(let magnification, let degrees):
                        if let magnification { resize(w, by: magnification) }
                        if let degrees { turn(w, by: degrees) }
                    case .zoom: break
                    case .end: finish()
                    }
                }
        }
    }

    private func begin(_ i: Int) -> MotionState? {
        guard let o = ed.project.overlays[safe: i] else { return nil }
        if start == nil {
            ed.pause()
            ed.pushUndo()
            ed.setMoving(true, .window(i))
            start = o.motionState(at: ed.pos - o.start)
            way = FingerWay()
        }
        return start
    }

    /// Applies a change at the playhead; with keyframes a key is written there.
    private func change(_ i: Int, _ f: (inout OverlayItem, MotionState) -> Void) {
        guard var o = ed.project.overlays[safe: i], let s = start else { return }
        let t = ed.pos - o.start
        o.applyMotion(at: t)
        f(&o, s)
        if !o.keys.isEmpty { o.setKey(at: t) }
        ed.project.overlays[i] = o
    }

    private func finish() {
        guard start != nil else { return }
        start = nil
        ed.setMoving(false)
        ed.clipsChanged()
    }

    private func move(_ i: Int, by d: CGSize) {
        guard begin(i) != nil else { return }
        let d = way.moved(d), dx = Double(d.width / size.width), dy = Double(d.height / size.height)
        change(i) { o, s in
            o.cx = max(-0.2, min(1.2, s.cx + dx))
            o.cy = max(-0.2, min(1.2, s.cy + dy))
        }
    }

    private func resize(_ i: Int, by magnification: Double) {
        guard begin(i) != nil else { return }
        let magnification = way.magnified(magnification)
        change(i) { o, s in o.scale = max(0.04, min(1.2, s.scale * magnification)) }
    }

    private func turn(_ i: Int, by degrees: Double) {
        guard begin(i) != nil else { return }
        let degrees = way.turned(degrees)
        change(i) { o, s in
            var r = s.rot + degrees
            if abs(r.truncatingRemainder(dividingBy: 360)) < 4 { r = 0 }
            o.rot = r.rounded()
        }
    }

    private func drag(_ i: Int) -> some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .global)
            .onChanged { if ed.pinched == nil { move(i, by: $0.translation) } }
    }
}

struct EmptyStateView: View {
    let onPick: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Image("Logo").resizable().scaledToFit().frame(width: 96, height: 96)
            Text(verbatim: "Mariko")
                .font(AppFont.brand(TextSize.logo))
                .foregroundStyle(Theme.text)
                .padding(.top, 10)
            MText(localized("Voice subtitles, editing and music.\nSpeech is recognized right on the phone."), color: Theme.text2)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
                .padding(.top, 8)
            PrimaryButton(label: localized("Choose a video from the gallery"), action: onPick)
                .padding(.top, 22)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The subtitle drawn with the export renderer at the stage size, with direct manipulation.
struct SubtitleOverlay: View {
    @ObservedObject var ed: Editor
    @ObservedObject private var clock: Clock
    let size: CGSize

    init(ed: Editor, size: CGSize) {
        _ed = ObservedObject(wrappedValue: ed)
        _clock = ObservedObject(wrappedValue: ed.clock)
        self.size = size
    }
    @Environment(\.displayScale) private var scale

    /// Values of the gesture in progress, saved to the style once all fingers are lifted. Writing the style
    /// on every step saved it to disk and redrew the editor each time, which made the subtitle stutter.
    @State private var dragStart: (x: Double, y: Double)?
    @State private var livePos: (x: Double, y: Double)?
    /// Zoom under the fingers: the laid-out subtitle is enlarged as a whole (see `TitleOverlay`), nothing is
    /// redrawn while the fingers move and line breaks stay.
    @State private var zoomStart: Double?
    @State private var zoomMax: Double = 8
    @State private var liveZoom: Double?
    @State private var rotateStart: Double?
    @State private var liveAngle: Double?
    @State private var twoFingers = false
    @State private var way = FingerWay()
    /// Once a second finger joins, moving stops until all fingers are lifted (no sliding while resizing).
    @State private var lockedDrag: CGPoint?
    @GestureState private var touching = false

    /// The style with the values of the gesture in progress.
    private var shownStyle: StyleSettings {
        var s = ed.style
        if let p = livePos {
            s.posXPct = p.x
            s.posPct = p.y
        }
        if let z = liveZoom { s.scale = z }
        if let a = liveAngle { s.rotDeg = a }
        return s
    }

    var body: some View {
        let current = ed.shownSubtitle
        let style = shownStyle
        ZStack {
            if let current, let r = picture(current, style: style) {
                let stretch = CGFloat(liveZoom.map { $0 / max(0.01, zoomStart ?? 1) } ?? 1) / scale
                DrawnPicture(image: r.image)
                    .frame(width: r.size.width * stretch, height: r.size.height * stretch)
                    .accessibilityHidden(true)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(ed.arranged == .subtitle ? Theme.accent : .clear, lineWidth: 1.5))
                    .rotationEffect(.degrees(r.rotation))
                    .overlay(alignment: .top) {
                        if twoFingers { sizeBadge(style).offset(y: -30) }
                    }
                    // A larger touch area, so the second finger lands on the subtitle too.
                    .padding(24)
                    .contentShape(Rectangle())
                    .gesture(dragGesture.updating($touching) { _, state, _ in state = true })
                    .onTapGesture {
                        ed.pause()
                        if ed.panel != .style { ed.selectOnVideo(.subtitle) }
                    }
                    .position(x: r.center.x / scale, y: r.center.y / scale)
            }
        }
        .frame(width: size.width, height: size.height)
        .onChange(of: touching) { _, now in
            if !now, ed.pinched == nil { commit() }
        }
        .onReceive(ed.layerTouches) { touch in
            guard touch.layer == .subtitle else { return }
            switch touch.phase {
            case .move(let d): move(by: d)
            case .pinch(let magnification, let degrees): resize(magnification, degrees)
            case .zoom(let scale): zoom(to: scale)
            case .end: commit()
            }
        }
    }

    private var canvas: CGSize { CGSize(width: size.width * scale, height: size.height * scale) }

    /// The picture to show; while zooming, the one of the zoom before the gesture (enlarged on screen).
    private func picture(_ current: (text: String, active: Int, marks: [WordMark]), style: StyleSettings) -> SubtitleRenderer.Result? {
        var drawn = style
        if let z = zoomStart { drawn.scale = z }
        return SubtitleImageCache.shared.render(current.text, style: drawn, canvas: canvas, active: current.active, marks: current.marks)
    }

    private func sizeBadge(_ s: StyleSettings) -> some View {
        Badge(text: localized("Scale %d%%", Int((s.scale * 100).rounded())) + (s.rotDeg != 0 ? " · \(Int(s.rotDeg))°" : ""))
    }

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .global)
            .onChanged { v in
                if ed.pinched != nil { lockedDrag = v.startLocation }
                guard lockedDrag != v.startLocation else { return }
                move(by: v.translation)
            }
    }

    private func move(by d: CGSize) {
        if dragStart == nil {
            ed.pause()
            ed.setMoving(true)
            dragStart = (ed.style.posXPct, ed.style.posPct)
        }
        guard let s = dragStart else { return }
        let d = way.moved(d)
        livePos = (LiveTransform.position(from: s.x, moved: Double(d.width), length: Double(size.width)),
                   LiveTransform.position(from: s.y, moved: Double(d.height), length: Double(size.height)))
    }

    private func beginZoom() {
        guard zoomStart == nil else { return }
        let current = ed.shownSubtitle
        zoomMax = SubtitleRenderer.maxScale(current?.text ?? "", style: ed.style, canvas: canvas, marks: current?.marks ?? [])
        zoomStart = min(ed.style.scale, zoomMax)
    }

    private func zoom(to scale: Double) {
        ed.pause()
        beginZoom()
        liveZoom = min(scale, zoomMax)
    }

    private func resize(_ magnification: Double?, _ degrees: Double?) {
        if !twoFingers {
            ed.pause()
            ed.setMoving(true)
            twoFingers = true
        }
        if let magnification {
            beginZoom()
            liveZoom = LiveTransform.zoom(from: zoomStart ?? 1, magnification: way.magnified(magnification), upTo: zoomMax)
        }
        if let degrees {
            if rotateStart == nil { rotateStart = ed.style.rotDeg }
            liveAngle = LiveTransform.angle(from: rotateStart ?? ed.style.rotDeg, turn: way.turned(degrees))
        }
    }

    private func commit() {
        ed.setMoving(false)
        let s = shownStyle
        // One gesture is one Undo step; none when nothing changed.
        ed.changeStyle { $0 = s }
        dragStart = nil
        livePos = nil
        zoomStart = nil
        liveZoom = nil
        rotateStart = nil
        liveAngle = nil
        twoFingers = false
        way = FingerWay()
    }
}

/// The last subtitle picture of the preview. The picture does not depend on where the subtitle is or how it
/// is turned, so moving it reuses the picture and only text, word, look or frame size changes redraw it.
@MainActor
final class SubtitleImageCache {
    static let shared = SubtitleImageCache()
    private var text = ""
    private var marks: [WordMark] = []
    private var active = -2
    private var style: StyleSettings?
    private var canvas: CGSize = .zero
    private var result: SubtitleRenderer.Result?

    func clear() {
        result = nil
        style = nil
        text = ""
        active = -2
    }

    /// Keeps a picture drawn elsewhere (in the background) as the current one.
    func store(_ picture: SubtitleRenderer.Result, text: String, style: StyleSettings, canvas: CGSize, active: Int, marks: [WordMark] = []) {
        var look = style
        look.posXPct = 0
        look.posPct = 0
        look.rotDeg = 0
        self.text = text
        self.marks = marks
        self.active = active
        self.style = look
        self.canvas = canvas
        result = picture
    }

    /// A picture placed as the renderer places it: the block center at the position, never outside the frame.
    nonisolated static func place(_ r: SubtitleRenderer.Result, style: StyleSettings, canvas: CGSize) -> SubtitleRenderer.Result {
        let cx = max(0, min(canvas.width, canvas.width * CGFloat(style.posXPct) / 100))
        let cy = max(0, min(canvas.height, canvas.height * CGFloat(style.posPct) / 100))
        return SubtitleRenderer.Result(image: r.image, size: r.size, center: CGPoint(x: cx, y: cy), rotation: style.rotDeg)
    }

    func render(_ text: String, style: StyleSettings, canvas: CGSize, active: Int, marks: [WordMark] = []) -> SubtitleRenderer.Result? {
        var look = style
        look.posXPct = 0
        look.posPct = 0
        look.rotDeg = 0
        if !(text == self.text && marks == self.marks && active == self.active && canvas == self.canvas && look == self.style && result != nil) {
            result = SubtitleRenderer.render(text, style: look, canvas: canvas, active: active, marks: marks)
            self.text = text
            self.marks = marks
            self.active = active
            self.style = look
            self.canvas = canvas
        }
        guard let r = result else { return nil }
        return Self.place(r, style: style, canvas: canvas)
    }
}
