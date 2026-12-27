import AVFoundation
import CoreGraphics
import Foundation

// All times are seconds (Double). Times inside a clip (cues, duration) count from the start
// of the clip's SEGMENT on the timeline, not from the start of the source file.

/// One subtitle line. When word timings are known, the spoken word can be highlighted.
struct Cue: Codable, Identifiable, Equatable {
    var id = UUID()
    var start: Double
    var end: Double
    var text: String
    /// Start of each word (nil means the timing is estimated from word lengths).
    var wordStarts: [Double]?
    /// Key words, in the order of the text (see `WordMarks.swift`).
    var marks: [WordMark] = []

    init(start: Double, end: Double, text: String, wordStarts: [Double]? = nil, marks: [WordMark] = []) {
        self.start = start
        self.end = end
        self.text = text
        self.wordStarts = wordStarts
        self.marks = marks
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        start = try c.decode(Double.self, forKey: .start)
        end = try c.decode(Double.self, forKey: .end)
        text = try c.decode(String.self, forKey: .text)
        wordStarts = try c.decodeIfPresent([Double].self, forKey: .wordStarts)
        marks = try c.decodeIfPresent([WordMark].self, forKey: .marks) ?? []
    }

    static func words(in text: String) -> [String] {
        text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
    }

    /// Real word starts if the word count still matches, otherwise spread by word length.
    func resolvedWordStarts() -> [Double] {
        let w = Cue.words(in: text)
        if w.isEmpty { return [] }
        if let ws = wordStarts, ws.count == w.count { return ws }
        let total = w.reduce(0) { $0 + max(1, $1.count) }
        let span = max(0.000001, end - start)
        var cum = 0
        var r: [Double] = []
        for word in w {
            r.append(start + span * Double(cum) / Double(total))
            cum += max(1, word.count)
        }
        return r
    }

    /// Index of the word being spoken at `t` (before the first word: the first one); -1 if no words.
    func activeWordIndex(at t: Double) -> Int {
        let ws = resolvedWordStarts()
        if ws.isEmpty { return -1 }
        var idx = 0
        for (i, s) in ws.enumerated() where s <= t { idx = i }
        return idx
    }

    /// This line followed by `next`: one line over both times; word timings are kept when both have them.
    func merged(with next: Cue) -> Cue {
        let a = Cue.words(in: text), b = Cue.words(in: next.text)
        var ws: [Double]? = nil
        if let x = wordStarts, let y = next.wordStarts, x.count == a.count, y.count == b.count { ws = x + y }
        let joined = [text, next.text].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: " ")
        var c = Cue(start: min(start, next.start), end: max(end, next.end), text: joined, wordStarts: ws, marks: marksJoined(with: next))
        c.id = id
        return c
    }

    mutating func shift(by d: Double) {
        start += d
        end += d
        if let ws = wordStarts { wordStarts = ws.map { $0 + d } }
    }

    func shifted(by d: Double) -> Cue {
        var c = self
        c.id = UUID()
        c.shift(by: d)
        return c
    }

    /// The same line moved by `delta` seconds as a whole, but never outside `bounds` (neighbors or the owner length).
    func moved(by delta: Double, within bounds: ClosedRange<Double>) -> Cue {
        let low = bounds.lowerBound - start
        let high = bounds.upperBound - end
        let d = low > high ? low : max(low, min(high, delta))
        var c = self
        c.shift(by: d)
        return c
    }

    mutating func clampWordStarts() {
        guard let ws = wordStarts else { return }
        wordStarts = ws.map { max(start, min(end - 0.000001, $0)) }
    }

    /// Splits after word k: self keeps the first part (until `at`), the second part is returned.
    mutating func split(afterWord k: Int, at: Double) -> Cue {
        let w = Cue.words(in: text)
        let ws = resolvedWordStarts()
        let a = w.prefix(k).joined(separator: " ")
        let b = w.dropFirst(k).joined(separator: " ")
        var tail = Cue(start: at, end: end, text: b)
        if ws.count == w.count {
            tail.wordStarts = Array(ws.dropFirst(k))
            wordStarts = Array(ws.prefix(k))
        } else {
            wordStarts = nil
        }
        (marks, tail.marks) = marksSplit(afterWord: k)
        text = a
        end = at
        return tail
    }
}

/// A video segment on the timeline.
struct Clip: Codable, Identifiable, Equatable {
    var id = UUID()
    /// File name inside the media folder.
    var file: String
    var name: String
    /// Length of the segment on the timeline.
    var duration: Double
    /// Where the segment starts in the source file.
    var srcStart: Double
    /// Full length of the source file.
    var srcDuration: Double
    /// Frame size after rotation.
    var dispW: Double
    var dispH: Double
    var hasAudio: Bool
    /// 0.25...10: timeline length = source length / speed.
    var speed: Double = 1
    var cues: [Cue] = []
    /// Color or style filter (see Filters) and its strength 0...100.
    var filter = 0
    var filterPct: Double = 100
    /// Transition before this part (see Transitions) and its length.
    var trans = 0
    var transDur: Double = 0.5
    /// Visible part of the frame, fractions of the rotated frame (left, top, right, bottom).
    var cropL: Double = 0, cropT: Double = 0, cropR: Double = 1, cropB: Double = 1
    /// A photo part (`file` is an image; see `PhotoMotion`) instead of a video.
    var isPhoto = false
    /// Photo: cover the frame (true) or show the whole photo (false).
    var photoFill = true
    /// Photo: preset of the motion (`PhotoMotion.names`) and its length (nil: the whole part).
    var photoMotion = 0
    var photoMotionDuration: Double?
    /// Photo: zoom and view keys, times from the part start.
    var keys: [MotionKey] = []
    /// Sound of this part, % of the video sound volume (0...100).
    var volPct: Double = 100
    /// Relative speeds along the part (see `SpeedCurve`); empty: constant `speed`.
    var speedCurve: [Double] = []
    /// Color correction, mask and shake correction of the picture.
    var color = ColorAdjust()
    var mask = VideoMask()
    var stabilization: [StabKey] = []
    var stabStrength: Double = 0.8
    /// Face-following window for a 9:16 frame (source times), whether it is used, and a manual shift.
    var reframe: [ReframeKey] = []
    /// The faces the path was made from, in fractions of the whole frame: the path is made again from them when
    /// the crop changes. Empty in projects saved before 1.0.23.
    var faces: [FaceSample] = []
    var reframeOn = false
    var reframeOffset: Double = 0
    /// Volume points of the part's sound, in seconds of the source file (see `ClipVolume.swift`).
    var volumeKeys: [VolumeKey] = []
    /// Zoom points of a video part, in seconds of the source file (see `ZoomPoints.swift`).
    var zoomKeys: [ZoomKey] = []
    /// Background of this part only; nil: the one of the project.
    var backdrop: Backdrop?
    /// Freeze frames of a zoomed part: the crop (left, top, right, bottom) without the zoom, for the background.
    var stillCrop: [Double]?

    init(file: String, name: String, duration: Double, srcStart: Double, srcDuration: Double,
         dispW: Double, dispH: Double, hasAudio: Bool) {
        self.file = file
        self.name = name
        self.duration = duration
        self.srcStart = srcStart
        self.srcDuration = srcDuration
        self.dispW = dispW
        self.dispH = dispH
        self.hasAudio = hasAudio
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        file = try c.decode(String.self, forKey: .file)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        duration = try c.decode(Double.self, forKey: .duration)
        srcStart = try c.decodeIfPresent(Double.self, forKey: .srcStart) ?? 0
        srcDuration = try c.decode(Double.self, forKey: .srcDuration)
        dispW = try c.decode(Double.self, forKey: .dispW)
        dispH = try c.decode(Double.self, forKey: .dispH)
        hasAudio = try c.decodeIfPresent(Bool.self, forKey: .hasAudio) ?? true
        speed = try c.decodeIfPresent(Double.self, forKey: .speed) ?? 1
        cues = try c.decodeIfPresent([Cue].self, forKey: .cues) ?? []
        filter = try c.decodeIfPresent(Int.self, forKey: .filter) ?? 0
        filterPct = try c.decodeIfPresent(Double.self, forKey: .filterPct) ?? 100
        trans = try c.decodeIfPresent(Int.self, forKey: .trans) ?? 0
        transDur = try c.decodeIfPresent(Double.self, forKey: .transDur) ?? 0.5
        cropL = try c.decodeIfPresent(Double.self, forKey: .cropL) ?? 0
        cropT = try c.decodeIfPresent(Double.self, forKey: .cropT) ?? 0
        cropR = try c.decodeIfPresent(Double.self, forKey: .cropR) ?? 1
        cropB = try c.decodeIfPresent(Double.self, forKey: .cropB) ?? 1
        isPhoto = try c.decodeIfPresent(Bool.self, forKey: .isPhoto) ?? false
        photoFill = try c.decodeIfPresent(Bool.self, forKey: .photoFill) ?? true
        photoMotion = try c.decodeIfPresent(Int.self, forKey: .photoMotion) ?? 0
        photoMotionDuration = try c.decodeIfPresent(Double.self, forKey: .photoMotionDuration)
        keys = try c.decodeIfPresent([MotionKey].self, forKey: .keys) ?? []
        reframe = try c.decodeIfPresent([ReframeKey].self, forKey: .reframe) ?? []
        faces = try c.decodeIfPresent([FaceSample].self, forKey: .faces) ?? []
        reframeOn = try c.decodeIfPresent(Bool.self, forKey: .reframeOn) ?? false
        reframeOffset = try c.decodeIfPresent(Double.self, forKey: .reframeOffset) ?? 0
        volPct = try c.decodeIfPresent(Double.self, forKey: .volPct) ?? 100
        speedCurve = try c.decodeIfPresent([Double].self, forKey: .speedCurve) ?? []
        color = try c.decodeIfPresent(ColorAdjust.self, forKey: .color) ?? ColorAdjust()
        mask = try c.decodeIfPresent(VideoMask.self, forKey: .mask) ?? VideoMask()
        stabilization = try c.decodeIfPresent([StabKey].self, forKey: .stabilization) ?? []
        stabStrength = try c.decodeIfPresent(Double.self, forKey: .stabStrength) ?? 0.8
        volumeKeys = try c.decodeIfPresent([VolumeKey].self, forKey: .volumeKeys) ?? []
        zoomKeys = try c.decodeIfPresent([ZoomKey].self, forKey: .zoomKeys) ?? []
        backdrop = try c.decodeIfPresent(Backdrop.self, forKey: .backdrop)
        stillCrop = try c.decodeIfPresent([Double].self, forKey: .stillCrop)
    }

    var hasCrop: Bool { cropL > 0.001 || cropT > 0.001 || cropR < 0.999 || cropB < 0.999 }
    /// The visible part of the frame, fractions from its top-left corner.
    var cropRect: CGRect {
        CGRect(x: cropL, y: cropT, width: max(0.001, cropR - cropL), height: max(0.001, cropB - cropT))
    }
    /// Frame size after cropping.
    var effW: Double { max(2, ((cropR - cropL) * dispW).rounded()) }
    var effH: Double { max(2, ((cropB - cropT) * dispH).rounded()) }

    var url: URL { MediaStore.url(for: file) }
    /// How much of the source file the segment covers.
    var srcSpan: Double { duration * speed }

    /// Splits the segment: self becomes the first part, the second part is returned.
    mutating func split(at local: Double) -> Clip {
        var n = self
        n.id = UUID()
        let map = timeMap
        let cut = map.sourceOffset(local: local)
        n.srcStart = srcStart + cut
        n.duration = duration - local
        if speedCurve.count >= 2 {
            // Each half keeps its piece of the curve; its average speed follows from its lengths.
            let x = cut / max(0.0001, srcSpan)
            let span = srcSpan
            n.speedCurve = SpeedCurve.slice(speedCurve, from: x, to: 1)
            n.speed = (span - cut) / max(0.0001, n.duration)
            speedCurve = SpeedCurve.slice(speedCurve, from: 0, to: x)
            speed = cut / max(0.0001, local)
        }
        var head: [Cue] = []
        var tail: [Cue] = []
        for q in cues {
            if q.end <= local {
                head.append(q)
            } else if q.start >= local {
                tail.append(q.shifted(by: -local))
            } else {
                // A cue on the boundary stays in both parts.
                var t = q.shifted(by: -local)
                t.start = 0
                var h = q
                h.end = local
                head.append(h)
                tail.append(t)
            }
        }
        cues = head
        n.cues = tail
        // Both halves keep the keys around the cut, even those now outside their length: the eased curve
        // between two keys then stays the same curve, so the motion goes on without a jump or a stop.
        n.keys = Motion.keys(keys, in: local...Double.infinity).map { var k = $0; k.t -= local; return k }
        keys = Motion.keys(keys, in: -Double.infinity...local)
        // The transition stays before the first part only.
        n.trans = 0
        duration = local
        return n
    }

    /// Changes the speed; the source range stays, so the length and cues are rescaled.
    mutating func setSpeed(_ newSpeed: Double) {
        // A photo has no speed: its length is set directly.
        if isPhoto { return }
        let ns = SpeedFmt.clamped(newSpeed)
        if speedCurve.count >= 2 {
            // With a curve, the speed is its base: the shape stays.
            setSpeedCurve(speedCurve, base: ns)
            return
        }
        let k = speed / ns
        duration *= k
        for i in cues.indices {
            cues[i].start *= k
            cues[i].end *= k
            if let ws = cues[i].wordStarts { cues[i].wordStarts = ws.map { $0 * k } }
        }
        speed = ns
    }

    /// New segment bounds in the source; cues move together with the start.
    mutating func trim(srcStart newStart: Double, duration newDuration: Double) {
        let shift = (newStart - srcStart) / speed
        srcStart = newStart
        duration = newDuration
        if shift != 0 { for i in cues.indices { cues[i].shift(by: -shift) } }
        cues.removeAll { $0.end <= 0 || $0.start >= duration }
        for i in cues.indices {
            cues[i].start = max(0, cues[i].start)
            cues[i].end = min(duration, cues[i].end)
            cues[i].clampWordStarts()
        }
    }
}

/// Sound processing applied to a track: 0 none, 1 clean voice, 2 level loudness, 3 more bass, 4 brighter.
enum AudioFxKind {
    static let names = ["No processing", "Clean voice", "Level loudness", "More bass", "Brighter"]
    static let descriptions = ["As is", "Removes hum and noise between words", "Even loudness without dips",
                               "Denser low frequencies", "Cleaner high frequencies"]
}

/// An audio track on top of the video: music or a recorded voice.
struct AudioTrack: Codable, Identifiable, Equatable {
    var id = UUID()
    var file: String
    var name: String
    /// Recorded with the microphone.
    var voice = false
    /// Where it starts on the timeline.
    var start: Double = 0
    /// How long it plays (one pass, before looping).
    var duration: Double
    /// Where playback starts in the file, and the file length.
    var srcStart: Double = 0
    var srcDuration: Double
    /// 0...200
    var volPct: Double = 100
    /// Mute the video sound while this track plays.
    var muteVideo = false
    /// Start again after the end (until the end of the video).
    var loop = false
    /// Show this track's subtitles instead of the video's where it plays.
    var subs = false
    /// Track subtitles, time from the track start.
    var cues: [Cue] = []
    var fx = 0
    /// Ducking: lower this track while someone speaks (see `Ducking`).
    var duck = false
    /// Volume during speech, in % of `volPct`.
    var duckLevelPct: Double = 25
    /// Seconds to fade down before speech and back up after it.
    var duckAttack: Double = 0.25
    var duckRelease: Double = 0.6
    /// 0...1: how readily speech lowers the music (higher: short words count, short gaps stay lowered).
    var duckSensitivity: Double = 0.5
    /// Seconds of fade at the start and at the end of the track.
    var fadeIn: Double = 0
    var fadeOut: Double = 0
    /// Volume keyframes (time from the track start, % of `volPct`); empty: constant volume.
    var volumeKeys: [VolumeKey] = []
    /// Equalizer: low, mid, high gain in dB (-12...12).
    var eq = EQ()
    /// 0...1: lowers steady background noise between sounds (an adaptive gate).
    var noiseReduction: Double = 0

    init(file: String, name: String, duration: Double) {
        self.file = file
        self.name = name
        self.duration = duration
        self.srcDuration = duration
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        file = try c.decode(String.self, forKey: .file)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        voice = try c.decodeIfPresent(Bool.self, forKey: .voice) ?? false
        start = try c.decodeIfPresent(Double.self, forKey: .start) ?? 0
        duration = try c.decode(Double.self, forKey: .duration)
        srcStart = try c.decodeIfPresent(Double.self, forKey: .srcStart) ?? 0
        // Projects saved before trimming: the track was the whole file.
        srcDuration = try c.decodeIfPresent(Double.self, forKey: .srcDuration) ?? duration
        volPct = try c.decodeIfPresent(Double.self, forKey: .volPct) ?? 100
        muteVideo = try c.decodeIfPresent(Bool.self, forKey: .muteVideo) ?? false
        loop = try c.decodeIfPresent(Bool.self, forKey: .loop) ?? false
        subs = try c.decodeIfPresent(Bool.self, forKey: .subs) ?? false
        cues = try c.decodeIfPresent([Cue].self, forKey: .cues) ?? []
        fx = try c.decodeIfPresent(Int.self, forKey: .fx) ?? 0
        duck = try c.decodeIfPresent(Bool.self, forKey: .duck) ?? false
        duckLevelPct = try c.decodeIfPresent(Double.self, forKey: .duckLevelPct) ?? 25
        duckAttack = try c.decodeIfPresent(Double.self, forKey: .duckAttack) ?? 0.25
        duckRelease = try c.decodeIfPresent(Double.self, forKey: .duckRelease) ?? 0.6
        duckSensitivity = try c.decodeIfPresent(Double.self, forKey: .duckSensitivity) ?? 0.5
        fadeIn = try c.decodeIfPresent(Double.self, forKey: .fadeIn) ?? 0
        fadeOut = try c.decodeIfPresent(Double.self, forKey: .fadeOut) ?? 0
        volumeKeys = try c.decodeIfPresent([VolumeKey].self, forKey: .volumeKeys) ?? []
        eq = try c.decodeIfPresent(EQ.self, forKey: .eq) ?? EQ()
        noiseReduction = try c.decodeIfPresent(Double.self, forKey: .noiseReduction) ?? 0
    }

    var url: URL { MediaStore.url(for: file) }

    /// Where the track ends on the timeline.
    func end(total: Double) -> Double { loop ? max(start + duration, total) : start + duration }

    /// The shortest track that can be left after trimming, in seconds.
    static let minimumDuration = 0.3

    /// Moves the left edge by `delta` seconds, keeping the right edge in place; subtitles stay on their words.
    mutating func trimStart(by delta: Double) {
        let d = max(-min(srcStart, start), min(duration - Self.minimumDuration, delta))
        start += d
        srcStart += d
        duration -= d
        // The points stay on the sound; those before the new start still shape the volume after it.
        volumeKeys = volumeKeys.map { VolumeKey(t: $0.t - d, pct: $0.pct) }
        cues = cues.compactMap { cue in
            var q = cue.shifted(by: -d)
            q.id = cue.id
            guard q.end > 0, q.start < duration else { return nil }
            q.start = max(0, q.start)
            q.end = min(duration, q.end)
            q.clampWordStarts()
            return q
        }
    }

    /// Moves the right edge by `delta` seconds, within the file.
    mutating func trimEnd(by delta: Double) {
        let longest = max(Self.minimumDuration, srcDuration - srcStart)
        duration = max(Self.minimumDuration, min(longest, duration + delta))
        cues = cues.filter { $0.start < duration }.map { cue in
            var q = cue
            q.end = min(duration, q.end)
            q.clampWordStarts()
            return q
        }
    }
}

/// One moment of a keyframe motion (stickers and windows): position, size, rotation and opacity.
struct MotionKey: Codable, Equatable {
    var t: Double
    var cx: Double, cy: Double, scale: Double, rot: Double, alpha: Double
}

/// What a moving object looks like at one moment.
struct MotionState: Equatable {
    var cx: Double, cy: Double, scale: Double, rot: Double, alpha: Double
}

enum Motion {
    private static func smooth(_ t: Double) -> Double { t * t * (3 - 2 * t) }

    /// The state at `t` between sorted `keys` (smoothly); `fallback` when there are no keys.
    static func state(of keys: [MotionKey], at t: Double, fallback: MotionState) -> MotionState {
        guard let first = keys.first, let last = keys.last else { return fallback }
        func state(_ k: MotionKey) -> MotionState { MotionState(cx: k.cx, cy: k.cy, scale: k.scale, rot: k.rot, alpha: k.alpha) }
        if t <= first.t { return state(first) }
        if t >= last.t { return state(last) }
        for i in 0..<(keys.count - 1) {
            let p = keys[i], q = keys[i + 1]
            if t >= p.t && t <= q.t {
                let f = smooth((t - p.t) / max(0.001, q.t - p.t))
                return MotionState(cx: p.cx + (q.cx - p.cx) * f, cy: p.cy + (q.cy - p.cy) * f, scale: p.scale + (q.scale - p.scale) * f,
                                   rot: p.rot + (q.rot - p.rot) * f, alpha: p.alpha + (q.alpha - p.alpha) * f)
            }
        }
        return state(last)
    }

    /// The keys that decide the state during `range`: those inside it and the nearest one on each side.
    static func keys(_ keys: [MotionKey], in range: ClosedRange<Double>) -> [MotionKey] {
        let first = keys.lastIndex { $0.t <= range.lowerBound } ?? 0
        let last = keys.firstIndex { $0.t >= range.upperBound } ?? keys.count - 1
        return first <= last ? Array(keys[first...last]) : []
    }

    /// Writes `state` as a key at `t` (clamped to 0...length); a key closer than 0.1 s is updated instead.
    static func setting(_ state: MotionState, at t: Double, in keys: [MotionKey], length: Double) -> [MotionKey] {
        let time = max(0, min(max(0, length), t))
        var out = keys
        if let i = out.firstIndex(where: { abs($0.t - time) < 0.1 }) {
            out[i] = MotionKey(t: out[i].t, cx: state.cx, cy: state.cy, scale: state.scale, rot: state.rot, alpha: state.alpha)
        } else {
            out.append(MotionKey(t: time, cx: state.cx, cy: state.cy, scale: state.scale, rot: state.rot, alpha: state.alpha))
            out.sort { $0.t < $1.t }
        }
        return out
    }

    /// Ready-made motions from the start: 0 fly in from the left, 1 from the right, 2 float up, 3 zoom in, 4 blink.
    static func preset(_ kind: Int, for state: MotionState, length: Double) -> [MotionKey] {
        let d = min(0.9, max(0.2, length / 2))
        var a = MotionKey(t: 0, cx: state.cx, cy: state.cy, scale: state.scale, rot: state.rot, alpha: 1)
        var b = a
        b.t = d
        switch kind {
        case 0: a.cx = -0.2
        case 1: a.cx = 1.2
        case 2: a.cy = min(1.2, state.cy + 0.35); a.alpha = 0
        case 3: a.scale = state.scale * 0.3; a.alpha = 0
        default:
            a.alpha = 0
            var c = a
            c.t = d * 2
            c.alpha = 0.2
            return length > d * 3 ? [a, b, c] : [a, b]
        }
        return [a, b]
    }
}

/// A second video in a small window over the main one ("Overlay").
struct OverlayItem: Codable, Identifiable, Equatable {
    /// Color correction, green screen removal and mask of the window picture.
    var color = ColorAdjust()
    var chroma = ChromaKey()
    var mask = VideoMask()
    var id = UUID()
    var file: String
    var name: String
    /// Where it starts on the timeline and how long it plays there.
    var start: Double = 0
    var duration: Double
    /// Where it starts in the source file, and the source length.
    var srcStart: Double = 0
    var srcDuration: Double
    var dispW: Double
    var dispH: Double
    var hasAudio: Bool
    /// `file` is a picture: it has no length of its own, no speed and no sound. Projects from before do not have it.
    var isPhoto = false
    /// Window center (fractions of the frame), width (fraction of the frame width), rotation and opacity.
    var cx: Double = 0.72
    var cy: Double = 0.3
    var scale: Double = 0.4
    var rot: Double = 0
    var alpha: Double = 1
    /// 0 rectangle, 1 rounded, 2 circle.
    var shape = 1
    var volPct: Double = 100
    var muteVideo = false
    var filter = 0
    var filterPct: Double = 100
    /// 0.25...10: timeline length = source length / speed.
    var speed: Double = 1
    /// Visible part of the window video, fractions of the rotated frame (left, top, right, bottom).
    var cropL: Double = 0, cropT: Double = 0, cropR: Double = 1, cropB: Double = 1
    /// Keyframe motion, times from the window start.
    var keys: [MotionKey] = []

    init(file: String, name: String, duration: Double, srcDuration: Double, dispW: Double, dispH: Double, hasAudio: Bool) {
        self.file = file
        self.name = name
        self.duration = duration
        self.srcDuration = srcDuration
        self.dispW = dispW
        self.dispH = dispH
        self.hasAudio = hasAudio
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        file = try c.decode(String.self, forKey: .file)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        start = try c.decodeIfPresent(Double.self, forKey: .start) ?? 0
        duration = try c.decode(Double.self, forKey: .duration)
        srcStart = try c.decodeIfPresent(Double.self, forKey: .srcStart) ?? 0
        srcDuration = try c.decode(Double.self, forKey: .srcDuration)
        dispW = try c.decode(Double.self, forKey: .dispW)
        dispH = try c.decode(Double.self, forKey: .dispH)
        hasAudio = try c.decodeIfPresent(Bool.self, forKey: .hasAudio) ?? false
        isPhoto = try c.decodeIfPresent(Bool.self, forKey: .isPhoto) ?? false
        cx = try c.decodeIfPresent(Double.self, forKey: .cx) ?? 0.72
        cy = try c.decodeIfPresent(Double.self, forKey: .cy) ?? 0.3
        scale = try c.decodeIfPresent(Double.self, forKey: .scale) ?? 0.4
        rot = try c.decodeIfPresent(Double.self, forKey: .rot) ?? 0
        alpha = try c.decodeIfPresent(Double.self, forKey: .alpha) ?? 1
        shape = try c.decodeIfPresent(Int.self, forKey: .shape) ?? 1
        volPct = try c.decodeIfPresent(Double.self, forKey: .volPct) ?? 100
        muteVideo = try c.decodeIfPresent(Bool.self, forKey: .muteVideo) ?? false
        filter = try c.decodeIfPresent(Int.self, forKey: .filter) ?? 0
        filterPct = try c.decodeIfPresent(Double.self, forKey: .filterPct) ?? 100
        speed = try c.decodeIfPresent(Double.self, forKey: .speed) ?? 1
        cropL = try c.decodeIfPresent(Double.self, forKey: .cropL) ?? 0
        cropT = try c.decodeIfPresent(Double.self, forKey: .cropT) ?? 0
        cropR = try c.decodeIfPresent(Double.self, forKey: .cropR) ?? 1
        cropB = try c.decodeIfPresent(Double.self, forKey: .cropB) ?? 1
        color = try c.decodeIfPresent(ColorAdjust.self, forKey: .color) ?? ColorAdjust()
        chroma = try c.decodeIfPresent(ChromaKey.self, forKey: .chroma) ?? ChromaKey()
        mask = try c.decodeIfPresent(VideoMask.self, forKey: .mask) ?? VideoMask()
        keys = try c.decodeIfPresent([MotionKey].self, forKey: .keys) ?? []
    }

    var url: URL { MediaStore.url(for: file) }
    var end: Double { start + duration }
    var hasCrop: Bool { cropL > 0.001 || cropT > 0.001 || cropR < 0.999 || cropB < 0.999 }
    /// Window video size after cropping.
    var effW: Double { max(2, ((cropR - cropL) * dispW).rounded()) }
    var effH: Double { max(2, ((cropB - cropT) * dispH).rounded()) }
    /// How much of the source the window covers.
    var srcSpan: Double { duration * speed }

    /// The shortest window that can be left after trimming, in seconds.
    static let minimumDuration = 0.3

    /// Position, size, rotation and opacity at `t` seconds from the window start (keyframes, or the fixed values).
    func motionState(at t: Double) -> MotionState {
        Motion.state(of: keys, at: t, fallback: MotionState(cx: cx, cy: cy, scale: scale, rot: rot, alpha: alpha))
    }

    /// The fields become what is shown at `t` (before a gesture changes them).
    mutating func applyMotion(at t: Double) {
        guard !keys.isEmpty else { return }
        let s = motionState(at: t)
        cx = s.cx
        cy = s.cy
        scale = s.scale
        rot = s.rot
        alpha = s.alpha
    }

    /// Writes the current fields as a key at `t`.
    mutating func setKey(at t: Double) {
        keys = Motion.setting(MotionState(cx: cx, cy: cy, scale: scale, rot: rot, alpha: alpha), at: t, in: keys, length: duration)
    }

    func hasKey(near t: Double) -> Bool { keys.contains { abs($0.t - t) < 0.1 } }
    mutating func removeKey(near t: Double) { keys.removeAll { abs($0.t - t) < 0.1 } }

    /// Moves the left edge by `delta` timeline seconds, keeping the right edge in place: the window starts later
    /// (or earlier) both on the timeline and in its source file.
    mutating func trimStart(by delta: Double) {
        let d = max(-min(srcStart / speed, start), min(duration - Self.minimumDuration, delta))
        start += d
        srcStart += d * speed
        duration -= d
        keys = keys.map { var k = $0; k.t -= d; return k }.filter { $0.t >= -0.001 && $0.t <= duration + 0.001 }
    }

    /// Moves the right edge by `delta` seconds, within the source file and the timeline.
    mutating func trimEnd(by delta: Double, timelineLength: Double) {
        let longest = max(Self.minimumDuration, min((srcDuration - srcStart) / speed, timelineLength - start))
        duration = max(Self.minimumDuration, min(longest, duration + delta))
        keys = keys.filter { $0.t <= duration + 0.001 }
    }

    /// Changes the speed: the covered source stays, so the window gets longer or shorter (within the timeline).
    mutating func setSpeed(_ newSpeed: Double, timelineLength: Double) {
        let ns = SpeedFmt.clamped(newSpeed)
        let span = srcSpan
        let k = speed / ns
        speed = ns
        duration = max(Self.minimumDuration, min(span / ns, timelineLength - start))
        keys = keys.map { var key = $0; key.t *= k; return key }.filter { $0.t <= duration + 0.001 }
    }
}

/// Video filters: color ones are 4x5 matrices (rows R, G, B, A; offsets 0...255), styles are drawn by Core Image.
enum Filters {
    static let styleBase = 100
    static let colorNames = ["Original", "Vivid", "Warm", "Cool", "B&W", "Noir", "Sepia", "Vintage", "Cinema",
                             "Faded", "Soft", "Golden hour", "Pastel", "Polaroid", "Sunset", "Arctic", "Neon", "Negative", "Cyberpunk"]
    static let styleNames = ["Anime", "Comic", "", "", "", "Sketch", "", "Pop art", "Neon outline", "Watercolor", "Oil", "Glitch", "Emboss", "Duotone", "Manga"]
    static let styleIcons = ["🎌", "💥", "", "", "", "✏️", "", "🎨", "💡", "🖌️", "🖼️", "📺", "🗿", "🌗", "📖"]
    static let stylizedIDs = [101, 105, 107, 108, 109, 110, 111, 112, 113, 114]

    static func isStyle(_ id: Int) -> Bool { id >= styleBase }

    static func name(_ id: Int) -> String {
        isStyle(id) ? styleNames[min(styleNames.count - 1, id - styleBase)] : colorNames[max(0, min(colorNames.count - 1, id))]
    }

    typealias M = [Double]
    static let identity: M = [1, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 1, 0]

    /// a after b (b is applied first).
    static func mul(_ a: M, _ b: M) -> M {
        var r = M(repeating: 0, count: 20)
        for i in 0..<4 {
            for j in 0..<5 {
                var v = 0.0
                for k in 0..<4 { v += a[i * 5 + k] * b[k * 5 + j] }
                if j == 4 { v += a[i * 5 + 4] }
                r[i * 5 + j] = v
            }
        }
        return r
    }

    static func sat(_ s: Double) -> M {
        let lr = 0.2126, lg = 0.7152, lb = 0.0722
        return [lr * (1 - s) + s, lg * (1 - s), lb * (1 - s), 0, 0,
                lr * (1 - s), lg * (1 - s) + s, lb * (1 - s), 0, 0,
                lr * (1 - s), lg * (1 - s), lb * (1 - s) + s, 0, 0,
                0, 0, 0, 1, 0]
    }

    static func contrast(_ c: Double, _ b: Double) -> M {
        let t = (0.5 * (1 - c) + b) * 255
        return [c, 0, 0, 0, t, 0, c, 0, 0, t, 0, 0, c, 0, t, 0, 0, 0, 1, 0]
    }

    static func gain(_ r: Double, _ g: Double, _ b: Double, _ dr: Double, _ dg: Double, _ db: Double) -> M {
        [r, 0, 0, 0, dr, 0, g, 0, 0, dg, 0, 0, b, 0, db, 0, 0, 0, 1, 0]
    }

    /// Applied left to right.
    static func chain(_ ms: M...) -> M { ms.reduce(identity) { mul($1, $0) } }

    static let sepia: M = [0.393, 0.769, 0.189, 0, 0, 0.349, 0.686, 0.168, 0, 0, 0.272, 0.534, 0.131, 0, 0, 0, 0, 0, 1, 0]

    static func mix(_ a: M, _ b: M, _ t: Double) -> M { (0..<20).map { a[$0] * (1 - t) + b[$0] * t } }

    static func matrix(_ id: Int) -> M {
        switch id {
        case 1: return chain(sat(1.35), contrast(1.1, 0.01))
        case 2: return chain(gain(1.08, 1.0, 0.9, 4, 0, -4), sat(1.05))
        case 3: return chain(gain(0.92, 1.0, 1.1, -4, 0, 5), sat(1.02))
        case 4: return sat(0)
        case 5: return chain(sat(0), contrast(1.4, -0.04))
        case 6: return sepia
        case 7: return chain(mix(identity, sepia, 0.45), sat(0.8), contrast(0.94, 0.03))
        case 8: return chain(contrast(1.15, -0.01), gain(1.05, 0.99, 0.96, -2, 0, 8), sat(1.1))
        case 9: return chain(sat(0.82), contrast(0.82, 0.07))
        case 10: return chain(sat(0.95), contrast(0.9, 0.035))
        case 11: return chain(gain(1.14, 1.03, 0.84, 4, 0, -2), sat(1.18), contrast(1.05, 0.01))
        case 12: return chain(sat(0.78), contrast(0.78, 0.1))
        case 13: return chain(contrast(1.1, 0.03), gain(1.05, 1.0, 0.93, 3, 3, 6), sat(0.88))
        case 14: return chain(gain(1.2, 0.95, 0.88, 6, -2, 8), sat(1.15), contrast(1.05, 0))
        case 15: return chain(gain(0.9, 1.04, 1.18, -3, 2, 6), sat(0.9))
        case 16: return chain(gain(1.1, 0.88, 1.28, 0, -4, 6), sat(1.4), contrast(1.2, -0.02))
        case 17: return [-1, 0, 0, 0, 255, 0, -1, 0, 0, 255, 0, 0, -1, 0, 255, 0, 0, 0, 1, 0]
        case 18: return chain(contrast(1.2, -0.03), gain(1.1, 0.85, 1.3, 0, -6, 12), sat(1.35))
        default: return identity
        }
    }
}

/// Transitions between parts. A transition belongs to the part it stands before:
/// half of its length is the end of the previous part, half is the start of this one.
enum Transitions {
    static let names = ["None", "Fade", "Flash", "Slide", "Zoom", "Dissolve"]
    static let lengths: [Double] = [0.3, 0.5, 0.8, 1.2]
    static let lengthNames = ["0.3 s", "0.5 s", "0.8 s", "1.2 s"]

    static func ease(_ t: Double) -> Double {
        let x = max(0, min(1, t))
        return x * x * (3 - 2 * x)
    }
}

/// Smart editing: pauses found by sound, filler words found in subtitles.
enum SmartCut {
    static let hesitation = "uh / um / er (hesitations)"
    /// Filler words of the speech language, from fillers_ru.json: "fillers" are almost always fillers (on by default),
    /// "weak" are often needed by meaning (shown, off by default).
    private static let lists: (fillers: [String], weak: [String]) = {
        guard let url = Bundle.main.url(forResource: "fillers_ru", withExtension: "json"),
              let d = try? Data(contentsOf: url),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: [String]] else { return ([], []) }
        return (o["fillers"] ?? [], o["weak"] ?? [])
    }()
    static var fillers: [String] { [hesitation] + lists.fillers }
    static var weak: [String] { lists.weak }

    static var all: Set<String> { Set(fillers + weak) }
    static func isWeak(_ w: String) -> Bool { weak.contains(w) }

    static func isHesitation(_ w: String) -> Bool {
        let t = w.replacingOccurrences(of: "-", with: "")
        if t.isEmpty { return false }
        return t.range(of: "^(\u{044D}+\u{043C}*|\u{043C}+|\u{044B}+|\u{0445}+\u{043C}+|\u{0433}+\u{043C}+|\u{043A}\u{0445}+\u{043C}*|\u{0430}{2,}\u{043C}*|\u{0443}{2,}|\u{043E}{2,}|\u{043D}\u{0443}{2,}|\u{044D}+\u{0445}*|\u{0430}\u{043C}{2,}|\u{043C}\u{0445}+|u+h+|u+m+|e+r+m*|h+m+)$",
                       options: .regularExpression) != nil
    }

    struct Range: Equatable {
        var a: Double
        var b: Double
    }

    struct Hit {
        let cueIndex: Int
        let wordIdx: Int
        let take: Int
        let word: String
        let s: Double
        let e: Double
    }

    static func normalizedWord(_ w: String) -> String {
        var n = w.lowercased().replacingOccurrences(of: "\u{0451}", with: "\u{0435}")
        n = String(n.unicodeScalars.filter { CharacterSet.letters.contains($0) || $0 == "-" }.map(Character.init))
        while n.hasPrefix("-") { n.removeFirst() }
        while n.hasSuffix("-") { n.removeLast() }
        return n
    }

    static func estimatedDuration(ofWord w: String) -> Double { 0.12 + 0.075 * Double(max(1, w.count)) }

    /// Filler words in a clip's subtitles; two- and three-word phrases too.
    static func findFillers(_ cues: [Cue], enabled: Set<String>) -> [Hit] {
        var hits: [Hit] = []
        for (ci, c) in cues.enumerated() {
            let w = Cue.words(in: c.text)
            let st = c.resolvedWordStarts()
            guard st.count == w.count, c.wordStarts != nil else { continue }
            var i = 0
            while i < w.count {
                let one = normalizedWord(w[i])
                if one.isEmpty { i += 1; continue }
                let two = i + 1 < w.count ? one + " " + normalizedWord(w[i + 1]) : nil
                let three = (two != nil && i + 2 < w.count) ? two! + " " + normalizedWord(w[i + 2]) : nil
                var take = 0
                var name = ""
                if let three, enabled.contains(three) { take = 3; name = three }
                else if let two, enabled.contains(two) { take = 2; name = two }
                else if isHesitation(one) && enabled.contains(hesitation) { take = 1; name = hesitation }
                else if enabled.contains(one) { take = 1; name = one }
                if take == 0 { i += 1; continue }
                let s = st[i]
                let next = i + take < w.count ? st[i + take] : c.end
                let e = min(next, s + estimatedDuration(ofWord: w[i..<(i + take)].joined()))
                hits.append(Hit(cueIndex: ci, wordIdx: i, take: take, word: name, s: s, e: e))
                i += take
            }
        }
        return hits
    }

    /// Removes words from a cue's text and timings.
    static func removeWords(from c: inout Cue, at idx: Int, count take: Int) {
        let w = Cue.words(in: c.text)
        let st = c.resolvedWordStarts()
        guard st.count == w.count else { return }
        var words: [String] = []
        var starts: [Double] = []
        for i in w.indices where !(i >= idx && i < idx + take) {
            words.append(w[i])
            starts.append(st[i])
        }
        var t = words.joined(separator: " ")
        if let f = t.first { t = String(f).uppercased() + t.dropFirst() }
        c.marks = c.marks(removing: idx..<(idx + take))
        c.text = t
        c.wordStarts = starts
    }

    /// Glues overlapping ranges and drops too short ones; sorted.
    static func merged(_ input: [Range], minimumLength minLen: Double) -> [Range] {
        var out: [Range] = []
        for x in input.sorted(by: { $0.a < $1.a }) {
            if let l = out.last, x.a <= l.b { out[out.count - 1].b = max(l.b, x.b) } else { out.append(x) }
        }
        return out.filter { $0.b - $0.a >= minLen }
    }

    /// Pauses in 16 kHz mono samples by loudness, keeping `keep` seconds of silence on each side.
    static func findPauses(_ x: [Float], minPause: Double, keep: Double) -> [Range] {
        let win = 320 // 20 ms
        let n = x.count / win
        if n < 5 { return [] }
        var db = [Float](repeating: -100, count: n)
        for i in 0..<n {
            var sum: Float = 0
            for k in (i * win)..<((i + 1) * win) { sum += x[k] * x[k] }
            db[i] = 10 * log10(sum / Float(win) + 1e-10)
        }
        return findPauses(db: db, samples: x.count, minPause: minPause, keep: keep)
    }

    /// Pauses from the loudness of 20 ms windows (see Recognizer.energy20ms).
    static func findPauses(db: [Float], samples: Int, minPause: Double, keep: Double) -> [Range] {
        let n = db.count
        if n < 5 { return [] }
        let sorted = db.sorted()
        let floor = sorted[Int(Double(n) * 0.15)], loud = sorted[Int(Double(n) * 0.9)]
        if loud - floor < 8 { return [] }
        let thr = min(loud - 22, max(floor + 8, -50))
        let minRun = Int(minPause / 0.02)
        var out: [Range] = []
        var i = 0
        while i < n {
            if db[i] >= thr { i += 1; continue }
            var j = i
            while j < n && db[j] < thr { j += 1 }
            if j - i >= minRun {
                var a = Double(i) * 0.02 + keep, b = Double(j) * 0.02 - keep
                if i == 0 { a = 0 }
                if j >= n { b = Double(samples) / 16000 }
                if b - a >= 0.15 { out.append(Range(a: a, b: b)) }
            }
            i = j
        }
        return out
    }

    /// Cues lying across a cut are split by words so text is not repeated on both sides.
    /// Removes from the text the words that start inside the ranges (with 60 ms of slack); empty lines go.
    static func dropWords(in cues: inout [Cue], ranges: [Range]) {
        for i in cues.indices {
            let w = Cue.words(in: cues[i].text)
            let st = cues[i].resolvedWordStarts()
            guard st.count == w.count, !w.isEmpty else { continue }
            for k in stride(from: w.count - 1, through: 0, by: -1) where ranges.contains(where: { st[k] >= $0.a - 0.06 && st[k] < $0.b }) {
                removeWords(from: &cues[i], at: k, count: 1)
            }
        }
        cues.removeAll { $0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    static func prepareCues(_ cues: inout [Cue], ranges: [Range]) {
        for r in ranges {
            let mid = (r.a + r.b) / 2
            var i = 0
            while i < cues.count {
                let q = cues[i]
                if q.start < r.b && q.end > r.a {
                    let w = Cue.words(in: q.text)
                    let st = q.resolvedWordStarts()
                    if !w.isEmpty && st.count == w.count {
                        var k = 0
                        while k < w.count && st[k] < mid { k += 1 }
                        if k == 0 {
                            cues[i].start = max(q.start, r.b)
                            cues[i].clampWordStarts()
                        } else if k >= w.count {
                            cues[i].end = min(q.end, r.a)
                        } else {
                            var head = q
                            var tail = head.split(afterWord: k, at: r.a)
                            tail.start = r.b
                            tail.clampWordStarts()
                            cues[i] = head
                            cues.insert(tail, at: i + 1)
                            i += 1
                        }
                    }
                }
                i += 1
            }
        }
    }
}

/// Owner of a subtitle line: a video clip or an audio track.
enum CueOwner: Equatable, Hashable {
    case clip(Int)
    case audio(Int)
}

struct CueRef: Equatable {
    let owner: CueOwner
    let index: Int
}

enum SpeechEngine: String, Codable {
    /// GigaAM v3 through sherpa-onnx: accurate Russian with punctuation, offline after a one-time download.
    case giga
    /// Apple's built-in recognizer.
    case apple
}

/// Subtitle look. Colors are ARGB.
struct StyleSettings: Codable, Equatable {
    /// "sans-serif", "serif", ... or "asset:<PostScript name>" for a bundled font.
    var family = "sans-serif"
    var bold = true
    var italic = false
    /// Text height in % of the frame height.
    var sizePct: Double = 6
    /// Block center, % from the top.
    var posPct: Double = 80
    /// Block center, % from the left.
    var posXPct: Double = 50
    var rotDeg: Double = 0
    var maxWidthPct: Double = 90
    var textColor: UInt32 = 0xFFFFFFFF
    var boxColor: UInt32 = 0xFF000000
    /// 0...100, 0 means no background box.
    var boxOpacity: Double = 0
    /// Spoken word highlight: 0 none, 1 color, 2 box, 3 pop, 4 accumulate, 5 focus, 6 underline, 7 one word.
    var hlMode = 1
    var hlColor: UInt32 = 0xFFFFE600
    /// Color of the key words and their size in % of the other words.
    var keywordColor: UInt32 = 0xFF69F0AE
    var keywordPct: Double = 100
    static let keywordPctRange = 100.0...160.0
    var outline = true
    var outlineColor: UInt32 = 0xFF000000
    /// Zoom of the laid-out block, set with two fingers: it enlarges the text without changing its line
    /// breaks (the size above sets the font and where lines break).
    var scale: Double = 1

    private static let key = "style.current"
    private static let mineKey = "style.mine"

    static func load() -> StyleSettings {
        guard let d = UserDefaults.standard.data(forKey: key),
              let s = try? JSONDecoder().decode(StyleSettings.self, from: d) else { return StyleSettings() }
        return s
    }

    func save() {
        if let d = try? JSONEncoder().encode(self) { UserDefaults.standard.set(d, forKey: StyleSettings.key) }
    }

    struct Named: Codable, Identifiable {
        var id: String { name }
        var name: String
        var style: StyleSettings
    }

    /// Styles saved by the user.
    static func mine() -> [Named] {
        guard let d = UserDefaults.standard.data(forKey: mineKey),
              let a = try? JSONDecoder().decode([Named].self, from: d) else { return [] }
        return a
    }

    static func saveMine(_ a: [Named]) {
        if let d = try? JSONEncoder().encode(a) { UserDefaults.standard.set(d, forKey: mineKey) }
    }

    /// Applies a template or a saved style: everything except position and rotation.
    mutating func applyFull(_ p: StyleSettings) {
        family = p.family; bold = p.bold; italic = p.italic; sizePct = p.sizePct
        textColor = p.textColor; boxColor = p.boxColor; boxOpacity = p.boxOpacity
        outline = p.outline; outlineColor = p.outlineColor; hlMode = p.hlMode; hlColor = p.hlColor
        keywordColor = p.keywordColor; keywordPct = p.keywordPct
    }

    /// Applies a look preset: only fonts and colors.
    mutating func applyLook(_ p: StyleSettings) {
        family = p.family; bold = p.bold; italic = p.italic
        textColor = p.textColor; boxColor = p.boxColor; boxOpacity = p.boxOpacity
        outline = p.outline; outlineColor = p.outlineColor
    }
}

extension StyleSettings {
    /// Fields missing in older projects and saved styles take their defaults.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = StyleSettings()
        family = try c.decodeIfPresent(String.self, forKey: .family) ?? d.family
        bold = try c.decodeIfPresent(Bool.self, forKey: .bold) ?? d.bold
        italic = try c.decodeIfPresent(Bool.self, forKey: .italic) ?? d.italic
        sizePct = try c.decodeIfPresent(Double.self, forKey: .sizePct) ?? d.sizePct
        posPct = try c.decodeIfPresent(Double.self, forKey: .posPct) ?? d.posPct
        posXPct = try c.decodeIfPresent(Double.self, forKey: .posXPct) ?? d.posXPct
        rotDeg = try c.decodeIfPresent(Double.self, forKey: .rotDeg) ?? d.rotDeg
        maxWidthPct = try c.decodeIfPresent(Double.self, forKey: .maxWidthPct) ?? d.maxWidthPct
        textColor = try c.decodeIfPresent(UInt32.self, forKey: .textColor) ?? d.textColor
        boxColor = try c.decodeIfPresent(UInt32.self, forKey: .boxColor) ?? d.boxColor
        boxOpacity = try c.decodeIfPresent(Double.self, forKey: .boxOpacity) ?? d.boxOpacity
        hlMode = try c.decodeIfPresent(Int.self, forKey: .hlMode) ?? d.hlMode
        hlColor = try c.decodeIfPresent(UInt32.self, forKey: .hlColor) ?? d.hlColor
        keywordColor = try c.decodeIfPresent(UInt32.self, forKey: .keywordColor) ?? d.keywordColor
        keywordPct = try c.decodeIfPresent(Double.self, forKey: .keywordPct) ?? d.keywordPct
        outline = try c.decodeIfPresent(Bool.self, forKey: .outline) ?? d.outline
        outlineColor = try c.decodeIfPresent(UInt32.self, forKey: .outlineColor) ?? d.outlineColor
        scale = try c.decodeIfPresent(Double.self, forKey: .scale) ?? d.scale
    }
}

/// Ready-made subtitle styles.
enum Presets {
    static let names = ["Classic", "Cinema", "Yellow", "Box", "Neon", "Comic", "Thin", "Red", "Mariko", "Poster", "Handwritten", "Magazine"]
    /// Templates: look together with word highlight and size.
    static let templateNames = ["Blogger", "Hype", "Minimal", "News", "Karaoke", "Retro", "Noir", "Confetti"]

    static func template(_ base: StyleSettings, _ i: Int) -> StyleSettings {
        var s = look(base, 0)
        switch i {
        case 0: // Blogger: bold font, the yellow word pops
            s.family = "asset:Montserrat-ExtraBold"; s.bold = true; s.textColor = 0xFFFFFFFF
            s.boxOpacity = 0; s.outline = true; s.outlineColor = 0xFF000000; s.hlMode = 3; s.hlColor = 0xFFFFE600; s.sizePct = 6.5
        case 1: // Hype
            s.family = "asset:Unbounded-Bold"; s.bold = true; s.textColor = 0xFFFFFFFF
            s.boxOpacity = 0; s.outline = true; s.outlineColor = 0xFF6A3DFF; s.hlMode = 2; s.hlColor = 0xFFE9449F; s.sizePct = 6
        case 2: // Minimal
            s.family = "sans-serif-light"; s.bold = false; s.textColor = 0xFFFFFFFF
            s.boxColor = 0xFF000000; s.boxOpacity = 35; s.outline = false; s.hlMode = 6; s.hlColor = 0xFFFFFFFF; s.sizePct = 4.8
        case 3: // News
            s.family = "asset:RussoOne-Regular"; s.bold = false; s.textColor = 0xFFFFFFFF
            s.boxColor = 0xFF0B3D91; s.boxOpacity = 92; s.outline = false; s.hlMode = 1; s.hlColor = 0xFFFFD600; s.sizePct = 5
        case 4: // Karaoke
            s.family = "casual"; s.bold = true; s.textColor = 0xFFFFFFFF
            s.boxOpacity = 0; s.outline = true; s.outlineColor = 0xFF1A237E; s.hlMode = 4; s.hlColor = 0xFF00E5FF; s.sizePct = 7
        case 5: // Retro
            s.family = "serif"; s.bold = true; s.textColor = 0xFFFFE0B2
            s.boxOpacity = 0; s.outline = true; s.outlineColor = 0xFF5D4037; s.hlMode = 1; s.hlColor = 0xFFFF7043; s.sizePct = 6
        case 6: // Noir
            s.family = "serif"; s.bold = false; s.italic = true; s.textColor = 0xFFFFFFFF
            s.boxColor = 0xFF000000; s.boxOpacity = 70; s.outline = false; s.hlMode = 5; s.hlColor = 0xFFFFFFFF; s.sizePct = 5.5
        default: // Confetti
            s.family = "asset:Caveat-Bold"; s.bold = true; s.textColor = 0xFFFFFFFF
            s.boxOpacity = 0; s.outline = true; s.outlineColor = 0xFFE9449F; s.hlMode = 3; s.hlColor = 0xFF69F0AE; s.sizePct = 8
        }
        s.posPct = base.posPct
        s.posXPct = base.posXPct
        s.rotDeg = base.rotDeg
        s.maxWidthPct = base.maxWidthPct
        return s
    }

    static func look(_ base: StyleSettings, _ i: Int) -> StyleSettings {
        var s = StyleSettings()
        s.posPct = base.posPct
        s.posXPct = base.posXPct
        s.rotDeg = base.rotDeg
        s.hlMode = base.hlMode
        s.hlColor = base.hlColor
        s.keywordColor = base.keywordColor
        s.keywordPct = base.keywordPct
        s.sizePct = base.sizePct
        s.maxWidthPct = base.maxWidthPct
        switch i {
        case 0: s.family = "sans-serif"; s.bold = true; s.textColor = 0xFFFFFFFF; s.boxOpacity = 0; s.outline = true; s.outlineColor = 0xFF000000
        case 1: s.family = "sans-serif"; s.bold = false; s.textColor = 0xFFFFFFFF; s.boxColor = 0xFF000000; s.boxOpacity = 60; s.outline = false
        case 2: s.family = "sans-serif"; s.bold = true; s.textColor = 0xFFFFEB3B; s.boxOpacity = 0; s.outline = true; s.outlineColor = 0xFF000000
        case 3: s.family = "sans-serif-medium"; s.bold = true; s.textColor = 0xFF000000; s.boxColor = 0xFFFFFFFF; s.boxOpacity = 92; s.outline = false
        case 4: s.family = "sans-serif"; s.bold = true; s.textColor = 0xFF00E5FF; s.boxOpacity = 0; s.outline = true; s.outlineColor = 0xFF1A237E
        case 5: s.family = "casual"; s.bold = true; s.textColor = 0xFFFFD600; s.boxOpacity = 0; s.outline = true; s.outlineColor = 0xFF000000
        case 6: s.family = "sans-serif-light"; s.bold = false; s.textColor = 0xFFFFFFFF; s.boxOpacity = 0; s.outline = true; s.outlineColor = 0xFF000000
        case 7: s.family = "sans-serif"; s.bold = true; s.textColor = 0xFFFFFFFF; s.boxColor = 0xFFE53935; s.boxOpacity = 92; s.outline = false
        case 8: s.family = "asset:Unbounded-Bold"; s.bold = true; s.textColor = 0xFFFFFFFF; s.boxOpacity = 0; s.outline = true; s.outlineColor = 0xFF6A3DFF
        case 9: s.family = "asset:Montserrat-ExtraBold"; s.bold = true; s.textColor = 0xFFFFE600; s.boxOpacity = 0; s.outline = true; s.outlineColor = 0xFF000000
        case 10: s.family = "asset:Caveat-Bold"; s.bold = true; s.textColor = 0xFFFFFFFF; s.boxOpacity = 0; s.outline = true; s.outlineColor = 0xFF000000
        default: s.family = "asset:RussoOne-Regular"; s.bold = false; s.textColor = 0xFFFFFFFF; s.boxColor = 0xFFE9449F; s.boxOpacity = 95; s.outline = false
        }
        return s
    }

    /// Subtitle fonts: display name key and family id.
    static let fonts: [(String, String)] = [
        ("Montserrat", "asset:Montserrat-ExtraBold"), ("Inter", "asset:Inter-ExtraBold"),
        ("Manrope", "asset:Manrope-ExtraBold"), ("Golos", "asset:GolosText-ExtraBold"),
        ("Nunito", "asset:Nunito-Black"), ("Roboto Cond.", "asset:RobotoCondensed-ExtraBold"),
        ("Exo 2", "asset:Exo2-ExtraBold"), ("Playfair", "asset:PlayfairDisplay-ExtraBold"),
        ("Lobster", "asset:Lobster-Regular"), ("Marck Script", "asset:MarckScript-Regular"),
        ("Rubik Mono", "asset:RubikMonoOne-Regular"), ("Pixels", "asset:PressStart2P-Regular"),
        ("Unbounded", "asset:Unbounded-Bold"), ("Rubik", "asset:Rubik-ExtraBold"),
        ("Oswald", "asset:Oswald-Bold"), ("Russo One", "asset:RussoOne-Regular"),
        ("Caveat", "asset:Caveat-Bold"), ("Pacifico", "asset:Pacifico-Regular"),
        ("Onest", "asset:Onest-ExtraBold"),
        ("Regular", "sans-serif"), ("Thin", "sans-serif-light"), ("Medium", "sans-serif-medium"),
        ("Narrow", "sans-serif-condensed"), ("Serif", "serif"), ("Mono", "monospace"),
        ("Casual", "casual"), ("Cursive", "cursive"),
    ]

    static let highlightNames = ["None", "Color", "Box", "Pop", "Accumulate", "Focus", "Underline", "Word by word"]
}

/// Output frame format and size.
enum OutputSpec {
    static let aspectLabels = ["Auto", "9:16", "16:9", "1:1", "4:5"]
    static let aspectDescriptions = ["Auto (like the first video)", "9:16 (Reels, TikTok, Shorts)",
                                     "16:9 (YouTube, landscape)", "1:1 (square)", "4:5 (Instagram post)"]
    private static let values: [Double] = [0, 9.0 / 16.0, 16.0 / 9.0, 1, 4.0 / 5.0]

    static func aspect(dispW: Double, dispH: Double, index: Int) -> Double {
        if index <= 0 || index >= values.count { return dispW / max(1, dispH) }
        return values[index]
    }

    /// quality is the short side: 720, 1080, 1440 or 2160.
    static func size(dispW: Double, dispH: Double, index: Int, quality: Int) -> CGSize {
        let r = aspect(dispW: dispW, dispH: dispH, index: index)
        let q = Double(quality)
        let longCap: Double = quality <= 720 ? 1280 : quality <= 1080 ? 1920 : quality <= 1440 ? 2560 : 3840
        var w: Double, h: Double
        if r >= 1 {
            h = q; w = h * r
            if w > longCap { w = longCap; h = w / r }
        } else {
            w = q; h = w / r
            if h > longCap { h = longCap; w = h * r }
        }
        if index <= 0 {
            // Auto: never upscale above the source.
            let s = min(1, min(dispW / w, dispH / h))
            w *= s
            h *= s
        }
        return CGSize(width: max(2, Double(Int(w) / 2 * 2)), height: max(2, Double(Int(h) / 2 * 2)))
    }
}

/// App settings.
struct AppPrefs: Codable, Equatable {
    /// Recognize speech right after adding a video.
    var autoRecognize = true
    /// Subtitle line length.
    var maxChars = 40
    var quality = 1080
    var fps = 30
    var aspectIdx = 0
    var speechLocale = "ru-RU"
    var engine: SpeechEngine = .giga
    /// Do not offer the GigaAM download again.
    var skipModelOffer = false
    /// Export compression: 0 smaller file, 1 normal, 2 better picture.
    var compression = 1
    /// Export codec; H.264 plays everywhere, so it stays the default.
    var codec = ExportOptions.Codec.h264
    /// What the timeline shows besides the parts themselves.
    var layers = TimelineLayers()
    /// Lanes folded into a thin strip.
    var collapsedLanes: Set<TimelineLane> = []
    /// Timeline height: compact, normal or expanded.
    var workspace = Workspace.normal
    /// Moved and trimmed edges stick to nearby edges, subtitles and the playhead.
    var snapping = true
    /// The introduction was shown or skipped.
    var tourSeen = false
    /// "Find keywords" also adds a fitting emoji.
    var autoEmoji = false

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppPrefs()
        autoRecognize = try c.decodeIfPresent(Bool.self, forKey: .autoRecognize) ?? d.autoRecognize
        maxChars = try c.decodeIfPresent(Int.self, forKey: .maxChars) ?? d.maxChars
        quality = try c.decodeIfPresent(Int.self, forKey: .quality) ?? d.quality
        fps = try c.decodeIfPresent(Int.self, forKey: .fps) ?? d.fps
        aspectIdx = try c.decodeIfPresent(Int.self, forKey: .aspectIdx) ?? d.aspectIdx
        speechLocale = try c.decodeIfPresent(String.self, forKey: .speechLocale) ?? d.speechLocale
        engine = try c.decodeIfPresent(SpeechEngine.self, forKey: .engine) ?? d.engine
        skipModelOffer = try c.decodeIfPresent(Bool.self, forKey: .skipModelOffer) ?? d.skipModelOffer
        compression = try c.decodeIfPresent(Int.self, forKey: .compression) ?? d.compression
        codec = try c.decodeIfPresent(ExportOptions.Codec.self, forKey: .codec) ?? d.codec
        layers = try c.decodeIfPresent(TimelineLayers.self, forKey: .layers) ?? d.layers
        collapsedLanes = try c.decodeIfPresent(Set<TimelineLane>.self, forKey: .collapsedLanes) ?? d.collapsedLanes
        workspace = try c.decodeIfPresent(Workspace.self, forKey: .workspace) ?? d.workspace
        snapping = try c.decodeIfPresent(Bool.self, forKey: .snapping) ?? d.snapping
        autoEmoji = try c.decodeIfPresent(Bool.self, forKey: .autoEmoji) ?? d.autoEmoji
        // Settings saved before the introduction existed belong to somebody who knows the app.
        tourSeen = try c.decodeIfPresent(Bool.self, forKey: .tourSeen) ?? true
    }

    private static let key = "app.prefs"

    static func load() -> AppPrefs {
        guard let d = UserDefaults.standard.data(forKey: key),
              let p = try? JSONDecoder().decode(AppPrefs.self, from: d) else { return AppPrefs() }
        return p
    }

    func save() {
        if let d = try? JSONEncoder().encode(self) { UserDefaults.standard.set(d, forKey: AppPrefs.key) }
    }
}

/// A saved editing project.
struct Project: Codable, Identifiable {
    var id = UUID().uuidString
    var name: String
    var clips: [Clip] = []
    /// Burn subtitles into the exported video.
    var burn = true
    /// Also write the subtitles as a separate selectable track (see `ExportOptions.Subtitles`).
    var subtitleTrack = false
    var aspectIdx = 0
    var quality = 1080
    var fps = 30
    var position: Double = 0
    var savedAt = Date()
    var audios: [AudioTrack] = []
    /// Volume of the video's own sound, 0...200.
    var origVolPct: Double = 100
    /// Processing of the video's own sound.
    var videoFx = 0
    /// Equalizer and noise reduction of the video's own sound.
    var videoEq = EQ()
    var videoNoiseReduction: Double = 0
    /// Faster or slower parts keep the voice pitch (otherwise the pitch follows the speed, like tape).
    var preservePitch = true
    /// Videos in small windows over the main one.
    var overlays: [OverlayItem] = []
    var stickers: [Sticker] = []
    /// Free text titles (not subtitles).
    var titles: [TextTitle] = []
    /// What is behind pictures that do not fill the frame; a part may have its own.
    var backdrop = Backdrop()

    var total: Double { clips.reduce(0) { $0 + $1.duration } }

    /// Where the timeline ends: with the video, or with a longer track. What lies after the video is not exported, but it can be heard,
    /// cut and moved into the video.
    var timelineEnd: Double { clips.isEmpty ? 0 : max(total, audios.map { $0.end(total: total) }.max() ?? 0) }

    /// The subtitle export mode stored in `burn` and `subtitleTrack`.
    var subtitleExport: ExportOptions.Subtitles {
        get {
            switch (burn, subtitleTrack) {
            case (true, true): return .both
            case (true, false): return .burned
            case (false, true): return .track
            case (false, false): return .none
            }
        }
        set {
            burn = newValue.burns
            subtitleTrack = newValue.addsTrack
        }
    }

    /// Every file of the media folder this project uses.
    var mediaFiles: Set<String> { Set(clips.map(\.file) + audios.map(\.file) + overlays.map(\.file)) }

    /// Everything that needs a new composition (files, timing, sound). Filters, crop, transitions,
    /// window looks, subtitles and stickers are left out: changing them only redraws the frames.
    func compositionSignature() -> Data {
        var p = self
        p.name = ""
        p.position = 0
        p.savedAt = Date(timeIntervalSince1970: 0)
        p.burn = true
        p.quality = 0
        p.stickers = []
        p.titles = []
        p.backdrop = Backdrop()
        for i in p.clips.indices {
            p.clips[i].name = ""
            p.clips[i].cues = []
            // The path made from them is compared instead.
            p.clips[i].faces = []
            p.clips[i].zoomKeys = []
            p.clips[i].filter = 0
            p.clips[i].filterPct = 0
            p.clips[i].color = ColorAdjust()
            p.clips[i].mask = VideoMask()
            p.clips[i].backdrop = nil
            p.clips[i].stillCrop = nil
            // A dissolve needs a second picture track. Before the first part there is nothing to dissolve from.
            if i == 0 || p.clips[i].trans != Dissolve.mode {
                p.clips[i].trans = 0
                p.clips[i].transDur = 0
            }
            p.clips[i].cropL = 0
            p.clips[i].cropT = 0
            p.clips[i].cropR = 1
            p.clips[i].cropB = 1
        }
        for i in p.audios.indices {
            p.audios[i].cues = []
            p.audios[i].subs = false
            p.audios[i].name = ""
        }
        for i in p.overlays.indices {
            p.overlays[i].name = ""
            p.overlays[i].cx = 0
            p.overlays[i].cy = 0
            p.overlays[i].scale = 0
            p.overlays[i].alpha = 0
            p.overlays[i].shape = 0
            p.overlays[i].filter = 0
            p.overlays[i].filterPct = 0
            p.overlays[i].color = ColorAdjust()
            p.overlays[i].chroma = ChromaKey()
            p.overlays[i].mask = VideoMask()
            p.overlays[i].rot = 0
            p.overlays[i].keys = []
            p.overlays[i].cropL = 0
            p.overlays[i].cropT = 0
            p.overlays[i].cropR = 1
            p.overlays[i].cropB = 1
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        var data = (try? encoder.encode(p)) ?? Data()
        // Subtitles are left out above, but ducked music follows the speech they mark: edited subtitles
        // must rebuild the sound.
        if audios.contains(where: { $0.duck && !$0.voice }) {
            let speech = Ducking.speechIntervals(in: self).map { [($0.lowerBound * 100).rounded(), ($0.upperBound * 100).rounded()] }
            data.append((try? encoder.encode(speech)) ?? Data())
        }
        return data
    }

    init(name: String, aspectIdx: Int = 0, quality: Int = 1080, fps: Int = 30) {
        self.name = name
        self.aspectIdx = aspectIdx
        self.quality = quality
        self.fps = fps
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        clips = try c.decodeIfPresent([Clip].self, forKey: .clips) ?? []
        burn = try c.decodeIfPresent(Bool.self, forKey: .burn) ?? true
        subtitleTrack = try c.decodeIfPresent(Bool.self, forKey: .subtitleTrack) ?? false
        aspectIdx = try c.decodeIfPresent(Int.self, forKey: .aspectIdx) ?? 0
        quality = try c.decodeIfPresent(Int.self, forKey: .quality) ?? 1080
        fps = try c.decodeIfPresent(Int.self, forKey: .fps) ?? 30
        position = try c.decodeIfPresent(Double.self, forKey: .position) ?? 0
        savedAt = try c.decodeIfPresent(Date.self, forKey: .savedAt) ?? Date()
        audios = try c.decodeIfPresent([AudioTrack].self, forKey: .audios) ?? []
        origVolPct = try c.decodeIfPresent(Double.self, forKey: .origVolPct) ?? 100
        videoFx = try c.decodeIfPresent(Int.self, forKey: .videoFx) ?? 0
        videoEq = try c.decodeIfPresent(EQ.self, forKey: .videoEq) ?? EQ()
        videoNoiseReduction = try c.decodeIfPresent(Double.self, forKey: .videoNoiseReduction) ?? 0
        preservePitch = try c.decodeIfPresent(Bool.self, forKey: .preservePitch) ?? true
        overlays = try c.decodeIfPresent([OverlayItem].self, forKey: .overlays) ?? []
        stickers = try c.decodeIfPresent([Sticker].self, forKey: .stickers) ?? []
        titles = try c.decodeIfPresent([TextTitle].self, forKey: .titles) ?? []
        backdrop = try c.decodeIfPresent(Backdrop.self, forKey: .backdrop) ?? Backdrop()
    }

    /// The audio track whose subtitles replace the video's at global time t.
    func subtitleOverride(at t: Double) -> Int? {
        audios.indices.last { i in
            let a = audios[i]
            return a.subs && !a.cues.isEmpty && t >= a.start && t < a.end(total: total)
        }
    }

    /// Every visible subtitle line in global time: video lines (unless a track overrides them) plus track lines.
    func globalCues() -> [Cue] {
        var out: [Cue] = []
        var off = 0.0
        for c in clips {
            for q in c.cues where q.end > q.start {
                if subtitleOverride(at: off + (q.start + q.end) / 2) != nil { continue }
                var g = q.shifted(by: off)
                g.end = min(g.end, off + c.duration)
                out.append(g)
            }
            off += c.duration
        }
        for a in audios where a.subs {
            for q in a.cues where q.end > q.start { out.append(q.shifted(by: a.start)) }
        }
        return out.sorted { $0.start < $1.start }
    }
}

/// Builds subtitle lines from timed words.
enum CueBuilder {
    struct Word {
        var w: String
        var s: Double
        var e: Double
    }

    static func build(_ words: [Word], maxChars: Int, maxDur: Double = 4.5, maxGap: Double = 0.8) -> [Cue] {
        var out: [Cue] = []
        var text = ""
        var starts: [Double] = []
        var cs = 0.0, ce = 0.0
        var open = false

        func make() -> Cue {
            Cue(start: cs, end: ce, text: capitalized(text), wordStarts: starts)
        }

        for w in words where !w.w.isEmpty {
            if open {
                let split = text.count + 1 + w.w.count > maxChars || (w.e - cs) > maxDur || (w.s - ce) > maxGap
                if split {
                    out.append(make())
                    open = false
                }
            }
            if !open {
                cs = w.s
                text = ""
                starts = []
                open = true
            } else {
                text += " "
            }
            text += w.w
            starts.append(w.s)
            ce = w.e
        }
        if open { out.append(make()) }
        for i in out.indices {
            var end = max(out[i].end + 0.25, out[i].start + 0.7)
            if i + 1 < out.count { end = min(end, out[i + 1].start) }
            if end <= out[i].start { end = out[i].start + 0.3 }
            out[i].end = end
        }
        return out
    }

    private static func capitalized(_ s: String) -> String {
        guard let f = s.first else { return s }
        return String(f).uppercased() + s.dropFirst()
    }
}

/// SubRip (.srt) files.
enum Srt {
    static func time(_ s: Double) -> String {
        let ms = Int((max(0, s) * 1000).rounded())
        return String(format: "%02d:%02d:%02d,%03d", ms / 3_600_000, (ms / 60_000) % 60, (ms / 1000) % 60, ms % 1000)
    }

    static func make(_ cues: [Cue]) -> String {
        var out = ""
        for (i, c) in cues.enumerated() {
            out += "\(i + 1)\n\(time(c.start)) --> \(time(c.end))\n\(c.text)\n\n"
        }
        return out
    }

    static func parse(_ text: String) -> [Cue] {
        var cues: [Cue] = []
        let blocks = text.replacingOccurrences(of: "\r", with: "").components(separatedBy: "\n\n")
        for b in blocks {
            let lines = b.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
            guard let ti = lines.firstIndex(where: { $0.contains("-->") }) else { continue }
            let parts = lines[ti].components(separatedBy: "-->")
            guard parts.count == 2, let s = seconds(parts[0]), let e = seconds(parts[1]) else { continue }
            let body = lines[(ti + 1)...].joined(separator: " ").trimmingCharacters(in: .whitespaces)
            if !body.isEmpty { cues.append(Cue(start: s, end: max(e, s + 0.2), text: body)) }
        }
        return cues.sorted { $0.start < $1.start }
    }

    private static func seconds(_ s: String) -> Double? {
        let t = s.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        let p = t.split(separator: ":")
        guard p.count == 3, let h = Double(p[0]), let m = Double(p[1]), let sec = Double(p[2]) else { return nil }
        return h * 3600 + m * 60 + sec
    }
}

extension Collection {
    /// The element at `index`, or nil when the index is out of bounds.
    subscript(safe index: Index) -> Element? { indices.contains(index) ? self[index] : nil }
}

/// Automatic music ducking under speech.
///
/// Speech comes from recognized words: the subtitles of the video parts and of recorded voice tracks
/// (each word lasts until the next one, or its estimated length if a pause follows). Pauses shorter than
/// `gap(for:)` are bridged so the music does not pump between words. Tracks with ducking on that are not
/// voice recordings are lowered to `duckLevelPct` of their volume, fading over `duckAttack` before speech
/// and `duckRelease` after it. The same volume ramps go into the preview and the export audio mix.
enum Ducking {
    /// One linear volume change.
    struct Ramp: Equatable {
        var start: Double
        var end: Double
        var from: Double
        var to: Double
    }

    /// Word-level speech on the timeline, from the video subtitles and voice track subtitles, sorted and merged.
    static func speechIntervals(in project: Project, bridging gap: Double = 0.35) -> [ClosedRange<Double>] {
        var raw: [ClosedRange<Double>] = []
        var offset = 0.0
        for clip in project.clips {
            for cue in clip.cues { raw += words(of: cue, offset: offset, limit: offset + clip.duration) }
            offset += clip.duration
        }
        for track in project.audios where track.voice {
            for cue in track.cues { raw += words(of: cue, offset: track.start, limit: track.start + track.duration) }
        }
        return merged(raw, bridging: gap)
    }

    /// The time each word of `cue` is spoken, shifted by `offset` and cut at `limit`.
    static func words(of cue: Cue, offset: Double, limit: Double) -> [ClosedRange<Double>] {
        let words = Cue.words(in: cue.text)
        guard !words.isEmpty, cue.end > cue.start else { return [] }
        let starts = cue.resolvedWordStarts()
        var out: [ClosedRange<Double>] = []
        for (i, w) in words.enumerated() where i < starts.count {
            let s = starts[i]
            let next = i + 1 < starts.count ? starts[i + 1] : cue.end
            let e = min(next, cue.end, s + max(0.15, SmartCut.estimatedDuration(ofWord: w)))
            let a = offset + s, b = min(limit, offset + max(e, s + 0.05))
            if b > a { out.append(a...b) }
        }
        return out
    }

    /// Sorted intervals with overlaps joined and pauses shorter than `gap` bridged.
    static func merged(_ input: [ClosedRange<Double>], bridging gap: Double) -> [ClosedRange<Double>] {
        var out: [ClosedRange<Double>] = []
        for r in input.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = out.last, r.lowerBound - last.upperBound < gap {
                out[out.count - 1] = last.lowerBound...max(last.upperBound, r.upperBound)
            } else {
                out.append(r)
            }
        }
        return out
    }

    /// Volume ramps for a track at `base` volume over speech `intervals`, within 0...`total`.
    /// Intervals closer than attack + release are joined first, so the ramps never overlap.
    static func ramps(speech intervals: [ClosedRange<Double>], base: Double, levelPct: Double,
                      attack: Double, release: Double, total: Double) -> [Ramp] {
        let attack = max(0.01, attack), release = max(0.01, release)
        let low = base * max(0, min(100, levelPct)) / 100
        guard !intervals.isEmpty, total > 0, abs(base - low) > 0.0001 else { return [] }
        let spans = merged(intervals, bridging: attack + release + 0.05)
        var out: [Ramp] = []
        for s in spans {
            let downStart = max(0, s.lowerBound - attack)
            let downEnd = max(downStart + 0.01, min(total, s.lowerBound))
            let upStart = min(total, max(downEnd, s.upperBound))
            let upEnd = min(total, upStart + release)
            guard downStart < total else { break }
            out.append(Ramp(start: downStart, end: downEnd, from: base, to: low))
            if upEnd > upStart { out.append(Ramp(start: upStart, end: upEnd, from: low, to: base)) }
        }
        return out
    }

    /// Volume at time `t` for a track at `base` volume with `ramps` (for tests and checks).
    static func volume(at t: Double, base: Double, ramps: [Ramp]) -> Double {
        var v = base
        for r in ramps {
            if t < r.start { break }
            if t >= r.end { v = r.to; continue }
            let k = (t - r.start) / max(0.0001, r.end - r.start)
            return r.from + (r.to - r.from) * k
        }
        return v
    }
}

/// Optional marks on the timeline.
struct TimelineLayers: Codable, Equatable {
    var waveforms = true
    /// Where words are spoken (from subtitle word timings).
    var speech = true
    /// Long gaps between words.
    var pauses = true
    /// Filler words found in the subtitles.
    var fillers = false
    /// Music beats.
    var beats = true
    /// Gaps between words at least this long count as pauses, seconds.
    var pauseThreshold = 0.8

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = TimelineLayers()
        waveforms = try c.decodeIfPresent(Bool.self, forKey: .waveforms) ?? d.waveforms
        speech = try c.decodeIfPresent(Bool.self, forKey: .speech) ?? d.speech
        pauses = try c.decodeIfPresent(Bool.self, forKey: .pauses) ?? d.pauses
        fillers = try c.decodeIfPresent(Bool.self, forKey: .fillers) ?? d.fillers
        beats = try c.decodeIfPresent(Bool.self, forKey: .beats) ?? d.beats
        pauseThreshold = try c.decodeIfPresent(Double.self, forKey: .pauseThreshold) ?? d.pauseThreshold
    }
}

/// Lanes of the timeline that can be folded.
enum TimelineLane: String, Codable, CaseIterable {
    case overlays, stickers, titles, audio
}

/// How much of the screen the timeline takes.
enum Workspace: Int, Codable, CaseIterable {
    case compact, normal, expanded
}

extension Project {
    /// The same algorithm for the player and the export, so speed changes sound the same in both.
    var pitchAlgorithm: AVAudioTimePitchAlgorithm { preservePitch ? .spectral : .varispeed }
}
