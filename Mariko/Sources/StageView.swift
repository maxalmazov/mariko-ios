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

/// Preview: the video in the output frame plus the live subtitle that can be dragged,
/// pinched (size) and rotated, like in stories.
struct StageView: View {
    @ObservedObject var ed: Editor
    let onPickVideo: () -> Void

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
                            .onTapGesture { ed.togglePlay() }
                            .accessibilityElement()
                            .accessibilityLabel(localized("Preview"))
                            .accessibilityHint(localized("Double tap to play or pause."))
                            .accessibilityAddTraits(.startsMediaSession)
                        OverlayHandles(ed: ed, size: fit)
                        StickerOverlay(ed: ed, size: fit)
                        TitleOverlay(ed: ed, size: fit)
                        if ed.project.burn || ed.project.subtitleTrack {
                            SubtitleOverlay(ed: ed, size: fit)
                        }
                    }
                    .frame(width: fit.width, height: fit.height)
                    .background(Color.black)
                    .clipShape(RoundedRectangle(cornerRadius: 26))
                }
            }
            .frame(width: avail.width, height: avail.height)
        }
    }
}

/// Invisible handle over the active video window: drag to move it, pinch to resize, turn with two fingers.
/// With keyframes, every change writes a key at the playhead.
struct OverlayHandles: View {
    @ObservedObject var ed: Editor
    @ObservedObject private var clock: Clock
    let size: CGSize
    @State private var start: MotionState?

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
                        .stroke(ed.panel == .overlay && ed.selectedOverlay == i ? Theme.accent : .clear, lineWidth: 2)
                )
                .frame(width: w, height: h)
                .rotationEffect(.degrees(st.rot))
                .contentShape(Rectangle())
                .gesture(drag(i).simultaneously(with: pinch(i)).simultaneously(with: turn(i)))
                .onTapGesture {
                    ed.pause()
                    ed.selectedOverlay = i
                    ed.panel = .overlay
                }
                .position(x: CGFloat(st.cx) * size.width, y: CGFloat(st.cy) * size.height)
                .frame(width: size.width, height: size.height)
        }
    }

    private func begin(_ i: Int) -> MotionState? {
        guard let o = ed.project.overlays[safe: i] else { return nil }
        if start == nil {
            ed.pause()
            ed.pushUndo()
            ed.selectedOverlay = i
            start = o.motionState(at: ed.pos - o.start)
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
        ed.clipsChanged()
    }

    private func drag(_ i: Int) -> some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .global)
            .onChanged { v in
                guard begin(i) != nil else { return }
                let dx = Double(v.translation.width / size.width), dy = Double(v.translation.height / size.height)
                change(i) { o, s in
                    o.cx = max(-0.2, min(1.2, s.cx + dx))
                    o.cy = max(-0.2, min(1.2, s.cy + dy))
                }
            }
            .onEnded { _ in finish() }
    }

    private func pinch(_ i: Int) -> some Gesture {
        MagnifyGesture()
            .onChanged { v in
                guard begin(i) != nil else { return }
                let m = Double(v.magnification)
                change(i) { o, s in o.scale = max(0.04, min(1.2, s.scale * m)) }
            }
            .onEnded { _ in finish() }
    }

    private func turn(_ i: Int) -> some Gesture {
        RotateGesture()
            .onChanged { v in
                guard begin(i) != nil else { return }
                change(i) { o, s in
                    var r = s.rot + v.rotation.degrees
                    if abs(r.truncatingRemainder(dividingBy: 360)) < 4 { r = 0 }
                    o.rot = r.rounded()
                }
            }
            .onEnded { _ in finish() }
    }
}

struct EmptyStateView: View {
    let onPick: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Image("Logo").resizable().scaledToFit().frame(width: 96, height: 96)
            Text(verbatim: "Mariko")
                .font(AppFont.brand(28))
                .foregroundStyle(Theme.text)
                .padding(.top, 10)
            MText(localized("Voice subtitles, editing and music.\nSpeech is recognized right on the phone."), size: 14, color: Theme.text2)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
                .padding(.top, 8)
            PrimaryButton(label: localized("Choose a video from the gallery"), height: 50, action: onPick)
                .padding(.top, 22)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 26).fill(Theme.bg))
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
    @State private var pinchStart: Double?
    /// The largest size at which the current subtitle fits the frame, found when the pinch starts.
    @State private var pinchMax: Double = 16
    @State private var liveSize: Double?
    @State private var rotateStart: Double?
    @State private var liveAngle: Double?
    @State private var twoFingers = false
    /// The latest sharp picture drawn in the background during a pinch (see `TitleOverlay`): drawing on every
    /// step took longer than a frame and made the subtitle jump and flicker.
    @State private var sharp: (size: Double, text: String, active: Int, picture: SubtitleRenderer.Result)?
    @State private var drawing = false
    /// Once a second finger joins, moving stops until all fingers are lifted (no sliding while resizing).
    @State private var dragLocked = false
    @GestureState private var touching = false

    /// The style with the values of the gesture in progress.
    private var shownStyle: StyleSettings {
        var s = ed.style
        if let p = livePos {
            s.posXPct = p.x
            s.posPct = p.y
        }
        if let v = liveSize { s.sizePct = LiveTransform.rounded(v) }
        if let a = liveAngle { s.rotDeg = a }
        return s
    }

    var body: some View {
        let current = currentText()
        let style = shownStyle
        ZStack {
            if let current, let drawn = picture(current, style: style) {
                let r = drawn.0
                let drawnSize = drawn.1
                Image(decorative: r.image, scale: scale)
                    .scaleEffect(liveSize.map { $0 / drawnSize } ?? 1)
                    .rotationEffect(.degrees(r.rotation))
                    .overlay(alignment: .top) {
                        if twoFingers { sizeBadge(style).offset(y: -30) }
                    }
                    // A larger touch area, so the second finger lands on the subtitle too.
                    .padding(24)
                    .contentShape(Rectangle())
                    .gesture(dragGesture.simultaneously(with: resizeGesture).updating($touching) { _, state, _ in state = true })
                    .onTapGesture {
                        ed.pause()
                        if ed.panel != .captions && ed.panel != .style { ed.panel = .captions }
                    }
                    .position(x: r.center.x / scale, y: r.center.y / scale)
            }
        }
        .frame(width: size.width, height: size.height)
        .onChange(of: touching) { _, now in
            if !now { commit() }
        }
    }

    private var canvas: CGSize { CGSize(width: size.width * scale, height: size.height * scale) }

    /// The picture to show and the size it was drawn at; while resizing, never drawn here (see `drawSharp`).
    private func picture(_ current: (text: String, active: Int), style: StyleSettings) -> (SubtitleRenderer.Result, Double)? {
        let cache = SubtitleImageCache.shared
        guard liveSize != nil else {
            return cache.render(current.text, style: style, canvas: canvas, active: current.active).map { ($0, style.sizePct) }
        }
        if let s = sharp, s.text == current.text, s.active == current.active {
            return (SubtitleImageCache.place(s.picture, style: style, canvas: canvas), s.size)
        }
        var start = style
        start.sizePct = ed.style.sizePct
        return cache.render(current.text, style: start, canvas: canvas, active: current.active).map { ($0, pinchStart ?? start.sizePct) }
    }

    /// Draws the picture of the size under the fingers in the background, one at a time, until it catches up.
    private func drawSharp() {
        guard !drawing, let live = liveSize, let current = currentText() else { return }
        var s = ed.style
        s.sizePct = LiveTransform.rounded(live)
        if let done = sharp, done.size == s.sizePct, done.text == current.text, done.active == current.active { return }
        drawing = true
        let canvas = self.canvas
        Task.detached(priority: .userInitiated) {
            let r = SubtitleRenderer.render(current.text, style: s, canvas: canvas, active: current.active)
            await MainActor.run {
                drawing = false
                guard liveSize != nil else { return }
                if let r { sharp = (s.sizePct, current.text, current.active, r) }
                drawSharp()
            }
        }
    }

    private func sizeBadge(_ s: StyleSettings) -> some View {
        Text(verbatim: localized("Size %@", String(format: "%.1f", s.sizePct)) + (s.rotDeg != 0 ? " · \(Int(s.rotDeg))°" : ""))
            .font(AppFont.semibold(12))
            .foregroundStyle(Theme.onAccent)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(Theme.accent))
            .fixedSize()
    }

    private func currentText() -> (text: String, active: Int)? {
        guard let r = ed.activeCue else { return nil }
        let off = ed.ownerOffset(r.owner)
        let q = ed.cue(r)
        let active = ed.style.hlMode > 0 ? q.activeWordIndex(at: ed.pos - off) : -1
        return (q.text, active)
    }

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .global)
            .onChanged { v in
                if twoFingers { dragLocked = true }
                guard !dragLocked else { return }
                if dragStart == nil {
                    ed.pause()
                    dragStart = (ed.style.posXPct, ed.style.posPct)
                }
                guard let s = dragStart else { return }
                livePos = (LiveTransform.position(from: s.x, moved: Double(v.translation.width), length: Double(size.width)),
                           LiveTransform.position(from: s.y, moved: Double(v.translation.height), length: Double(size.height)))
            }
    }

    /// Pinch and turn as one gesture, so ending one of them does not restart the other.
    private var resizeGesture: some Gesture {
        MagnifyGesture().simultaneously(with: RotateGesture())
            .onChanged { v in
                if !twoFingers {
                    ed.pause()
                    twoFingers = true
                }
                if let m = v.first?.magnification {
                    if pinchStart == nil {
                        let text = currentText()?.text ?? ""
                        pinchMax = max(2, SubtitleRenderer.fittingSize(text, style: ed.style, canvas: canvas, upTo: 16))
                        pinchStart = min(ed.style.sizePct, pinchMax)
                    }
                    liveSize = LiveTransform.size(from: pinchStart ?? ed.style.sizePct, magnification: Double(m), in: 2...pinchMax)
                    drawSharp()
                }
                if let r = v.second?.rotation {
                    if rotateStart == nil { rotateStart = ed.style.rotDeg }
                    liveAngle = LiveTransform.angle(from: rotateStart ?? ed.style.rotDeg, turn: r.degrees)
                }
            }
            .onEnded { _ in twoFingers = false }
    }

    private func commit() {
        let s = shownStyle
        // The sharp picture of the final size is kept, so lifting the fingers draws nothing.
        if let done = sharp, done.size == s.sizePct {
            SubtitleImageCache.shared.store(done.picture, text: done.text, style: s, canvas: canvas, active: done.active)
        }
        if s != ed.style { ed.style = s }
        dragStart = nil
        livePos = nil
        pinchStart = nil
        liveSize = nil
        rotateStart = nil
        liveAngle = nil
        sharp = nil
        twoFingers = false
        dragLocked = false
    }
}

/// The last subtitle picture of the preview. The picture does not depend on where the subtitle is or how it
/// is turned, so moving it reuses the picture and only text, word, look or frame size changes redraw it.
@MainActor
final class SubtitleImageCache {
    static let shared = SubtitleImageCache()
    private var text = ""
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
    func store(_ picture: SubtitleRenderer.Result, text: String, style: StyleSettings, canvas: CGSize, active: Int) {
        var look = style
        look.posXPct = 0
        look.posPct = 0
        look.rotDeg = 0
        self.text = text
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

    func render(_ text: String, style: StyleSettings, canvas: CGSize, active: Int) -> SubtitleRenderer.Result? {
        var look = style
        look.posXPct = 0
        look.posPct = 0
        look.rotDeg = 0
        if !(text == self.text && active == self.active && canvas == self.canvas && look == self.style && result != nil) {
            result = SubtitleRenderer.render(text, style: look, canvas: canvas, active: active)
            self.text = text
            self.active = active
            self.style = look
            self.canvas = canvas
        }
        guard let r = result else { return nil }
        return Self.place(r, style: style, canvas: canvas)
    }
}
