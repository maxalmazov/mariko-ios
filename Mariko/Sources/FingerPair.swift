import SwiftUI
import UIKit.UIGestureRecognizerSubclass

/// Two fingers on the screen: how far they have opened and turned since the second one came down.
struct FingerPair: Equatable {
    /// Closer than this the distance says little: a point more or less would change the size at once.
    static let reach: CGFloat = 60
    /// Fingers always turn a little while they open. Only a turn larger than this, in degrees, is meant.
    static let play = 8.0

    private let start: CGFloat
    private var last: (a: CGPoint, b: CGPoint)
    private var turned = 0.0
    /// Where the turn began to count.
    private var turnStart: Double?
    /// 1 at the start.
    private(set) var magnification = 1.0
    /// Clockwise; 0 until the fingers have turned enough.
    var degrees: Double { turnStart.map { turned - $0 } ?? 0 }

    init(_ a: CGPoint, _ b: CGPoint) {
        start = Self.distance(a, b)
        last = (a, b)
    }

    mutating func move(_ a: CGPoint, _ b: CGPoint) {
        // Added to both distances, so that the size begins without a jump also with fingers that start close together.
        let missing = max(0, Self.reach - start), now = Self.distance(a, b)
        magnification = Double((now + missing) / (start + missing))
        if now >= Self.reach / 2, Self.distance(last.a, last.b) >= Self.reach / 2 {
            var step = (atan2(b.y - a.y, b.x - a.x) - atan2(last.b.y - last.a.y, last.b.x - last.a.x)) * 180 / .pi
            if step > 180 { step -= 360 }
            if step < -180 { step += 360 }
            turned += Double(step)
        }
        if turnStart == nil, abs(turned) > Self.play { turnStart = turned > 0 ? Self.play : -Self.play }
        last = (a, b)
    }

    private static func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(b.x - a.x, b.y - a.y) }

    static func == (x: FingerPair, y: FingerPair) -> Bool {
        x.start == y.start && x.magnification == y.magnification && x.turned == y.turned && x.last.a == y.last.a && x.last.b == y.last.b
    }
}

/// Reports two fingers from the touches themselves.
///
/// The gestures of SwiftUI see only the fingers that came down on their own view: over a small text there is room for one, and the
/// pinch did nothing. They are also ended and begun again while the fingers are still down. This one watches an area as a whole.
/// It never recognizes anything, so no other gesture waits for it or fails because of it.
final class TwoFingerObserver: UIGestureRecognizer {
    /// The second finger may come down this far beside the area.
    static let margin: CGFloat = 40

    weak var area: UIView?
    /// Gets the places of both fingers in the area; false leaves them alone.
    var onStart: (CGPoint, CGPoint) -> Bool = { _, _ in false }
    var onMove: (FingerPair) -> Void = { _ in }
    var onEnd: () -> Void = {}

    private var fingers: [UITouch] = []
    private var pair: FingerPair?

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let area else { return }
        for touch in touches where fingers.count < 2 && area.bounds.insetBy(dx: -Self.margin, dy: -Self.margin).contains(touch.location(in: area)) {
            fingers.append(touch)
            if fingers.count == 2 { start(in: area) }
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard pair != nil, fingers.count == 2, touches.contains(fingers[0]) || touches.contains(fingers[1]) else { return }
        // Of the window: the area itself can be enlarged by the same fingers.
        pair?.move(fingers[0].location(in: nil), fingers[1].location(in: nil))
        if let pair { onMove(pair) }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { lift(touches, event) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { lift(touches, event) }

    override func canPrevent(_ other: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }

    override func reset() {
        super.reset()
        finish()
        fingers = []
    }

    private func start(in area: UIView) {
        let places = fingers.map { $0.location(in: area) }
        guard places.contains(where: area.bounds.contains), onStart(places[0], places[1]) else { return }
        pair = FingerPair(fingers[0].location(in: nil), fingers[1].location(in: nil))
    }

    private func lift(_ touches: Set<UITouch>, _ event: UIEvent) {
        if fingers.contains(where: touches.contains) { finish() }
        fingers.removeAll(where: touches.contains)
        let isOver = (event.allTouches ?? []).allSatisfy { $0.phase == .ended || $0.phase == .cancelled }
        if isOver { state = .failed }
    }

    private func finish() {
        guard pair != nil else { return }
        pair = nil
        onEnd()
    }
}

/// Marks the area and puts the observer on the screen it belongs to, so that sheets over it keep their fingers.
private struct TwoFingerArea: UIViewRepresentable {
    let onStart: (CGPoint, CGPoint) -> Bool
    let onMove: (FingerPair) -> Void
    let onEnd: () -> Void

    final class Holder: UIView {
        let observer = TwoFingerObserver()

        override func didMoveToWindow() {
            super.didMoveToWindow()
            observer.view?.removeGestureRecognizer(observer)
            guard window != nil else { return }
            observer.area = self
            observer.cancelsTouchesInView = false
            observer.delaysTouchesEnded = false
            var next = self.next
            while let responder = next, !(responder is UIViewController) { next = responder.next }
            ((next as? UIViewController)?.view ?? window)?.addGestureRecognizer(observer)
        }
    }

    func makeUIView(context: Context) -> Holder {
        let v = Holder()
        v.isUserInteractionEnabled = false
        update(v)
        return v
    }

    func updateUIView(_ view: Holder, context: Context) { update(view) }

    static func dismantleUIView(_ view: Holder, coordinator: ()) { view.observer.view?.removeGestureRecognizer(view.observer) }

    private func update(_ v: Holder) {
        v.observer.onStart = onStart
        v.observer.onMove = onMove
        v.observer.onEnd = onEnd
    }
}

extension View {
    /// Two fingers anywhere on this view.
    /// - Parameters:
    ///   - onStart: Gets where they are; false leaves them alone.
    ///   - onMove: Gets how far they have opened and turned.
    ///   - onEnd: One of them is lifted, or the system took them away. Called once after every accepted start.
    func onTwoFingers(start onStart: @escaping (CGPoint, CGPoint) -> Bool, move onMove: @escaping (FingerPair) -> Void,
                      end onEnd: @escaping () -> Void) -> some View {
        background(TwoFingerArea(onStart: onStart, onMove: onMove, onEnd: onEnd).accessibilityHidden(true))
    }
}

// MARK: - Fingers on the video

extension Editor {
    /// Which object two fingers on the video are meant for: the selected one, wherever they are, unless both are on another one.
    /// - Parameters:
    ///   - placed: What is seen, from the lowest to the highest.
    static func layer(between a: CGPoint, _ b: CGPoint, selected: LayerRef?, placed: [PlacedLayer]) -> LayerRef? {
        let middle = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
        let selected = placed.first { $0.layer == selected }
        if let selected, [a, b, middle].contains(where: { selected.contains($0) }) { return selected.layer }
        if let both = placed.last(where: { $0.contains(a) && $0.contains(b) }) { return both.layer }
        return selected?.layer ?? [middle, a, b].lazy.compactMap { p in placed.last { $0.contains(p) } }.first?.layer
    }

    /// Two fingers came down on the picture; false when there is nothing for them.
    func startPinch(_ a: CGPoint, _ b: CGPoint, on size: CGSize, scale: CGFloat) -> Bool {
        guard focus == nil, work == nil, !isPanelExpanded, !project.clips.isEmpty else { return false }
        pause()
        guard let layer = Self.layer(between: a, b, selected: arrangedAtStart, placed: placedLayers(on: size, scale: scale)) else { return false }
        pinched = layer
        return true
    }

    func movePinch(_ pair: FingerPair) {
        guard let pinched else { return }
        // The first change; before it nothing is taken, so that two fingers that only touch are not a step of their own.
        if !isPinchBegun { layerTouches.send(LayerTouch(layer: pinched, phase: .pinch(magnification: 1, degrees: 0))) }
        isPinchBegun = true
        layerTouches.send(LayerTouch(layer: pinched, phase: .pinch(magnification: pair.magnification, degrees: pair.degrees)))
    }

    func endPinch() {
        guard let layer = pinched else { return }
        pinched = nil
        if isPinchBegun { lastPinch = Date() }
        isPinchBegun = false
        layerTouches.send(LayerTouch(layer: layer, phase: .end))
    }

    /// A finger of a pinch that is lifted over a button or the video is not a tap on it.
    var isTapOfAPinch: Bool { isPinchBegun || Date().timeIntervalSince(lastPinch) < 0.4 }

    /// Shows an object at another zoom while a slider is held. It is saved, as one step, by `endZoom`.
    func zoom(_ layer: LayerRef, to scale: Double) { layerTouches.send(LayerTouch(layer: layer, phase: .zoom(scale))) }
    func endZoom(_ layer: LayerRef) { layerTouches.send(LayerTouch(layer: layer, phase: .end)) }
}
