import AVFoundation
import Speech

/// Speech recognition with Apple's Speech framework, on-device when the language supports it.
enum Recognizer {
    static func authorize() async -> Bool {
        await withCheckedContinuation { cont in
            SFSpeechRecognizer.requestAuthorization { @Sendable status in
                cont.resume(returning: status == .authorized)
            }
        }
    }

    /// Recognizes the clip's segment and returns subtitle lines in clip-local time.
    /// The audio is split into chunks with overlapping margins; each word is taken from the chunk
    /// where it lies inside the core part, so words on chunk borders are not lost.
    static func transcribe(clip: Clip, localeID: String, maxChars: Int,
                           progress: @escaping @Sendable (Double) -> Void) async throws -> [Cue] {
        guard await authorize() else { throw EditorError.speechDenied }
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: localeID)), recognizer.isAvailable else {
            throw EditorError.speechUnavailable
        }
        let asset = AVURLAsset(url: clip.url)
        guard !(try await asset.loadTracks(withMediaType: .audio)).isEmpty else { return [] }

        let onDevice = recognizer.supportsOnDeviceRecognition
        let core: Double = onDevice ? 120 : 50
        let margin: Double = 2
        let from = clip.srcStart, to = clip.srcStart + clip.srcSpan
        var words: [CueBuilder.Word] = []
        var coreStart = from
        while coreStart < to - 0.05 {
            try Task.checkCancellation()
            let coreEnd = min(to, coreStart + core)
            let a = max(from, coreStart - margin), b = min(to, coreEnd + margin)
            let audio = try await exportAudio(asset: asset, start: a, end: b)
            defer { try? FileManager.default.removeItem(at: audio) }
            let found = try await recognize(url: audio, recognizer: recognizer, onDevice: onDevice)
            for w in found {
                let s = w.s + a
                // Keep the word only where its start lies in this chunk's core part.
                if s < coreStart || (s >= coreEnd && coreEnd < to) { continue }
                words.append(CueBuilder.Word(w: w.w, s: (s - from) / clip.speed, e: (w.e + a - from) / clip.speed))
            }
            coreStart = coreEnd
            progress(min(1, (coreStart - from) / max(0.001, to - from)))
        }
        words.sort { $0.s < $1.s }
        var cues = CueBuilder.build(words, maxChars: maxChars)
        for i in cues.indices {
            cues[i].end = min(cues[i].end, clip.duration)
            cues[i].clampWords()
        }
        return cues.filter { $0.end > $0.start }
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

    private static func recognize(url: URL, recognizer: SFSpeechRecognizer, onDevice: Bool) async throws -> [CueBuilder.Word] {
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
                        // 1110 / 203: no speech in this chunk, which is not an error.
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
