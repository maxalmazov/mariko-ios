import AVFoundation
import Foundation
import Testing
@testable import Mariko

@Suite("Measured noise floor")
struct NoiseFloorTests {
    private let sr = 16000.0

    /// Speech-like bursts of a tone (`on` seconds of sound, `off` seconds of pause) over steady noise.
    private func recording(seconds: Double, tone: Double, on: Double, off: Double, noise: Double, sr: Double) -> [Float] {
        var seed: UInt64 = 7
        return (0..<Int(seconds * sr)).map { i in
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            let n = (Double(seed >> 33) / Double(1 << 31) * 2 - 1) * noise
            let t = Double(i) / sr
            let sounding = t.truncatingRemainder(dividingBy: on + off) < on
            return Float(n + (sounding ? tone * sin(2 * .pi * 300 * t) : 0))
        }
    }

    private func windows(_ x: [Float]) -> [Float] {
        let n = Int(sr / 50)
        return stride(from: 0, to: x.count - n + 1, by: n).map { i in
            10 * log10(x[i..<(i + n)].reduce(Float(0)) { $0 + $1 * $1 } / Float(n) + 1e-10)
        }
    }

    private func process(_ x: [Float], sr: Double, starts: [NoiseStart]) throws -> [Float] {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: sr, channels: 1))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(x.count)))
        buffer.frameLength = AVAudioFrameCount(x.count)
        let data = try #require(buffer.floatChannelData)[0]
        for i in x.indices { data[i] = x[i] }
        let fx = FxProcessor(kind: 0, gain: 1, noiseReduction: 1, noiseStarts: starts)
        fx.prepare(sampleRate: sr, channels: 1)
        fx.process(UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList), frames: x.count, interleaved: false, channels: 1)
        return x.indices.map { data[$0] }
    }

    private func rms(_ x: ArraySlice<Float>) -> Double { (x.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(x.count)).squareRoot() }

    @Test func loudBackgroundNoiseIsMeasuredAndRemoved() throws {
        // A second of speech, a second of pause, with noise far above the old fixed start.
        let x = recording(seconds: 12, tone: 0.5, on: 1, off: 1, noise: 0.02, sr: sr)
        let level = try #require(NoiseFloor.level(windows: windows(x)))
        #expect(level > 0.015 && level < 0.05)
        // The end of the last pause and the middle of the last burst.
        let pause = Int(11.7 * sr)..<Int(11.95 * sr), speech = Int(10.4 * sr)..<Int(10.8 * sr)
        let measured = try process(x, sr: sr, starts: [NoiseStart(time: 0, level: level)])
        #expect(rms(measured[pause]) < rms(x[pause]) / 3)
        #expect(rms(measured[speech]) > rms(x[speech]) * 0.9)
        // The fixed start missed this noise: that was the bug.
        let fixed = try process(x, sr: sr, starts: [])
        #expect(rms(fixed[pause]) > rms(x[pause]) * 0.9)
    }

    @Test func aCleanRecordingStartsFromTheLowestLevel() throws {
        let x = recording(seconds: 12, tone: 0.3, on: 1, off: 1, noise: 0.0002, sr: sr)
        #expect(NoiseFloor.level(windows: windows(x)) == NoiseFloor.fallback)
    }

    @Test func steadySpeechAndMusicAreNeverNoise() {
        // Uninterrupted speech: short dips between syllables are not pauses.
        #expect(NoiseFloor.level(windows: windows(recording(seconds: 12, tone: 0.4, on: 0.15, off: 0.06, noise: 0.001, sr: sr))) == nil)
        // Steady music.
        #expect(NoiseFloor.level(windows: windows(recording(seconds: 12, tone: 0.3, on: 1, off: 0, noise: 0, sr: sr))) == nil)
        // Quiet passages of music that are still loud for a background.
        let loudAndQuiet = [Float](repeating: -8, count: 300) + [Float](repeating: -24, count: 300)
        #expect(NoiseFloor.level(windows: loudAndQuiet) == nil)
        // Too short to tell.
        #expect(NoiseFloor.level(windows: [-60, -10]) == nil)
    }

    @Test func longSteadySoundAboveTheNoiseStaysOpen() throws {
        // Soft but steady music right above the noise level for ten seconds must not become the new "noise".
        let x = recording(seconds: 10, tone: 0.12, on: 1, off: 0, noise: 0, sr: sr)
        let y = try process(x, sr: sr, starts: [NoiseStart(time: 0, level: 0.03)])
        #expect(rms(y[Int(9 * sr)..<Int(10 * sr)]) > rms(x[Int(9 * sr)..<Int(10 * sr)]) * 0.9)
    }

    @Test func longRecordingsAreSampledEvenly() {
        #expect(NoiseFloor.pieces(start: 3, span: 60).count == 1)
        let p = NoiseFloor.pieces(start: 10, span: 3600)
        #expect(p.count == 24)
        #expect(p.first?.from == 10)
        #expect(abs((p.last.map { $0.from + $0.span } ?? 0) - 3610) < 0.001)
        #expect(abs(p.reduce(0) { $0 + $1.span } - 120) < 0.001)
    }

    @Test func partsOfOneRecordingShareOneLevel() async throws {
        let reads = Counter()
        let store = NoiseFloorStore { source in
            reads.increment()
            return source.url.lastPathComponent == "a.mov" ? 0.02 : 0.004
        }
        func clip(_ file: String, _ start: Double) -> Clip {
            Clip(file: file, name: file, duration: 2, srcStart: start, srcDuration: 20, dispW: 10, dispH: 10, hasAudio: true)
        }
        let parts = [(clip("a.mov", 0), 0.0), (clip("a.mov", 8), 2.0), (clip("b.mov", 0), 4.0), (clip("a.mov", 4), 6.0)]
        let starts = try await store.starts(for: parts.map { (clip: $0.0, start: $0.1) })
        #expect(starts == [NoiseStart(time: 0, level: 0.02), NoiseStart(time: 4, level: 0.004), NoiseStart(time: 6, level: 0.02)])
        #expect(reads.count == 2)
        _ = try await store.starts(for: parts.map { (clip: $0.0, start: $0.1) })
        #expect(reads.count == 2)
    }
}
