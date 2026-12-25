import SwiftUI

/// Where a picture (a part or a window) lies on the preview: its middle, its size and its turn on screen.
/// Computed the way the compositor places it, so the mask outline sits exactly on the exported mask.
struct PicturePlacement: Equatable {
    var center: CGPoint
    var size: CGSize
    /// Degrees, clockwise on screen.
    var rotation: Double = 0

    /// The picture of a part inside a preview of `canvas` points: cropped, following faces, fitted or filling.
    init(of clip: Clip, canvas: CGSize) {
        var aspect = clip.effW / max(1, clip.effH)
        if clip.reframeOn, !clip.isPhoto, !clip.reframe.isEmpty, Reframe.isVertical(canvas) {
            aspect *= Reframe.windowWidth(sourceAspect: aspect, outputAspect: Double(canvas.width / max(1, canvas.height)))
        }
        let source = CGSize(width: aspect * 1000, height: 1000)
        let k = PhotoMotion.scale(source: source, canvas: canvas, fill: clip.isPhoto && clip.photoFill)
        size = CGSize(width: source.width * k, height: source.height * k)
        center = CGPoint(x: canvas.width / 2, y: canvas.height / 2)
    }

    /// The window at `local` seconds from its start.
    init(of window: OverlayItem, at local: Double, canvas: CGSize) {
        let s = window.motionState(at: local)
        let w = Double(canvas.width) * s.scale
        let h = window.shape == 2 ? w : w * window.effH / max(1, window.effW)
        size = CGSize(width: w, height: h)
        center = CGPoint(x: Double(canvas.width) * s.cx, y: Double(canvas.height) * s.cy)
        rotation = s.rot
    }

    /// Picture points (origin at its middle, not turned) to preview points.
    var transform: CGAffineTransform {
        CGAffineTransform(translationX: center.x, y: center.y).rotated(by: CGFloat(rotation * .pi / 180))
    }

    /// A finger movement on the preview, along the sides of the picture, in fractions of them.
    func fraction(of translation: CGSize) -> CGSize {
        let a = -rotation * Double.pi / 180
        let dx = Double(translation.width), dy = Double(translation.height)
        let x = dx * cos(a) - dy * sin(a), y = dx * sin(a) + dy * cos(a)
        return CGSize(width: x / Double(max(1, size.width)), height: y / Double(max(1, size.height)))
    }
}

extension VideoMask {
    static let sizeRange = 0.05...1.5
    static let featherRange = 0.0...0.5

    /// Moved by fractions of the picture; its middle stays inside the picture.
    func moved(by f: CGSize) -> VideoMask {
        var m = self
        m.cx = min(1, max(0, cx + Double(f.width)))
        m.cy = min(1, max(0, cy + Double(f.height)))
        return m
    }

    /// Resized with its proportions kept; a straight edge gets softer or sharper instead.
    func scaled(by k: Double) -> VideoMask {
        var m = self
        if kind == 3 {
            m.feather = min(Self.featherRange.upperBound, max(Self.featherRange.lowerBound, max(0.02, feather) * k))
            return m
        }
        let lo = max(Self.sizeRange.lowerBound / w, Self.sizeRange.lowerBound / h)
        let hi = min(Self.sizeRange.upperBound / w, Self.sizeRange.upperBound / h)
        let f = lo <= hi ? min(hi, max(lo, k)) : 1
        m.w = w * f
        m.h = h * f
        return m
    }

    /// Turned by `degrees`; close to a straight angle it snaps to it.
    func turned(by degrees: Double) -> VideoMask {
        var r = (rot + degrees).truncatingRemainder(dividingBy: 360)
        if r > 180 { r -= 360 }
        if r < -180 { r += 360 }
        let straight = (r / 90).rounded() * 90
        var m = self
        m.rot = abs(r - straight) < 4 ? straight : r.rounded()
        return m
    }

    /// Width or height changed by pulling the middle of a side; the opposite side moves the same way.
    func stretched(vertical: Bool, by translation: CGSize, on picture: PicturePlacement) -> VideoMask {
        let a = -(picture.rotation + rot) * Double.pi / 180
        let dx = Double(translation.width), dy = Double(translation.height)
        let along: Double = vertical ? dx * sin(a) + dy * cos(a) : dx * cos(a) - dy * sin(a)
        var m = self
        func clamp(_ v: Double) -> Double { min(Self.sizeRange.upperBound, max(Self.sizeRange.lowerBound, v)) }
        if vertical {
            m.h = clamp(h + 2 * along / Double(max(1, picture.size.height)))
        } else {
            m.w = clamp(w + 2 * along / Double(max(1, picture.size.width)))
        }
        return m
    }

    /// Mask points (origin at its middle, not turned) to preview points.
    func transform(on picture: PicturePlacement) -> CGAffineTransform {
        picture.transform
            .translatedBy(x: CGFloat(cx - 0.5) * picture.size.width, y: CGFloat(cy - 0.5) * picture.size.height)
            .rotated(by: CGFloat(rot * .pi / 180))
    }

    /// The line of the mask on the preview.
    func outline(on picture: PicturePlacement) -> Path {
        let t = transform(on: picture)
        let rw = CGFloat(w) * picture.size.width, rh = CGFloat(h) * picture.size.height
        let r = CGRect(x: -rw / 2, y: -rh / 2, width: rw, height: rh)
        switch kind {
        case 1: return Path(r).applying(t)
        case 2: return Path(ellipseIn: r).applying(t)
        case 3:
            // The edge, with a short mark towards the side that stays.
            let far = picture.size.width + picture.size.height
            var p = Path()
            p.move(to: CGPoint(x: -far, y: 0))
            p.addLine(to: CGPoint(x: far, y: 0))
            p.move(to: .zero)
            p.addLine(to: CGPoint(x: 0, y: invert ? 26 : -26))
            return p.applying(t)
        default: return Path()
        }
    }
}

/// The mask being edited, over the preview: one finger moves it, two fingers resize and turn it, the dots
/// on its sides change width and height. Drawn only here, never by the compositor, so it cannot get into
/// the exported video. The whole gesture is one Undo step.
struct MaskHandles: View {
    @ObservedObject var ed: Editor
    @ObservedObject private var clock: Clock
    let target: EffectTarget
    let size: CGSize
    @State private var start: VideoMask?
    @State private var live: VideoMask?
    @State private var twoFingers = false
    /// Where the finger started that must not move the mask any more, since a second one joined it.
    @State private var lockedDrag: CGPoint?
    /// They turn false also when the system cancels the touch, so the change is always saved. The dots have their own:
    /// with one for all, a finger on a dot during a pinch could leave it on.
    @GestureState private var touching = false
    @GestureState private var pulling = false

    init(ed: Editor, target: EffectTarget, size: CGSize) {
        _ed = ObservedObject(wrappedValue: ed)
        _clock = ObservedObject(wrappedValue: ed.clock)
        self.target = target
        self.size = size
    }

    private var picture: PicturePlacement? {
        switch target {
        case .clip: return ed.selectedClipIndex.map { PicturePlacement(of: ed.project.clips[$0], canvas: size) }
        case .overlay(let i): return ed.project.overlays[safe: i].map { PicturePlacement(of: $0, at: clock.t - $0.start, canvas: size) }
        }
    }

    var body: some View {
        let mask = live ?? ed.mask(of: target)
        if let picture, mask.isOn {
            ZStack {
                Color.white.opacity(0.001)
                    .contentShape(Rectangle())
                    .gesture(move(picture).simultaneously(with: resize()).updating($touching) { _, state, _ in state = true })
                let line = mask.outline(on: picture)
                line.stroke(Color.black.opacity(0.6), lineWidth: 4).allowsHitTesting(false)
                line.stroke(Theme.accent, style: StrokeStyle(lineWidth: 2, dash: [7, 4])).allowsHitTesting(false)
                if mask.kind != 3 {
                    handle(vertical: false, mask, picture)
                    handle(vertical: true, mask, picture)
                }
            }
            .frame(width: size.width, height: size.height)
            .onChange(of: touching) { _, now in if !now { commit() } }
            .onChange(of: pulling) { _, now in if !now { commit() } }
            .accessibilityElement()
            .accessibilityLabel(localized("Mask"))
            .accessibilityHint(localized("Drag to move, use two fingers to resize and turn. The sliders below set exact values."))
        }
    }

    private func handle(vertical: Bool, _ mask: VideoMask, _ picture: PicturePlacement) -> some View {
        let side = vertical ? CGPoint(x: 0, y: CGFloat(mask.h) * picture.size.height / 2)
            : CGPoint(x: CGFloat(mask.w) * picture.size.width / 2, y: 0)
        let p = side.applying(mask.transform(on: picture))
        return Circle()
            .fill(Theme.accent)
            .overlay(Circle().stroke(Color.white, lineWidth: 2))
            .frame(width: 18, height: 18)
            .frame(width: Metrics.touch, height: Metrics.touch)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { v in live = begin().stretched(vertical: vertical, by: v.translation, on: picture) }
                .updating($pulling) { _, state, _ in state = true })
            // A handle past the edge of the preview stays reachable.
            .position(x: min(size.width - 14, max(14, p.x)), y: min(size.height - 14, max(14, p.y)))
    }

    private func begin() -> VideoMask {
        if let start { return start }
        ed.pause()
        let m = ed.mask(of: target)
        start = m
        return m
    }

    private func move(_ picture: PicturePlacement) -> some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .global)
            .onChanged { v in
                if twoFingers { lockedDrag = v.startLocation }
                guard lockedDrag != v.startLocation else { return }
                live = begin().moved(by: picture.fraction(of: v.translation))
            }
    }

    /// Pinch and turn as one gesture, from the mask as it was when the fingers touched.
    private func resize() -> some Gesture {
        pinchAndTurn { magnification, degrees in
            // What one finger already moved is kept when the second one joins.
            if !twoFingers, let moved = live { start = moved }
            twoFingers = true
            var m = begin()
            if let magnification { m = m.scaled(by: magnification) }
            if let degrees { m = m.turned(by: degrees) }
            live = m
        } onEnded: {
            if twoFingers { commit() }
        }
    }

    private func commit() {
        if let live { ed.setMask(live, of: target) }
        live = nil
        start = nil
        twoFingers = false
    }
}
