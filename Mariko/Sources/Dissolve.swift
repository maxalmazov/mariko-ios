import Foundation

/// The transition "Dissolve": the next part appears through the previous one.
///
/// Nothing moves on the timeline. Around the cut both parts are drawn: before it the next part already shows the
/// material of its file just before its start, after it the previous part goes on with what follows its end. Where the
/// file has no such material the first or the last frame stands still. Only the picture overlaps, never the sound.
enum Dissolve {
    /// Value of `Clip.trans`.
    static let mode = 5
    /// Length of the source piece that is stretched into a still, seconds: shorter than a frame.
    static let stillLength = 1.0 / 600
    /// Hidden material shorter than this is not used, seconds of the file.
    static let least = 1.0 / 60

    /// How long both parts are seen on each side of the cut; 0: no dissolve there. A part gives at most its half, so two
    /// dissolves never meet inside it.
    static func half(from previous: Clip, to next: Clip) -> Double {
        guard next.trans == mode else { return 0 }
        return max(0, min(next.transDur, previous.duration, next.duration) / 2)
    }

    /// How much of the next part is seen, 0...1.
    static func amount(at time: Double, cut: Double, half: Double) -> Double {
        half > 0 ? Transitions.ease((time - (cut - half)) / (2 * half)) : (time < cut ? 0 : 1)
    }

    /// A stretch of the second picture track.
    struct Piece: Equatable, Sendable {
        /// Seconds from the beginning of the visible stretch, and length on the timeline.
        var offset: Double
        var length: Double
        /// Seconds in the file.
        var source: Double
        var sourceLength: Double
        /// One frame standing still.
        var isStill: Bool
    }

    /// What the next part shows in the `half` seconds before its start.
    /// - Parameter video: when the file has a picture, seconds.
    static func lead(of clip: Clip, half: Double, video: ClosedRange<Double>) -> [Piece] {
        let speed = clip.timeMap.edgeSpeeds.start
        let start = min(max(clip.srcStart, video.lowerBound), video.upperBound)
        let used = usable(start - video.lowerBound, needed: half * speed)
        let played = used / speed
        var out: [Piece] = []
        if half - played > 0.001 {
            let at = min(start - used + stillLength, max(video.lowerBound, video.upperBound - 2 * stillLength))
            out.append(Piece(offset: 0, length: half - played, source: at, sourceLength: stillLength, isStill: true))
        }
        if used > 0 { out.append(Piece(offset: half - played, length: played, source: start - used, sourceLength: used, isStill: false)) }
        return out
    }

    /// What the previous part shows in the `half` seconds after its end.
    static func tail(of clip: Clip, half: Double, video: ClosedRange<Double>) -> [Piece] {
        let speed = clip.timeMap.edgeSpeeds.end
        let end = min(max(clip.srcStart + clip.srcSpan, video.lowerBound), video.upperBound)
        let used = usable(video.upperBound - end, needed: half * speed)
        let played = used / speed
        var out: [Piece] = []
        if used > 0 { out.append(Piece(offset: 0, length: played, source: end, sourceLength: used, isStill: false)) }
        if half - played > 0.001 {
            let at = max(video.lowerBound, end + used - 2 * stillLength)
            out.append(Piece(offset: played, length: half - played, source: at, sourceLength: stillLength, isStill: true))
        }
        return out
    }

    private static func usable(_ available: Double, needed: Double) -> Double {
        let used = min(max(0, available), needed)
        return used < least ? 0 : used
    }
}

extension TimeMap {
    /// Speed of the picture at the start and at the end of the part. Material outside the part plays at these.
    var edgeSpeeds: (start: Double, end: Double) {
        guard let first = curve.first, let last = curve.last else { return (max(0.0001, speed), max(0.0001, speed)) }
        let base = speed * SpeedCurve.lengthFactor(curve)
        return (max(0.0001, base * first), max(0.0001, base * last))
    }

    /// Source time also before the start and after the end of the part, where a dissolve shows it.
    func extendedSource(local t: Double) -> Double {
        if t < 0 { return srcStart + t * edgeSpeeds.start }
        if t > duration { return srcStart + span + (t - duration) * edgeSpeeds.end }
        return source(local: t)
    }
}
