import AVFoundation
import Foundation
import os

/// Loudness outline of a sound for the timeline, at several resolutions.
///
/// Level 0 keeps one peak (0...255, absolute sample maximum) per 5 ms; every next level halves the rate,
/// so a zoomed-out timeline reads a few hundred values instead of every sample.
struct WaveformData: Equatable, Sendable {
    static let baseRate = 200.0
    /// Peaks per second of each level.
    let levels: [[UInt8]]

    init(base: [UInt8]) {
        var levels = [base]
        var cur = base
        while cur.count > 64 {
            var next = [UInt8](repeating: 0, count: (cur.count + 1) / 2)
            for i in next.indices {
                let a = cur[2 * i], b = 2 * i + 1 < cur.count ? cur[2 * i + 1] : 0
                next[i] = max(a, b)
            }
            levels.append(next)
            cur = next
        }
        self.levels = levels
    }

    var duration: Double { Double(levels[0].count) / Self.baseRate }
    var byteCount: Int { levels.reduce(0) { $0 + $1.count } }

    /// `count` values (0...1) for the source range `t0..<t1`: the loudest peak of each bucket,
    /// read from the coarsest level that still has at least one peak per bucket.
    func peaks(from t0: Double, to t1: Double, count: Int) -> [Float] {
        guard count > 0, t1 > t0 else { return [] }
        let perBucket = (t1 - t0) / Double(count) * Self.baseRate
        var level = 0
        while level + 1 < levels.count, perBucket >= Double(1 << (level + 1)) { level += 1 }
        let data = levels[level]
        let rate = Self.baseRate / Double(1 << level)
        var out = [Float](repeating: 0, count: count)
        let bucket = (t1 - t0) / Double(count)
        for i in 0..<count {
            let a = Int(((t0 + Double(i) * bucket) * rate).rounded(.down))
            let b = max(a + 1, Int(((t0 + Double(i + 1) * bucket) * rate).rounded(.up)))
            var m: UInt8 = 0
            var k = max(0, a)
            let end = min(data.count, b)
            while k < end {
                if data[k] > m { m = data[k] }
                k += 1
            }
            out[i] = Float(m) / 255
        }
        return out
    }
}

enum WaveformBuilder {
    /// Decodes the sound to mono 8 kHz in the background and keeps the peak of each 5 ms.
    /// Throws `CancellationError` when cancelled; a file without sound gives an empty outline.
    static func build(url: URL) async throws -> WaveformData {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { return WaveformData(base: []) }
        return try await Task.detached(priority: .utility) { try read(asset: asset, track: track) }.value
    }

    static let sampleRate = 8000.0

    static func read(asset: AVAsset, track: AVAssetTrack) throws -> WaveformData {
        let reader = try AVAssetReader(asset: asset)
        let out = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ])
        out.alwaysCopiesSampleData = false
        guard reader.canAdd(out) else { return WaveformData(base: []) }
        reader.add(out)
        guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadCorruptFile) }
        let window = Int(sampleRate / WaveformData.baseRate)
        var base: [UInt8] = []
        var peak: Float = 0
        var filled = 0
        var n = 0
        while let buffer = out.copyNextSampleBuffer() {
            n += 1
            if n % 32 == 0, Task.isCancelled {
                reader.cancelReading()
                throw CancellationError()
            }
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            var length = 0
            var pointer: UnsafeMutablePointer<Int8>?
            guard CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &length,
                                              dataPointerOut: &pointer) == kCMBlockBufferNoErr, let pointer else { continue }
            let count = length / MemoryLayout<Float>.size
            pointer.withMemoryRebound(to: Float.self, capacity: count) { s in
                for i in 0..<count {
                    let v = abs(s[i])
                    if v > peak { peak = v }
                    filled += 1
                    if filled == window {
                        base.append(UInt8(min(255, (peak.squareRoot() * 255).rounded())))
                        peak = 0
                        filled = 0
                    }
                }
            }
        }
        if filled > 0 { base.append(UInt8(min(255, (peak.squareRoot() * 255).rounded()))) }
        if reader.status == .failed { throw reader.error ?? CocoaError(.fileReadCorruptFile) }
        return WaveformData(base: base)
    }
}

/// Waveforms of media files for the timeline: made in the background one file at a time, kept on disk
/// (they never change: media files are not edited in place) and in a memory cache of bounded size.
@MainActor
final class WaveformStore: ObservableObject {
    static let shared = WaveformStore()
    static let formatVersion = 1

    /// Bumped when a new waveform is ready, so the timeline redraws.
    @Published private(set) var version = 0

    private let memoryBudget: Int
    private let directory: URL
    private let build: @Sendable (URL) async throws -> WaveformData
    private var cache: [String: WaveformData] = [:]
    private var recent: [String] = []
    private var queue: [(file: String, url: URL)] = []
    private var failed = Set<String>()
    private var current: (file: String, task: Task<Void, Never>)?

    init(memoryBudget: Int = 24 << 20, directory: URL? = nil,
         build: @escaping @Sendable (URL) async throws -> WaveformData = { try await WaveformBuilder.build(url: $0) }) {
        self.memoryBudget = memoryBudget
        self.directory = directory ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("waveforms", isDirectory: true)
        self.build = build
        try? FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
    }

    var cachedBytes: Int { cache.values.reduce(0) { $0 + $1.byteCount } }
    var isIdle: Bool { current == nil && queue.isEmpty }

    /// The waveform of `file` if it is ready; otherwise it is queued and nil is returned.
    func data(file: String, url: URL) -> WaveformData? {
        if let d = cache[file] {
            touch(file)
            return d
        }
        guard !failed.contains(file), current?.file != file, !queue.contains(where: { $0.file == file }) else { return nil }
        queue.append((file, url))
        startNext()
        return nil
    }

    /// Stops pending work and forgets the queue (the editor is closing or another project opens).
    func cancelAll() {
        queue.removeAll()
        current?.task.cancel()
        current = nil
    }

    /// Memory warning: keeps nothing in memory; the disk copies stay.
    func purge() {
        cache.removeAll()
        recent.removeAll()
    }

    /// Waits until nothing is queued or being made (tests).
    func waitUntilIdle() async {
        while !isIdle { try? await Task.sleep(for: .milliseconds(20)) }
    }

    private func diskURL(_ file: String) -> URL {
        directory.appendingPathComponent("\(file).v\(Self.formatVersion).wave")
    }

    private func touch(_ file: String) {
        recent.removeAll { $0 == file }
        recent.append(file)
    }

    private func store(_ d: WaveformData, for file: String) {
        cache[file] = d
        touch(file)
        while cachedBytes > memoryBudget, recent.count > 1 {
            cache.removeValue(forKey: recent.removeFirst())
        }
        version &+= 1
    }

    private func startNext() {
        guard current == nil, !queue.isEmpty else { return }
        let (file, url) = queue.removeFirst()
        let disk = diskURL(file)
        let build = self.build
        let task = Task { [weak self] in
            let result: WaveformData?
            if let bytes = try? await Task.detached(priority: .utility, operation: { try Data(contentsOf: disk) }).value {
                result = WaveformData(base: [UInt8](bytes))
            } else {
                do {
                    let d = try await build(url)
                    try? Data(d.levels[0]).write(to: disk, options: .atomic)
                    result = d
                } catch {
                    result = nil
                }
            }
            guard let self, !Task.isCancelled else { return }
            if let result { self.store(result, for: file) } else { self.failed.insert(file) }
            self.current = nil
            self.startNext()
        }
        current = (file, task)
    }

    /// Removes disk copies of files that are no longer used by any project.
    func removeDiskCopies(except used: Set<String>) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        let suffix = ".v\(Self.formatVersion).wave"
        for name in names {
            let file = name.hasSuffix(suffix) ? String(name.dropLast(suffix.count)) : name
            if !used.contains(file) {
                try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
            }
        }
    }
}

/// Speech marks for the timeline, in timeline seconds: where words are spoken, long gaps between
/// them and filler words. Built from subtitle word timings; recognition can be wrong, so these marks
/// only show what was recognized and never change anything by themselves.
struct SpeechMarks: Equatable {
    struct Filler: Equatable {
        let time: ClosedRange<Double>
        let word: String
    }

    var speech: [ClosedRange<Double>] = []
    var pauses: [ClosedRange<Double>] = []
    var fillers: [Filler] = []

    static func make(for project: Project, pauseThreshold: Double) -> SpeechMarks {
        var marks = SpeechMarks()
        // Words closer than 0.12 s are one stretch of speech.
        marks.speech = Ducking.speechIntervals(in: project, bridging: 0.12)
        for (a, b) in zip(marks.speech, marks.speech.dropFirst()) where b.lowerBound - a.upperBound >= pauseThreshold {
            marks.pauses.append(a.upperBound...b.lowerBound)
        }
        var off = 0.0
        for c in project.clips {
            for h in SmartCut.findFillers(c.cues, enabled: SmartCut.all) where h.s < c.duration {
                marks.fillers.append(Filler(time: (off + h.s)...(off + min(h.e, c.duration)), word: h.word))
            }
            off += c.duration
        }
        return marks
    }
}

extension Editor {
    /// Speech marks for the timeline, made again only when subtitles, parts or voice tracks change.
    func speechMarks() -> SpeechMarks {
        var h = Hasher()
        h.combine(prefs.layers.pauseThreshold)
        for c in project.clips {
            h.combine(c.id)
            h.combine(c.duration)
            for q in c.cues {
                h.combine(q.start)
                h.combine(q.end)
                h.combine(q.text)
            }
        }
        for a in project.audios where a.voice || a.subs {
            h.combine(a.start)
            h.combine(a.cues.count)
            h.combine(a.cues.last?.end)
        }
        let key = h.finalize()
        if let cached = speechMarksCache, cached.key == key { return cached.marks }
        let marks = SpeechMarks.make(for: project, pauseThreshold: prefs.layers.pauseThreshold)
        speechMarksCache = (key, marks)
        return marks
    }
}
