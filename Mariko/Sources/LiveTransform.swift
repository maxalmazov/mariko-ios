import Foundation

/// Position, zoom and angle set with fingers on a text (title or subtitle), and the size steps of the
/// size slider.
enum LiveTransform {
    /// The size under the fingers, before rounding.
    static func size(from start: Double, magnification: Double, in range: ClosedRange<Double>) -> Double {
        min(range.upperBound, max(range.lowerBound, start * magnification))
    }

    /// The size that is drawn and saved.
    static func rounded(_ size: Double) -> Double {
        (size * 10).rounded() / 10
    }

    /// Screen scale that takes the drawn (rounded) size to the size under the fingers.
    static func remainder(of size: Double) -> Double {
        let r = rounded(size)
        return r > 0 ? size / r : 1
    }

    /// The zoom under the fingers: in hundredths (whole percent), within 0.2...`limit`.
    static func zoom(from start: Double, magnification: Double, upTo limit: Double) -> Double {
        let z = min(max(0.2, limit), max(0.2, start * magnification))
        return (z * 100).rounded() / 100
    }

    /// The zoom at which a text is drawn while it is being resized from `start` and is seen at `now`: the picture is only stretched on
    /// the screen, and drawn again, twice as large, before that can be seen.
    static func drawnZoom(from start: Double, now: Double) -> Double {
        let start = max(0.05, start), steps = (log2(max(0.05, now) / start / 1.5)).rounded(.up)
        return start * pow(2, max(0, steps))
    }

    /// The angle after turning by `turn` degrees: within -180...180, whole degrees, snapped to straight near 0.
    static func angle(from start: Double, turn: Double) -> Double {
        var r = (start + turn).truncatingRemainder(dividingBy: 360)
        if r > 180 { r -= 360 }
        if r < -180 { r += 360 }
        if abs(r) < 4 { r = 0 }
        return r.rounded()
    }

    /// The position (percent of the frame) after moving by a translation, kept inside the frame.
    static func position(from start: Double, moved: Double, length: Double) -> Double {
        guard length > 0 else { return start }
        return min(100, max(0, start + moved / length * 100))
    }
}

/// What fingers have done since an object was taken.
///
/// A gesture reports its whole way from the first touch. When the system breaks it off in the middle (a second finger joins, one is
/// lifted, a late end arrives), the object is saved and taken again, and the whole way would be applied to it once more: it would jump
/// to a very large or a very small size. So the first report after taking the object is where its way begins.
struct FingerWay: Equatable {
    private var translation: CGSize?
    private var magnification: Double?
    private var degrees: Double?

    mutating func moved(_ now: CGSize) -> CGSize {
        let from = translation ?? (hypot(now.width, now.height) < Self.nearDrag ? .zero : now)
        translation = from
        return CGSize(width: now.width - from.width, height: now.height - from.height)
    }

    mutating func magnified(_ now: Double) -> Double {
        let from = magnification ?? (abs(now - 1) < Self.nearPinch ? 1 : now)
        magnification = from
        return now / max(0.001, from)
    }

    mutating func turned(_ now: Double) -> Double {
        let from = degrees ?? (abs(now) < Self.nearTurn ? 0 : now)
        degrees = from
        return now - from
    }

    /// The first report of a new gesture is about this small.
    static let nearDrag: CGFloat = 8
    static let nearPinch = 0.03
    static let nearTurn = 3.0
}
