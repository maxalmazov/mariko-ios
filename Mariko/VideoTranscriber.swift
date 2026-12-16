import AVFoundation
import Speech

/// Extracts audio from a video and recognizes speech with per-word timestamps.
enum VideoTranscriber {

    static func requestAuthorization() async -> Bool {
        await withCheckedContinuation { cont in
            SFSpeechRecognizer.requestAuthorization { @Sendable status in
                cont.resume(returning: status == .authorized)
            }
        }
    }

    /// The audio is split into `chunkLength`-second pieces: Apple's server-based
    /// recognition struggles with long recordings, so this removes the length limit.
    static func transcribe(
        videoURL: URL,
        locale: Locale,
        chunkLength: Double = 50,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> [TimedWord] {
        guard await requestAuthorization() else { throw SubtitleError.speechNotAuthorized }
        guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.isAvailable else {
            throw SubtitleError.recognizerUnavailable
        }

        let asset = AVURLAsset(url: videoURL)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        guard !audioTracks.isEmpty else { throw SubtitleError.noAudioTrack }
        let duration = try await asset.load(.duration).seconds

        var words: [TimedWord] = []
        var chunkStart = 0.0

        while chunkStart < duration {
            let length = min(chunkLength, duration - chunkStart)
            if length < 0.3 { break }

            let audioURL = try await exportAudio(asset: asset, start: chunkStart, length: length)
            defer { try? FileManager.default.removeItem(at: audioURL) }

            let chunkWords = try await recognize(url: audioURL, recognizer: recognizer)
            let offset = chunkStart
            words += chunkWords.map {
                TimedWord(text: $0.text, start: $0.start + offset, end: $0.end + offset)
            }

            chunkStart += length
            progress(min(chunkStart / duration, 1))
        }
        return words
    }

    private static func exportAudio(asset: AVAsset, start: Double, length: Double) async throws -> URL {
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
            throw SubtitleError.audioExportFailed
        }
        session.timeRange = CMTimeRange(
            start: CMTime(seconds: start, preferredTimescale: 600),
            duration: CMTime(seconds: length, preferredTimescale: 600)
        )
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("m4a")
        try await session.export(to: url, as: .m4a)
        return url
    }

    private static func recognize(url: URL, recognizer: SFSpeechRecognizer) async throws -> [TimedWord] {
        let request = SFSpeechURLRecognitionRequest(url: url)
        request.shouldReportPartialResults = false
        request.addsPunctuation = true
        // On-device is private and unlimited; otherwise Apple's servers are used.
        if recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
        }

        return try await withCheckedThrowingContinuation { cont in
            let once = ResumeOnce()
            _ = recognizer.recognitionTask(with: request) { @Sendable result, error in
                if let error {
                    let code = (error as NSError).code
                    // 1110 / 203 mean "no speech detected": not an error for a silent chunk.
                    if code == 1110 || code == 203 {
                        once.run { cont.resume(returning: []) }
                    } else {
                        once.run { cont.resume(throwing: error) }
                    }
                    return
                }
                guard let result, result.isFinal else { return }
                let words = result.bestTranscription.segments.map {
                    TimedWord(text: $0.substring, start: $0.timestamp, end: $0.timestamp + $0.duration)
                }
                once.run { cont.resume(returning: words) }
            }
        }
    }
}

/// Makes sure a continuation is resumed exactly once.
private final class ResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    func run(_ block: () -> Void) {
        lock.lock()
        defer { lock.unlock() }
        guard !done else { return }
        done = true
        block()
    }
}

/// Groups words into short subtitle lines.
enum SubtitleBuilder {
    static func makeCues(
        from words: [TimedWord],
        maxWords: Int = 7,
        maxDuration: Double = 3.5,
        maxGap: Double = 0.8
    ) -> [SubtitleCue] {
        var cues: [SubtitleCue] = []
        var current: [TimedWord] = []

        func flush() {
            guard let first = current.first, let last = current.last else { return }
            cues.append(SubtitleCue(
                start: first.start,
                end: last.end,
                text: current.map(\.text).joined(separator: " ")
            ))
            current.removeAll()
        }

        for word in words {
            if let first = current.first, let last = current.last {
                let tooLong = current.count >= maxWords || word.end - first.start > maxDuration
                let pause = word.start - last.end > maxGap
                let sentenceEnd = last.text.last.map { ".?!…".contains($0) } ?? false
                if tooLong || pause || sentenceEnd { flush() }
            }
            current.append(word)
        }
        flush()

        // At least 1 second on screen, a short tail, and no overlaps.
        for i in cues.indices {
            let nextStart = i + 1 < cues.count ? cues[i + 1].start : .greatestFiniteMagnitude
            cues[i].end = min(max(cues[i].end + 0.3, cues[i].start + 1.0), nextStart)
        }
        return cues
    }
}
