import AVFoundation
import Speech
import SherpaOnnx
#if canImport(SherpaOnnxC)
import SherpaOnnxC
#endif

/// A piece of media to recognize: a source range, played at `speed` on the timeline.
struct SpeechSource: Sendable {
    let url: URL
    let srcStart: Double
    let srcSpan: Double
    let speed: Double
    /// Length on the timeline (cue times are clamped to it).
    let length: Double
    /// Source offset → timeline time (speed curves included).
    let map: TimeMap

    init(clip: Clip) {
        url = clip.url
        srcStart = clip.srcStart
        srcSpan = clip.srcSpan
        speed = clip.speed
        length = clip.duration
        map = clip.timeMap
    }

    /// A plain range of a file at its own speed.
    init(url: URL, srcStart: Double, srcSpan: Double) {
        self.url = url
        self.srcStart = srcStart
        self.srcSpan = srcSpan
        speed = 1
        length = srcSpan
        map = TimeMap(srcStart: srcStart, span: srcSpan, duration: srcSpan, speed: 1, curve: [])
    }

    init(track: AudioTrack) {
        url = track.url
        srcStart = track.srcStart
        srcSpan = track.duration
        speed = 1
        length = track.duration
        map = TimeMap(srcStart: track.srcStart, span: track.duration, duration: track.duration, speed: 1, curve: [])
    }

    /// Timeline time of `offset` seconds into the source range.
    func local(_ offset: Double) -> Double { map.local(sourceOffset: offset) }
}

enum Recognizer {
    /// Recognizes the source and returns subtitle lines in timeline time from the source start.
    static func transcribe(_ src: SpeechSource, engine: SpeechEngine, localeID: String, maxChars: Int,
                           progress: @escaping @Sendable (String, Double) -> Void) async throws -> [Cue] {
        let words: [CueBuilder.Word]
        if engine == .giga && ModelStore.installed && localeID.hasPrefix("ru") {
            words = try await Task.detached(priority: .userInitiated) {
                try GigaEngine.recognize(src, progress: progress)
            }.value
        } else {
            words = try await AppleSpeech.recognize(src, localeID: localeID, progress: progress)
        }
        var cues = CueBuilder.build(words.sorted { $0.s < $1.s }, maxChars: maxChars)
        for i in cues.indices {
            cues[i].end = min(cues[i].end, src.length)
            cues[i].clampWordStarts()
        }
        return cues.filter { $0.end > $0.start }
    }

    /// Decodes the source range to 16 kHz mono float samples.
    static func decode16k(_ src: SpeechSource) throws -> [Float] {
        try decode16k(src, from: src.srcStart, span: src.srcSpan)
    }

    /// 16 kHz mono floats of a piece of the source.
    static func decode16k(_ src: SpeechSource, from: Double, span: Double) throws -> [Float] {
        var samples: [Float] = []
        samples.reserveCapacity(Int(span * 16000) + 16000)
        try stream16k(src, from: from, span: span) { samples.append(contentsOf: $0) }
        return samples
    }

    /// Reads the sound as 16 kHz mono floats and hands it out buffer by buffer (nothing is kept).
    static func stream16k(_ src: SpeechSource, from: Double, span: Double, _ body: (UnsafeBufferPointer<Float>) throws -> Void) throws {
        let asset = AVURLAsset(url: src.url)
        let reader = try AVAssetReader(asset: asset)
        guard let track = asset.tracks(withMediaType: .audio).first else { return }
        reader.timeRange = CMTimeRange(start: CMTime(seconds: from, preferredTimescale: 600),
                                       duration: CMTime(seconds: span, preferredTimescale: 600))
        let out = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 16000,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false,
            AVLinearPCMIsBigEndianKey: false,
        ])
        out.alwaysCopiesSampleData = false
        reader.add(out)
        guard reader.startReading() else { throw reader.error ?? EditorError.speechUnavailable }
        var chunk: [Float] = []
        while let buf = out.copyNextSampleBuffer() {
            try Task.checkCancellation()
            guard let block = CMSampleBufferGetDataBuffer(buf) else { continue }
            let len = CMBlockBufferGetDataLength(block)
            if chunk.count != len / 4 { chunk = [Float](repeating: 0, count: len / 4) }
            try chunk.withUnsafeMutableBytes { p in
                _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: len, destination: p.baseAddress!)
                try body(UnsafeBufferPointer(start: p.baseAddress!.assumingMemoryBound(to: Float.self), count: len / 4))
            }
        }
        if reader.status == .failed { throw reader.error ?? EditorError.speechUnavailable }
    }

    /// Loudness in dB of every 20 ms window of the whole source, read in a stream (for finding pauses).
    static func energy20ms(_ src: SpeechSource) throws -> (db: [Float], samples: Int) {
        try energy20ms(src, from: src.srcStart, span: src.srcSpan)
    }

    /// Loudness in dB of every 20 ms window of a piece of the source.
    static func energy20ms(_ src: SpeechSource, from: Double, span: Double) throws -> (db: [Float], samples: Int) {
        let win = 320
        var db: [Float] = []
        db.reserveCapacity(Int(max(0, span) * 50) + 50)
        var sum: Float = 0
        var k = 0
        var total = 0
        try stream16k(src, from: from, span: span) { b in
            total += b.count
            for v in b {
                sum += v * v
                k += 1
                if k == win {
                    db.append(10 * log10(sum / Float(win) + 1e-10))
                    sum = 0
                    k = 0
                }
            }
        }
        return (db, total)
    }
}

// MARK: - GigaAM v3 through sherpa-onnx

/// Speech recognition with GigaAM v3 (Russian, with punctuation) via sherpa-onnx. Works offline.
enum GigaEngine {
    private static let sr = 16000
    private static let pad = Int(0.25 * 16000)
    private static let mergeGap = Int(0.45 * 16000)
    private static let maxChunk = 12 * 16000
    /// Guards `cached`. An NSLock (not an unfair lock) because loading the model inside it takes seconds.
    private static let lock = NSLock()
    /// Reviewed `nonisolated(unsafe)`: read and written only while holding `lock`.
    nonisolated(unsafe) private static var cached: SherpaOnnxOfflineRecognizer?

    /// Frees the model (about 250 MB) after recognition; the next recognition loads it again.
    static func releaseModel() {
        lock.lock()
        cached = nil
        lock.unlock()
    }

    static var isModelLoaded: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cached != nil
    }

    private static func recognizer() -> SherpaOnnxOfflineRecognizer {
        lock.lock()
        defer { lock.unlock() }
        if let r = cached { return r }
        let nemo = sherpaOnnxOfflineNemoEncDecCtcModelConfig(model: ModelStore.file(0).path)
        let threads = max(2, min(4, ProcessInfo.processInfo.activeProcessorCount / 2))
        let modelConfig = sherpaOnnxOfflineModelConfig(tokens: ModelStore.file(1).path, nemoCtc: nemo,
                                                       numThreads: threads, provider: "cpu", debug: 0)
        var config = sherpaOnnxOfflineRecognizerConfig(featConfig: sherpaOnnxFeatureConfig(sampleRate: sr, featureDim: 80),
                                                       modelConfig: modelConfig, decodingMethod: "greedy_search")
        let r = SherpaOnnxOfflineRecognizer(config: &config)
        cached = r
        return r
    }

    static func release() { releaseModel() }

    /// Speech segments [start, end) in samples, found by Silero VAD (more sensitive than default:
    /// quiet and fast speech must not be lost).
    private static func speechSegments(_ x: [Float]) -> [(Int, Int)] {
        let silero = sherpaOnnxSileroVadModelConfig(model: ModelStore.file(2).path, threshold: 0.38,
                                                    minSilenceDuration: 0.45, minSpeechDuration: 0.12,
                                                    windowSize: 512, maxSpeechDuration: 20)
        var config = sherpaOnnxVadModelConfig(sileroVad: silero, sampleRate: Int32(sr), numThreads: 1, provider: "cpu", debug: 0)
        let vad = SherpaOnnxVoiceActivityDetectorWrapper(config: &config, buffer_size_in_seconds: 60)
        var segs: [(Int, Int)] = []
        func drain() {
            while !vad.isEmpty() {
                let s = vad.front()
                vad.pop()
                if s.n > 0 { segs.append((s.start, s.start + s.n)) }
            }
        }
        // The detector takes 512-sample windows.
        let win = 512
        var off = 0
        while off < x.count {
            let end = min(off + win, x.count)
            var w = Array(x[off..<end])
            if w.count < win { w += [Float](repeating: 0, count: win - w.count) }
            vad.acceptWaveform(samples: w)
            drain()
            off = end
        }
        vad.flush()
        drain()
        return segs
    }

    /// Cuts a long piece at its quietest point in the middle until it is short enough.
    private static func split(_ x: [Float], _ s: Int, _ e: Int, _ out: inout [(Int, Int)]) {
        if e - s <= maxChunk {
            out.append((s, e))
            return
        }
        let lo = s + Int(Double(e - s) * 0.35), hi = s + Int(Double(e - s) * 0.65)
        let win = sr / 50
        var best = Float.greatestFiniteMagnitude
        var bestAt = (lo + hi) / 2
        var i = lo
        while i + win <= hi {
            var sum: Float = 0
            for k in i..<(i + win) { sum += abs(x[k]) }
            if sum < best {
                best = sum
                bestAt = i + win / 2
            }
            i += win / 2
        }
        split(x, s, bestAt, &out)
        split(x, bestAt, e, &out)
    }

    /// Long videos are read in blocks of 5 minutes (plus 20 s ahead), so memory stays small.
    private static let blockLen = 300.0
    private static let lookAhead = 20.0

    static func recognize(_ src: SpeechSource, progress: @escaping @Sendable (String, Double) -> Void) throws -> [CueBuilder.Word] {
        progress(localized("Loading the GigaAM model…"), 0)
        let rec = recognizer()
        let end = src.srcStart + src.srcSpan
        var cursor = src.srcStart
        var words: [CueBuilder.Word] = []
        while cursor < end - 0.05 {
            try Task.checkCancellation()
            let span = min(blockLen + lookAhead, end - cursor)
            let isLast = cursor + span >= end - 0.01
            let base = (cursor - src.srcStart) / max(0.1, src.srcSpan)
            let share = span / max(0.1, src.srcSpan)
            progress(localized("Extracting sound…"), base)
            let x = try Recognizer.decode16k(src, from: cursor, span: span)
            if x.isEmpty { break }
            progress(localized("Finding where speech is…"), base)
            let parts = speechParts(x)
            let limit = isLast ? x.count : Int(blockLen) * sr
            let chosen = parts.filter { $0.0 < limit }
            let offset = cursor - src.srcStart
            words += try recognizeParts(x, chosen, rec: rec, offset: offset) { f in
                progress(localized("Recognizing speech…"), min(1, base + share * f))
            }
            if isLast { break }
            // The next block starts where the last recognized piece ended: no word is cut or repeated.
            let next = chosen.last.map { cursor + Double($0.1) / Double(sr) } ?? (cursor + blockLen)
            cursor = max(cursor + 30, next)
        }
        // Timeline time: source time divided by speed.
        return words.map { CueBuilder.Word(w: $0.w, s: src.local($0.s), e: src.local($0.e)) }
    }

    /// Speech pieces of a block: found by VAD, widened, glued and split to at most 12 s.
    private static func speechParts(_ x: [Float]) -> [(Int, Int)] {
        let segs = speechSegments(x)
        let n = x.count
        // Widen pieces by 0.25 s on each side and glue close ones: words on the borders are not lost.
        var merged: [(Int, Int)] = []
        for (a, b) in segs {
            let s = max(0, a - pad), e = min(n, b + pad)
            if e <= s { continue }
            if let last = merged.last, s - last.1 < mergeGap, e - last.0 <= 18 * sr {
                merged[merged.count - 1].1 = max(last.1, e)
            } else {
                merged.append((s, e))
            }
        }
        var parts: [(Int, Int)] = []
        for m in merged { split(x, m.0, m.1, &parts) }
        return parts
    }

    private static func recognizeParts(_ x: [Float], _ parts: [(Int, Int)], rec: SherpaOnnxOfflineRecognizer, offset: Double,
                                       progress: (Double) -> Void) throws -> [CueBuilder.Word] {
        let speechTotal = max(1, parts.reduce(0) { $0 + $1.1 - $1.0 })
        var done = 0
        var words: [CueBuilder.Word] = []
        for (ps, pe) in parts {
            try Task.checkCancellation()
            let len = pe - ps
            if len < sr / 5 { continue }
            let chunk = Array(x[ps..<pe])
            var peak: Float = 0.00003
            for v in chunk { peak = max(peak, abs(v)) }
            let gain = max(0.5, min(6, 0.7 / peak))
            // Where the voice really is inside the piece.
            var vs = 0.25, ve = Double(len) / Double(sr) - 0.25
            let w20 = sr / 50
            let thr = max(60 / 32768, peak * 0.06)
            var first = -1, lastI = -1
            var i = 0
            while i + w20 <= len {
                var sum: Float = 0
                for q in i..<(i + w20) { sum += abs(chunk[q]) }
                if sum / Float(w20) > thr {
                    if first < 0 { first = i }
                    lastI = i + w20
                }
                i += w20 / 2
            }
            if first >= 0 && lastI - first > sr / 4 {
                vs = Double(first) / Double(sr)
                ve = Double(lastI) / Double(sr)
            }
            let samples = chunk.map { max(-1, min(1, $0 * gain)) }
            let result = rec.decode(samples: samples, sampleRate: sr)
            words += Self.words(fromTokens: result.tokenList, timestamps: result.timestamps, segmentDuration: Double(len) / Double(sr),
                               offset: offset + Double(ps) / Double(sr), voiceStart: vs, voiceEnd: ve)
            done += len
            progress(Double(done) / Double(speechTotal))
        }
        return words
    }

    /// Words from subword tokens: "▁hel" "lo" "," → "hello,", times in seconds from the piece start.
    /// Without timestamps (or with odd ones) the timing is estimated from word lengths.
    static func words(fromTokens tokens: [String], timestamps tsIn: [Float], segmentDuration segDur: Double, offset: Double,
                      voiceStart vs: Double, voiceEnd ve: Double) -> [CueBuilder.Word] {
        if tokens.isEmpty { return [] }
        var ts = tsIn.map(Double.init)
        var haveTs = ts.count == tokens.count
        if haveTs {
            var prev = -1.0
            for t in ts {
                if t < -0.01 || t > segDur + 1 || t + 0.001 < prev {
                    haveTs = false
                    break
                }
                prev = t
            }
            if haveTs && tokens.count > 3 && ts[ts.count - 1] - ts[0] < 0.05 { haveTs = false }
            // Timestamps are sometimes scaled wrong (words stick at the start or stretch out).
            // The piece has ~0.25 s margins, so the first word is near vs and the last starts near ve - 0.55.
            if haveTs && tokens.count > 3 && ve - vs > 1 {
                let span = ts[ts.count - 1] - ts[0]
                let want = ve - vs - 0.55
                let ratio = span / want
                if ratio < 0.8 || ratio > 1.2 {
                    let k = span > 0.05 ? want / span : 1
                    let t0 = ts[0]
                    ts = ts.map { vs + ($0 - t0) * k }
                }
            }
        }
        let totalChars = tokens.reduce(0) { $0 + max(1, $1.replacingOccurrences(of: "▁", with: "").count) }
        var texts: [String] = []
        var starts: [Double] = []
        var cum = 0
        var sep = true
        for (i, t) in tokens.enumerated() {
            if t == "<unk>" { continue }
            let isSep = t.hasPrefix("▁") || t.hasPrefix(" ")
            let body = t.replacingOccurrences(of: "▁", with: "").replacingOccurrences(of: " ", with: "")
            let time = haveTs ? ts[i] : vs + max(0.1, ve - vs - 0.4) * Double(cum) / Double(max(1, totalChars))
            cum += max(1, body.count)
            if isSep { sep = true }
            if body.isEmpty { continue }
            let punct = body.allSatisfy { ".,!?;:…-—»)".contains($0) }
            if texts.isEmpty || (sep && !punct) {
                texts.append(body)
                starts.append(time)
            } else {
                texts[texts.count - 1] += body
            }
            sep = false
        }
        var out: [CueBuilder.Word] = []
        for i in texts.indices {
            let s = starts[i]
            var e = i + 1 < texts.count ? starts[i + 1] : min(segDur, s + 0.5)
            if e <= s { e = s + 0.2 }
            out.append(CueBuilder.Word(w: texts[i], s: offset + s, e: offset + e))
        }
        return out
    }
}

// MARK: - Apple Speech framework

/// Built-in recognizer, on-device when the language supports it.
enum AppleSpeech {
    static func authorize() async -> Bool {
        await withCheckedContinuation { cont in
            SFSpeechRecognizer.requestAuthorization { @Sendable status in
                cont.resume(returning: status == .authorized)
            }
        }
    }

    /// The audio is split into chunks with overlapping margins; each word is taken from the chunk
    /// where it lies inside the core part, so words on chunk borders are not lost.
    static func recognize(_ src: SpeechSource, localeID: String,
                          progress: @escaping @Sendable (String, Double) -> Void) async throws -> [CueBuilder.Word] {
        guard await authorize() else { throw EditorError.speechDenied }
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: localeID)), recognizer.isAvailable else {
            throw EditorError.speechUnavailable
        }
        let asset = AVURLAsset(url: src.url)
        guard !(try await asset.loadTracks(withMediaType: .audio)).isEmpty else { return [] }
        let onDevice = recognizer.supportsOnDeviceRecognition
        let core: Double = onDevice ? 120 : 50
        let margin: Double = 2
        let from = src.srcStart, to = src.srcStart + src.srcSpan
        var words: [CueBuilder.Word] = []
        var coreStart = from
        while coreStart < to - 0.05 {
            try Task.checkCancellation()
            let coreEnd = min(to, coreStart + core)
            let a = max(from, coreStart - margin), b = min(to, coreEnd + margin)
            let audio = try await exportAudio(asset: asset, start: a, end: b)
            defer { try? FileManager.default.removeItem(at: audio) }
            let found = try await recognizeFile(audio, recognizer: recognizer, onDevice: onDevice)
            for w in found {
                let s = w.s + a
                if s < coreStart || (s >= coreEnd && coreEnd < to) { continue }
                words.append(CueBuilder.Word(w: w.w, s: src.local(s - from), e: src.local(w.e + a - from)))
            }
            coreStart = coreEnd
            progress(localized("listening…"), min(1, (coreStart - from) / max(0.001, to - from)))
        }
        return words
    }

    private static func exportAudio(asset: AVAsset, start: Double, end: Double) async throws -> URL {
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
            throw EditorError.exportFailed
        }
        session.timeRange = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600),
                                        end: CMTime(seconds: end, preferredTimescale: 600))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("m4a")
        try await session.export(to: url, as: .m4a)
        return url
    }

    private static func recognizeFile(_ url: URL, recognizer: SFSpeechRecognizer, onDevice: Bool) async throws -> [CueBuilder.Word] {
        let request = SFSpeechURLRecognitionRequest(url: url)
        request.shouldReportPartialResults = false
        request.addsPunctuation = true
        request.taskHint = .dictation
        request.requiresOnDeviceRecognition = onDevice
        let once = ResumeOnce()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                let task = recognizer.recognitionTask(with: request) { @Sendable result, error in
                    if let error {
                        let code = (error as NSError).code
                        // 1110 / 203 / 301: no speech in this chunk or cancelled, which is not an error here.
                        if code == 1110 || code == 203 || code == 301 {
                            once.run { cont.resume(returning: []) }
                        } else {
                            once.run { cont.resume(throwing: error) }
                        }
                        return
                    }
                    guard let result, result.isFinal else { return }
                    let words = result.bestTranscription.segments.map {
                        CueBuilder.Word(w: $0.substring, s: $0.timestamp, e: $0.timestamp + $0.duration)
                    }
                    once.run { cont.resume(returning: words) }
                }
                once.attach(task)
            }
        } onCancel: {
            once.cancel()
        }
    }
}

/// Resumes a continuation exactly once and lets the task be cancelled.
/// `@unchecked Sendable`: every field is behind `lock`.
private final class ResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    private var task: SFSpeechRecognitionTask?

    func attach(_ t: SFSpeechRecognitionTask) {
        lock.lock()
        task = t
        lock.unlock()
    }

    func cancel() {
        lock.lock()
        let t = task
        lock.unlock()
        t?.cancel()
    }

    func run(_ block: () -> Void) {
        lock.lock()
        defer { lock.unlock() }
        guard !done else { return }
        done = true
        block()
    }
}
