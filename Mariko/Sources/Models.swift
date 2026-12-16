import Foundation
import CoreGraphics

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

    init(start: Double, end: Double, text: String, wordStarts: [Double]? = nil) {
        self.start = start
        self.end = end
        self.text = text
        self.wordStarts = wordStarts
    }

    static func words(_ text: String) -> [String] {
        text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
    }

    /// Real word starts if the word count still matches, otherwise spread by word length.
    func resolvedWordStarts() -> [Double] {
        let w = Cue.words(text)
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
    func activeWord(at t: Double) -> Int {
        let ws = resolvedWordStarts()
        if ws.isEmpty { return -1 }
        var idx = 0
        for (i, s) in ws.enumerated() where s <= t { idx = i }
        return idx
    }

    mutating func shift(_ d: Double) {
        start += d
        end += d
        if let ws = wordStarts { wordStarts = ws.map { $0 + d } }
    }

    func shifted(_ d: Double) -> Cue {
        var c = self
        c.id = UUID()
        c.shift(d)
        return c
    }

    mutating func clampWords() {
        guard let ws = wordStarts else { return }
        wordStarts = ws.map { max(start, min(end - 0.000001, $0)) }
    }

    /// Splits after word k: self keeps the first part (until `at`), the second part is returned.
    mutating func splitAfterWord(_ k: Int, at: Double) -> Cue {
        let w = Cue.words(text)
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
    /// 0.25...4: timeline length = source length / speed.
    var speed: Double = 1
    var cues: [Cue] = []

    var url: URL { MediaStore.url(for: file) }
    /// How much of the source file the segment covers.
    var srcSpan: Double { duration * speed }

    /// Splits the segment: self becomes the first part, the second part is returned.
    mutating func split(at local: Double) -> Clip {
        var n = self
        n.id = UUID()
        n.srcStart = srcStart + local * speed
        n.duration = duration - local
        var head: [Cue] = []
        var tail: [Cue] = []
        for q in cues {
            if q.end <= local {
                head.append(q)
            } else if q.start >= local {
                tail.append(q.shifted(-local))
            } else {
                // A cue on the boundary stays in both parts.
                var t = q.shifted(-local)
                t.start = 0
                var h = q
                h.end = local
                head.append(h)
                tail.append(t)
            }
        }
        cues = head
        n.cues = tail
        duration = local
        return n
    }

    /// Changes the speed; the source range stays, so the length and cues are rescaled.
    mutating func changeSpeed(_ newSpeed: Double) {
        let ns = max(0.25, min(4, newSpeed))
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
        if shift != 0 { for i in cues.indices { cues[i].shift(-shift) } }
        cues.removeAll { $0.end <= 0 || $0.start >= duration }
        for i in cues.indices {
            cues[i].start = max(0, cues[i].start)
            cues[i].end = min(duration, cues[i].end)
            cues[i].clampWords()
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
    /// File length.
    var duration: Double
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

    var url: URL { MediaStore.url(for: file) }

    /// Where the track ends on the timeline.
    func end(total: Double) -> Double { loop ? max(start + duration, total) : start + duration }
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
    var outline = true
    var outlineColor: UInt32 = 0xFF000000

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
    }

    /// Applies a look preset: only fonts and colors.
    mutating func applyLook(_ p: StyleSettings) {
        family = p.family; bold = p.bold; italic = p.italic
        textColor = p.textColor; boxColor = p.boxColor; boxOpacity = p.boxOpacity
        outline = p.outline; outlineColor = p.outlineColor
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

    var total: Double { clips.reduce(0) { $0 + $1.duration } }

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
        aspectIdx = try c.decodeIfPresent(Int.self, forKey: .aspectIdx) ?? 0
        quality = try c.decodeIfPresent(Int.self, forKey: .quality) ?? 1080
        fps = try c.decodeIfPresent(Int.self, forKey: .fps) ?? 30
        position = try c.decodeIfPresent(Double.self, forKey: .position) ?? 0
        savedAt = try c.decodeIfPresent(Date.self, forKey: .savedAt) ?? Date()
        audios = try c.decodeIfPresent([AudioTrack].self, forKey: .audios) ?? []
        origVolPct = try c.decodeIfPresent(Double.self, forKey: .origVolPct) ?? 100
        videoFx = try c.decodeIfPresent(Int.self, forKey: .videoFx) ?? 0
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
                var g = q.shifted(off)
                g.end = min(g.end, off + c.duration)
                out.append(g)
            }
            off += c.duration
        }
        for a in audios where a.subs {
            for q in a.cues where q.end > q.start { out.append(q.shifted(a.start)) }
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
