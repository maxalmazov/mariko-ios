import Combine
import SwiftUI
import UIKit.UIGestureRecognizerSubclass

/// Knows whether a finger is on the screen, and tells when the last one has left it.
///
/// The word of a slider is not enough: the SwiftUI slider of iOS 26 reports its end half a second late and then a new
/// beginning at once, so the screen stayed dark as if the finger were still there.
@MainActor
enum TouchWatch {
    /// Sent once after the last finger is lifted or taken away, when the controls have had their own turn.
    static let lifted = PassthroughSubject<Void, Never>()
    fileprivate(set) static var isTouching = false
}

/// Sees every touch of the window and never recognizes anything, so no other gesture waits for it or fails because of it.
private final class TouchObserver: UIGestureRecognizer {
    private var fingers = Set<UITouch>()

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        fingers.formUnion(touches)
        TouchWatch.isTouching = true
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { lift(touches) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { lift(touches) }

    override func canPrevent(_ other: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }

    override func reset() {
        super.reset()
        fingers = []
    }

    private func lift(_ touches: Set<UITouch>) {
        fingers.subtract(touches)
        guard fingers.isEmpty else { return }
        state = .failed
        TouchWatch.isTouching = false
        DispatchQueue.main.async { TouchWatch.lifted.send() }
    }
}

/// Puts the observer on the window it stands in.
private struct TouchWatchView: UIViewRepresentable {
    final class Holder: UIView {
        private let observer = TouchObserver()

        override func didMoveToWindow() {
            super.didMoveToWindow()
            observer.view?.removeGestureRecognizer(observer)
            observer.cancelsTouchesInView = false
            observer.delaysTouchesEnded = false
            window?.addGestureRecognizer(observer)
        }
    }

    func makeUIView(context: Context) -> Holder {
        let v = Holder()
        v.isUserInteractionEnabled = false
        return v
    }

    func updateUIView(_ view: Holder, context: Context) {}
}

extension View {
    /// Calls `perform` when no finger is on the screen any more: at once when it is lifted, and also a moment after the last change of
    /// `value`, because a slider can bring it after the finger has left. It can be called more than once.
    func whenReleased<V: Equatable>(_ value: V, perform: @escaping @MainActor () -> Void) -> some View {
        onReceive(TouchWatch.lifted) { perform() }
            .task(id: value) {
                try? await Task.sleep(for: .milliseconds(700))
                if !Task.isCancelled, !TouchWatch.isTouching { perform() }
            }
    }

    /// Watches the fingers on the window of this view; `TouchWatch.lifted` tells about them.
    func watchesTouches() -> some View { background(TouchWatchView().accessibilityHidden(true)) }
}
