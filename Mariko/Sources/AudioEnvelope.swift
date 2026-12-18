import AVFoundation
import Accelerate
import Foundation

/// A volume keyframe: `t` seconds from the start of the track, `pct` % of the track volume (0...100).
struct VolumeKey: Codable, Equatable, Sendable {
    var t: Double
    var pct: Double
}

/// Three-band equalizer, gains in dB.
struct EQ: Codable, Equatable, Sendable {
    var low: Double = 0
    var mid: Double = 0
    var high: Double = 0

    static let range = -12.0...12.0
    var isFlat: Bool { abs(low) < 0.05 && abs(mid) < 0.05 && abs(high) < 0.05 }

    /// Presets shown first; the sliders are under "Advanced".
    static let presets: [(name: String, eq: EQ)] = [
        ("Flat", EQ()),
        ("Clear voice", EQ(low: -4, mid: 3, high: 2)),
        ("Warm", EQ(low: 4, mid: 0, high: -2)),
        ("Bright", EQ(low: -1, mid: 0, high: 5)),
        ("Less bass", EQ(low: -8, mid: 0, high: 0)),
    ]
}

/// Ducking settings in one place, with the presets offered first.
struct DuckingPreset: Equatable {
    let name: String
    let levelPct: Double
    let attack: Double
    let release: Double
    let sensitivity: Double

    static let all = [
        DuckingPreset(name: "Subtle", levelPct: 55, attack: 0.4, release: 0.9, sensitivity: 0.3),
        DuckingPreset(name: "Balanced", levelPct: 25, attack: 0.25, release: 0.6, sensitivity: 0.5),
        DuckingPreset(name: "Strong voice priority", levelPct: 8, attack: 0.15, release: 0.5, sensitivity: 0.8),
    ]

    func matches(_ a: AudioTrack) -> Bool {
        abs(a.duckLevelPct - levelPct) < 0.5 && abs(a.duckAttack - attack) < 0.01
            && abs(a.duckRelease - release) < 0.01 && abs(a.duckSensitivity - sensitivity) < 0.01
    }

    func apply(to a: inout AudioTrack) {
        a.duckLevelPct = levelPct
        a.duckAttack = attack
        a.duckRelease = release
        a.duckSensitivity = sensitivity
    }

    /// Gaps between words shorter than this stay lowered.
    static func bridging(sensitivity s: Double) -> Double { 0.05 + 0.6 * max(0, min(1, s)) }
}

/// Volume over time of one audio track: track volume × keyframes × fades × ducking, as linear ramps.
/// The same ramps feed the player and the export (both use one audio mix).
enum AudioEnvelope {
    /// Keyframe gain (0...1) at `t` seconds from the track start: linear between keys, held outside.
    static func keyGain(_ keys: [VolumeKey], at t: Double) -> Double {
        guard let first = keys.first else { return 1 }
        if keys.count == 1 || t <= first.t { return first.pct / 100 }
        if let last = keys.last, t >= last.t { return last.pct / 100 }
        var lo = 0, hi = keys.count - 1
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if keys[mid].t <= t { lo = mid } else { hi = mid }
        }
        let a = keys[lo], b = keys[hi]
        let f = (t - a.t) / max(1e-6, b.t - a.t)
        return (a.pct + (b.pct - a.pct) * f) / 100
    }

    /// Fade gain at `t` seconds from the start of a sound `length` long.
    static func fadeGain(at t: Double, length: Double, fadeIn: Double, fadeOut: Double) -> Double {
        var g = 1.0
        if fadeIn > 0.01 { g = min(g, max(0, t / fadeIn)) }
        if fadeOut > 0.01 { g = min(g, max(0, (length - t) / fadeOut)) }
        return g
    }

    /// Volume (0...1) of the track at timeline time `t`.
    static func volume(of a: AudioTrack, at t: Double, end: Double, duck: [Ducking.Ramp]) -> Double {
        let local = t - a.start
        let base = min(1, a.volPct / 100)
        var g = base * keyGain(a.volumeKeys, at: local) * fadeGain(at: local, length: end - a.start, fadeIn: a.fadeIn, fadeOut: a.fadeOut)
        if !duck.isEmpty { g *= Ducking.volume(at: t, base: 1, ramps: duck) }
        return max(0, min(1, g))
    }

    /// Ramps for the track over `start...end` (timeline seconds). Breakpoints are every key, fade edge
    /// and ducking ramp, plus points every `step` seconds inside fades so curves stay smooth.
    static func ramps(of a: AudioTrack, end: Double, duck: [Ducking.Ramp], step: Double = 0.1) -> [Ducking.Ramp] {
        let start = a.start
        guard end > start + 0.01 else { return [] }
        var points: [Double] = [start, end]
        for k in a.volumeKeys { points.append(start + k.t) }
        if a.fadeIn > 0.01 { points.append(start + a.fadeIn) }
        if a.fadeOut > 0.01 { points.append(end - a.fadeOut) }
        for r in duck {
            points.append(r.start)
            points.append(r.end)
        }
        points = points.filter { $0 >= start - 1e-9 && $0 <= end + 1e-9 }.sorted()
        var fine: [Double] = []
        for (x, y) in zip(points, points.dropFirst()) where y - x > 1e-4 {
            fine.append(x)
            // Products of ramps are not straight lines: subdivide long segments.
            let n = Int(((y - x) / step).rounded(.up))
            if n > 1 && n < 400 { for k in 1..<n { fine.append(x + (y - x) * Double(k) / Double(n)) } }
        }
        fine.append(end)
        var out: [Ducking.Ramp] = []
        for (x, y) in zip(fine, fine.dropFirst()) {
            let g0 = volume(of: a, at: x, end: end, duck: duck), g1 = volume(of: a, at: y - 1e-6, end: end, duck: duck)
            // Constant runs are merged into one ramp.
            if let last = out.last, abs(last.from - last.to) < 1e-4, abs(g0 - g1) < 1e-4, abs(last.to - g0) < 1e-4 {
                out[out.count - 1].end = y
            } else {
                out.append(Ducking.Ramp(start: x, end: y, from: g0, to: g1))
            }
        }
        return out
    }

    /// Volume steps of the video's own sound: each part's volume, muted where tracks or windows ask.
    /// Changes take 20 ms so there are no clicks.
    static func videoRamps(parts: [(start: Double, end: Double, volume: Double)], muted: [(Double, Double)],
                           base: Double) -> [Ducking.Ramp] {
        func gain(_ t: Double) -> Double {
            if muted.contains(where: { t >= $0.0 && t < $0.1 }) { return 0 }
            let v = parts.first { t >= $0.start && t < $0.end }?.volume ?? 1
            return max(0, min(1, base * v))
        }
        var cuts = Set<Double>()
        for p in parts { cuts.insert(p.start); cuts.insert(p.end) }
        for m in muted { cuts.insert(m.0); cuts.insert(m.1) }
        let edges = cuts.sorted()
        guard let first = edges.first, let last = edges.last, last > first else { return [] }
        var out: [Ducking.Ramp] = []
        var current = gain(first)
        out.append(Ducking.Ramp(start: first, end: first, from: current, to: current))
        for e in edges.dropFirst() where e < last {
            let next = gain(e + 1e-6)
            if abs(next - current) > 1e-4 {
                out.append(Ducking.Ramp(start: e, end: e + 0.02, from: current, to: next))
                current = next
            }
        }
        return out
    }
}

// MARK: - Beats

/// Finds beats in music: onset strength from spectral flux, tempo from its autocorrelation, then a beat
/// grid aligned to the strongest onsets. Times are seconds in the file.
enum BeatDetector {
    static let sampleRate = 11025.0
    static let frame = 1024
    static let hop = 256

    static func detect(url: URL) async throws -> [Double] {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { return [] }
        return try await Task.detached(priority: .utility) {
            let samples = try decode(asset: asset, track: track)
            try Task.checkCancellation()
            return beats(in: samples)
        }.value
    }

    static func decode(asset: AVAsset, track: AVAssetTrack) throws -> [Float] {
        let reader = try AVAssetReader(asset: asset)
        let out = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ])
        guard reader.canAdd(out) else { return [] }
        reader.add(out)
        guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadCorruptFile) }
        var samples: [Float] = []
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
            pointer.withMemoryRebound(to: Float.self, capacity: count) { samples.append(contentsOf: UnsafeBufferPointer(start: $0, count: count)) }
            // Ten minutes is enough to find the beat of a song.
            if Double(samples.count) > sampleRate * 600 { break }
        }
        reader.cancelReading()
        return samples
    }

    /// Onset strength per hop: positive change of log band energies between frames.
    static func onsetStrength(_ x: [Float]) -> [Float] {
        guard x.count >= frame * 2 else { return [] }
        let log2n = vDSP_Length(log2(Double(frame)))
        guard let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else { return [] }
        defer { vDSP_destroy_fftsetup(setup) }
        var window = [Float](repeating: 0, count: frame)
        vDSP_hann_window(&window, vDSP_Length(frame), Int32(vDSP_HANN_NORM))
        let bins = frame / 2
        var prev = [Float](repeating: 0, count: bins)
        var real = [Float](repeating: 0, count: bins), imag = [Float](repeating: 0, count: bins)
        var buf = [Float](repeating: 0, count: frame)
        var mags = [Float](repeating: 0, count: bins)
        var out: [Float] = []
        var pos = 0
        while pos + frame <= x.count {
            vDSP_vmul(Array(x[pos..<(pos + frame)]), 1, window, 1, &buf, 1, vDSP_Length(frame))
            real.withUnsafeMutableBufferPointer { rp in
                imag.withUnsafeMutableBufferPointer { ip in
                    var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                    buf.withUnsafeBufferPointer { bp in
                        bp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: bins) {
                            vDSP_ctoz($0, 2, &split, 1, vDSP_Length(bins))
                        }
                    }
                    vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                    vDSP_zvabs(&split, 1, &mags, 1, vDSP_Length(bins))
                }
            }
            var flux: Float = 0
            for k in 1..<bins {
                let m = log1p(mags[k])
                let d = m - prev[k]
                if d > 0 { flux += d }
                prev[k] = m
            }
            out.append(flux)
            pos += hop
        }
        // The first frame has no previous one.
        if !out.isEmpty { out[0] = 0 }
        return out
    }

    /// Beat times from samples at `sampleRate`.
    static func beats(in x: [Float]) -> [Double] {
        let onset = onsetStrength(x)
        guard onset.count > 32 else { return [] }
        let fps = sampleRate / Double(hop)
        // Remove the slow trend so only sudden changes count.
        let w = Int(fps * 0.5)
        var env = [Float](repeating: 0, count: onset.count)
        var sum: Float = 0
        for i in onset.indices {
            sum += onset[i]
            if i >= w { sum -= onset[i - w] }
            let mean = sum / Float(min(i + 1, w))
            env[i] = max(0, onset[i] - mean)
        }
        guard (env.max() ?? 0) > 0 else { return [] }
        // Tempo: the strongest autocorrelation between 60 and 180 beats per minute, preferring ~110.
        let minLag = Int(fps * 60 / 180), maxLag = Int(fps * 60 / 60)
        var bestLag = 0
        var bestScore: Float = 0
        for lag in minLag...maxLag where lag < env.count / 2 {
            var s: Float = 0
            vDSP_dotpr(env, 1, Array(env[lag...]), 1, &s, vDSP_Length(env.count - lag))
            let bpm = 60 * fps / Double(lag)
            let weight = Float(exp(-pow(log2(bpm / 110), 2) / 0.8))
            let score = s * weight
            if score > bestScore {
                bestScore = score
                bestLag = lag
            }
        }
        guard bestLag > 0 else { return [] }
        // Phase: the offset whose grid collects the most onset strength.
        var bestPhase = 0
        var phaseScore: Float = -1
        for phase in 0..<bestLag {
            var s: Float = 0
            var i = phase
            while i < env.count {
                s += env[i]
                i += bestLag
            }
            if s > phaseScore {
                phaseScore = s
                bestPhase = phase
            }
        }
        // Beats follow the onsets: each one is the strongest onset near one period after the previous one
        // (closer ones preferred), so small tempo errors or drifts do not add up.
        let span = max(1, Int(Double(bestLag) * 0.25))
        let sigma = max(1, Double(bestLag) * 0.12)
        var out: [Double] = []
        var i = bestPhase
        while i < env.count {
            var best = i
            var bestValue: Float = -1
            for k in max(0, i - span)...min(env.count - 1, i + span) {
                let d = Double(k - i) / sigma
                let v = env[k] * Float(exp(-d * d / 2))
                if v > bestValue {
                    bestValue = v
                    best = k
                }
            }
            out.append(Double(best * hop + frame / 2) / sampleRate)
            i = (env[best] > 0 ? best : i) + bestLag
        }
        return out
    }
}

/// Beats of music files: found in the background one file at a time, kept on disk and in memory.
@MainActor
final class BeatStore: ObservableObject {
    static let shared = BeatStore()
    @Published private(set) var version = 0

    private let directory: URL
    private let detect: @Sendable (URL) async throws -> [Double]
    private var cache: [String: [Double]] = [:]
    private var recent: [String] = []
    private var queue: [(file: String, url: URL)] = []
    private var failed = Set<String>()
    private var current: (file: String, task: Task<Void, Never>)?
    let capacity: Int

    init(directory: URL? = nil, capacity: Int = 40,
         detect: @escaping @Sendable (URL) async throws -> [Double] = { try await BeatDetector.detect(url: $0) }) {
        self.directory = directory ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("beats", isDirectory: true)
        self.detect = detect
        self.capacity = capacity
        try? FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
    }

    var isIdle: Bool { current == nil && queue.isEmpty }
    var cachedCount: Int { cache.count }

    /// Beats of `file` when known; otherwise the analysis is queued and nil is returned.
    func beats(file: String, url: URL) -> [Double]? {
        if let b = cache[file] {
            recent.removeAll { $0 == file }
            recent.append(file)
            return b
        }
        guard !failed.contains(file), current?.file != file, !queue.contains(where: { $0.file == file }) else { return nil }
        queue.append((file, url))
        startNext()
        return nil
    }

    func cancelAll() {
        queue.removeAll()
        current?.task.cancel()
        current = nil
    }

    func purge() {
        cache.removeAll()
        recent.removeAll()
    }

    func waitUntilIdle() async {
        while !isIdle { try? await Task.sleep(for: .milliseconds(20)) }
    }

    private func diskURL(_ file: String) -> URL { directory.appendingPathComponent("\(file).v1.beats") }

    private func startNext() {
        guard current == nil, !queue.isEmpty else { return }
        let (file, url) = queue.removeFirst()
        let disk = diskURL(file)
        let detect = self.detect
        let task = Task { [weak self] in
            var result: [Double]?
            if let d = try? Data(contentsOf: disk), let b = try? JSONDecoder().decode([Double].self, from: d) {
                result = b
            } else if let b = try? await detect(url) {
                if let d = try? JSONEncoder().encode(b) { try? d.write(to: disk, options: .atomic) }
                result = b
            }
            guard let self, !Task.isCancelled else { return }
            if let result {
                self.cache[file] = result
                self.recent.append(file)
                while self.recent.count > self.capacity { self.cache.removeValue(forKey: self.recent.removeFirst()) }
                self.version &+= 1
            } else {
                self.failed.insert(file)
            }
            self.current = nil
            self.startNext()
        }
        current = (file, task)
    }

    func removeDiskCopies(except used: Set<String>) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in names where !used.contains(name.replacingOccurrences(of: ".v1.beats", with: "")) {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }
    }
}

extension AudioTrack {
    /// Beats of the file placed on the timeline (with repeats when the track loops), up to `total`.
    func timelineBeats(_ fileBeats: [Double], total: Double) -> [Double] {
        let inPass = fileBeats.filter { $0 >= srcStart && $0 < srcStart + duration }.map { $0 - srcStart }
        guard !inPass.isEmpty, duration > 0.05 else { return [] }
        var out: [Double] = []
        let end = min(self.end(total: total), total)
        var passStart = start
        while passStart < end {
            for b in inPass where passStart + b < end { out.append(passStart + b) }
            if !loop { break }
            passStart += duration
        }
        return out
    }
}
