import Foundation

/// The background noise level of a recording, measured before noise reduction starts.
///
/// The adaptive gate used to start from a fixed, very low level and only follows sounds close to it, so
/// louder background noise was never caught. It now starts from the level measured in the pauses.
enum NoiseFloor {
    /// Where the gate starts when nothing could be measured (peak amplitude).
    static let fallback = 0.001
    /// The gate never treats anything louder than this as noise when nothing was measured.
    static let fallbackCeiling = 0.01
    /// Loudest level that can count as background noise (about -26 dBFS peak).
    private static let loudest = 0.05
    /// Longest stretch of sound read for one measurement, and the pieces it is read in.
    private static let maxSeconds = 120.0, pieceSeconds = 5.0

    /// The noise level (peak amplitude) of a recording from the loudness of its 20 ms windows, or nil when it
    /// has no clear pauses: steady loud speech or music must never be taken for noise.
    static func level(windows db: [Float]) -> Double? {
        // A pause is a quarter of a second without a loud moment. Single quiet windows between syllables
        // are not pauses, so uninterrupted speech has no quiet blocks.
        let size = 12
        let blocks = stride(from: 0, to: db.count - size + 1, by: size).map { i in db[i..<(i + size)].max() ?? 0 }
        guard blocks.count >= 8 else { return nil }
        let sorted = blocks.sorted()
        let quiet = Double(sorted[Int(Double(sorted.count) * 0.1)]), loud = Double(sorted[Int(Double(sorted.count) * 0.9)])
        guard loud - quiet >= 12, quiet < -30 else { return nil }
        // Peaks of noise are about 9 dB above its average level.
        return max(fallback, min(loudest, pow(10, (quiet + 9) / 20)))
    }

    /// Pieces of `span` seconds from `start` to read: everything, or evenly spread samples of a long recording.
    static func pieces(start: Double, span: Double) -> [(from: Double, span: Double)] {
        guard span > maxSeconds else { return [(start, max(0, span))] }
        let count = Int(maxSeconds / pieceSeconds)
        let step = (span - pieceSeconds) / Double(count - 1)
        return (0..<count).map { (start + step * Double($0), pieceSeconds) }
    }

    /// Reads the source and measures its noise level.
    static func measure(_ source: SpeechSource) throws -> Double? {
        var db: [Float] = []
        for p in pieces(start: source.srcStart, span: source.srcSpan) {
            try Task.checkCancellation()
            db += try Recognizer.energy20ms(source, from: p.from, span: p.span).db
        }
        return level(windows: db)
    }
}

/// From `time` (seconds on the audio track) the noise level to start from is `level`; nil: not measured.
struct NoiseStart: Equatable, Sendable {
    var time: Double
    var level: Double?
}

/// Measured noise levels, so a recording is read once, not on every rebuild of the preview.
actor NoiseFloorStore {
    static let shared = NoiseFloorStore()
    static let capacity = 100

    private var levels: [String: Double?] = [:]
    private let measure: @Sendable (SpeechSource) throws -> Double?

    init(measure: @escaping @Sendable (SpeechSource) throws -> Double? = { try NoiseFloor.measure($0) }) {
        self.measure = measure
    }

    /// The noise level of the source range; nil when it has no clear pauses or cannot be read.
    func level(of source: SpeechSource) async throws -> Double? {
        let key = "\(source.url.lastPathComponent)@\(Int(source.srcStart * 10))+\(Int(source.srcSpan * 10))"
        if let known = levels[key] { return known }
        let measure = self.measure
        let work = Task.detached(priority: .userInitiated) { try measure(source) }
        do {
            let level = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
            if levels.count >= Self.capacity { levels.removeAll() }
            levels[key] = .some(level)
            return level
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // Unreadable sound: noise reduction still works from the fixed level.
            return nil
        }
    }

    /// Where the gate starts in every part of the video sound. Parts of one recording share one level,
    /// measured over everything used from it, so cuts do not change how it is cleaned.
    func starts(for parts: [(clip: Clip, start: Double)]) async throws -> [NoiseStart] {
        var ranges: [String: ClosedRange<Double>] = [:]
        for p in parts where p.clip.hasAudio && !p.clip.isPhoto {
            let r = p.clip.srcStart...(p.clip.srcStart + p.clip.srcSpan)
            let old = ranges[p.clip.file] ?? r
            ranges[p.clip.file] = min(old.lowerBound, r.lowerBound)...max(old.upperBound, r.upperBound)
        }
        var out: [NoiseStart] = []
        for p in parts {
            guard let r = ranges[p.clip.file] else { continue }
            let source = SpeechSource(url: p.clip.url, srcStart: r.lowerBound, srcSpan: r.upperBound - r.lowerBound)
            let level = try await level(of: source)
            // A part that continues the same recording does not restart the gate.
            if let last = out.last, last.level == level { continue }
            out.append(NoiseStart(time: p.start, level: level))
        }
        return out
    }
}
