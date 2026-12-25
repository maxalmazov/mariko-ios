import SwiftUI

/// Pinch and turn as one gesture.
///
/// SwiftUI ends the two only together. After a pinch without any turn the turn has never begun, so the end was not
/// reported and the new size was not saved. Here both begin with the second finger, and the end of either one counts.
/// - Parameters:
///   - onChanged: Gets the magnification, 1 at the start, and the turn in degrees, clockwise.
///   - onEnded: Called a moment after a finger is lifted, when no late change can follow. It can be called twice.
@MainActor
func pinchAndTurn(onChanged: @escaping @MainActor (_ magnification: Double?, _ degrees: Double?) -> Void,
                  onEnded: @escaping @MainActor () -> Void) -> some Gesture {
    func end() {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(100))
            onEnded()
        }
    }
    return MagnifyGesture(minimumScaleDelta: 0).onEnded { _ in end() }
        .simultaneously(with: RotateGesture(minimumAngleDelta: .zero).onEnded { _ in end() })
        .onChanged { v in onChanged(v.first.map { Double($0.magnification) }, v.second?.rotation.degrees) }
}
