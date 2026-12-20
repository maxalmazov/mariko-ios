import Foundation

/// Size and angle set with two fingers on a text (title or subtitle).
///
/// The text is drawn at the size rounded to 0.1, so the preview shows the real line breaks and stays sharp,
/// and the small remainder is applied as a screen scale, so the text grows smoothly with the fingers and
/// nothing changes when they are lifted.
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
