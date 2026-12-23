import AVFoundation
import Foundation
import Testing
@testable import Mariko

@Suite("Audio envelope")
struct AudioEnvelopeTests {
    @Test func keysInterpolateAndHoldOutside() {
        let keys = [VolumeKey(t: 1, pct: 100), VolumeKey(t: 3, pct: 0)]
        #expect(AudioEnvelope.keyGain(keys, at: 0) == 1)
        #expect(abs(AudioEnvelope.keyGain(keys, at: 2) - 0.5) < 1e-9)
        #expect(AudioEnvelope.keyGain(keys, at: 5) == 0)
        #expect(AudioEnvelope.keyGain([], at: 2) == 1)
    }

    @Test func fadesRiseAndFall() {
        #expect(AudioEnvelope.fadeGain(at: 0, length: 10, fadeIn: 2, fadeOut: 2) == 0)
        #expect(abs(AudioEnvelope.fadeGain(at: 1, length: 10, fadeIn: 2, fadeOut: 2) - 0.5) < 1e-9)
        #expect(AudioEnvelope.fadeGain(at: 5, length: 10, fadeIn: 2, fadeOut: 2) == 1)
        #expect(abs(AudioEnvelope.fadeGain(at: 9.5, length: 10, fadeIn: 2, fadeOut: 2) - 0.25) < 1e-9)
    }

    private func track() -> AudioTrack {
        var a = AudioTrack(file: "m.m4a", name: "M", duration: 10)
        a.start = 2
        return a
    }

    @Test func rampsFollowKeysFadesAndDucking() {
        var a = track()
        a.volPct = 80
        a.fadeIn = 1
        a.volumeKeys = [VolumeKey(t: 4, pct: 100), VolumeKey(t: 6, pct: 50)]
        let duck = Ducking.ramps(speech: [9...10], base: 1, levelPct: 20, attack: 0.5, release: 0.5, total: 12)
        let ramps = AudioEnvelope.ramps(of: a, end: 12, duck: duck)
        func v(_ t: Double) -> Double {
            for r in ramps where t >= r.start && t <= r.end {
                let f = r.end > r.start ? (t - r.start) / (r.end - r.start) : 1
                return r.from + (r.to - r.from) * f
            }
            return -1
        }
        #expect(abs(v(2.5) - 0.4) < 0.02) // half of the fade-in of 80 %
        #expect(abs(v(7) - 0.6) < 0.02) // between keys 100 % and 50 % of 80 %
        #expect(abs(v(9.5) - 0.4 * 0.2) < 0.02) // after the last key (50 %), ducked to 20 %
        // No jumps between consecutive ramps.
        for (x, y) in zip(ramps, ramps.dropFirst()) { #expect(abs(x.to - y.from) < 0.02) }
        #expect(ramps.allSatisfy { $0.from >= 0 && $0.from <= 1 && $0.to >= 0 && $0.to <= 1 })
    }

    @Test func constantTracksGiveOneRamp() {
        var a = track()
        a.volumeKeys = [VolumeKey(t: 0, pct: 70)]
        let ramps = AudioEnvelope.ramps(of: a, end: 12, duck: [])
        #expect(ramps.count == 1)
        #expect(abs(ramps[0].from - 0.7) < 1e-9 && abs(ramps[0].to - 0.7) < 1e-9)
    }

    @Test func videoPartsGetTheirOwnVolume() {
        let ramps = AudioEnvelope.videoRamps(parts: [(0.0, 2.0, 1.0), (2, 4, 0.5), (4, 6, 0.5)].map { VideoSoundPart(start: $0.0, end: $0.1, volume: $0.2) },
                                             muted: [(4.5, 5)], base: 0.8)
        #expect(ramps.first?.from == 0.8)
        #expect(ramps.contains { $0.start == 2 && abs($0.to - 0.4) < 1e-9 && $0.end - $0.start < 0.05 })
        #expect(ramps.contains { $0.start == 4.5 && $0.to == 0 })
        #expect(ramps.contains { $0.start == 5 && abs($0.to - 0.4) < 1e-9 })
        // The boundary 4 between two parts of equal volume changes nothing.
        #expect(!ramps.contains { $0.start == 4 })
    }

    @Test func volumeKeysAreReplacedAndSorted() {
        var keys = VolumeKeys.setting([], at: 3, pct: 50)
        keys = VolumeKeys.setting(keys, at: 1, pct: 150)
        keys = VolumeKeys.setting(keys, at: 3.05, pct: 20)
        #expect(keys.map(\.t) == [1, 3.05])
        #expect(keys[0].pct == 100 && keys[1].pct == 20)
        #expect(VolumeKeys.index(near: 3.2, in: keys, within: 0.25) == 1)
        #expect(VolumeKeys.index(near: 2, in: keys, within: 0.25) == nil)
    }

    @Test func oldTracksAndPartsGetNeutralSound() throws {
        let a = try JSONDecoder().decode(AudioTrack.self, from: Data(#"{"file": "m.m4a", "duration": 3}"#.utf8))
        #expect(a.fadeIn == 0 && a.fadeOut == 0 && a.volumeKeys.isEmpty && a.eq.isFlat && a.noiseReduction == 0)
        #expect(a.duckSensitivity == 0.5)
        let c = try JSONDecoder().decode(Clip.self, from: Data(#"{"file": "a.mp4", "duration": 2, "srcDuration": 2, "dispW": 1, "dispH": 1}"#.utf8))
        #expect(c.volPct == 100)
        let p = try JSONDecoder().decode(Project.self, from: Data(#"{"id": "x", "name": "Old"}"#.utf8))
        #expect(p.videoEq.isFlat && p.videoNoiseReduction == 0)
    }

    @Test func fadesReachThePlayerAndTheExport() async throws {
        let video = try await TestMedia.makeVideo(seconds: 3, in: MediaStore.dir)
        let audio = try TestMedia.makeAudio(seconds: 3, in: MediaStore.dir)
        defer {
            try? FileManager.default.removeItem(at: video)
            try? FileManager.default.removeItem(at: audio)
        }
        var project = TestMedia.project(file: video.lastPathComponent, duration: 3)
        var music = AudioTrack(file: audio.lastPathComponent, name: "Music", duration: 3)
        music.fadeIn = 1
        project.audios = [music]
        for size in [CGSize(width: 960, height: 720), CGSize(width: 160, height: 120)] {
            let built = try await CompositionBuilder.build(project: project, renderSize: size, fps: 24, subtitles: nil)
            let params = try #require(built.audioMix?.inputParameters.last)
            let v = try #require(params.volume(at: 0.5))
            #expect(abs(v - 0.5) < 0.03)
            #expect(abs((params.volume(at: 2) ?? 0) - 1) < 0.01)
        }
    }
}

@Suite("Ducking presets")
struct DuckingPresetTests {
    @Test func presetsApplyAndAreRecognized() {
        var a = AudioTrack(file: "m", name: "m", duration: 5)
        for p in DuckingPreset.all {
            p.apply(to: &a)
            #expect(p.matches(a))
            #expect(DuckingPreset.all.filter { $0.matches(a) }.count == 1)
        }
        a.duckLevelPct = 33
        #expect(!DuckingPreset.all.contains { $0.matches(a) })
    }

    @Test func defaultsAreTheBalancedPreset() {
        #expect(DuckingPreset.all[1].matches(AudioTrack(file: "m", name: "m", duration: 5)))
        // The balanced sensitivity keeps the old bridging of 0.35 s.
        #expect(abs(DuckingPreset.bridging(sensitivity: 0.5) - 0.35) < 1e-9)
    }

    @Test func higherSensitivityBridgesLongerGaps() {
        var p = TestMedia.project(file: "x.mp4", duration: 10)
        p.clips[0].cues = [Cue(start: 1, end: 1.3, text: "a", wordStarts: [1]), Cue(start: 1.8, end: 2.1, text: "b", wordStarts: [1.8])]
        let low = Ducking.speechIntervals(in: p, bridging: DuckingPreset.bridging(sensitivity: 0))
        let high = Ducking.speechIntervals(in: p, bridging: DuckingPreset.bridging(sensitivity: 1))
        #expect(low.count == 2)
        #expect(high.count == 1)
    }
}

@Suite("Equalizer and noise")
struct EQTests {
    /// RMS of a sine of `hz` after the filter.
    private func rms(_ f: FxProcessor.Biquad, hz: Double) -> Double {
        var b = f
        let sr = 44100.0
        var sum = 0.0
        let n = 44100
        for i in 0..<n {
            let y = b.run(sin(2 * .pi * hz * Double(i) / sr))
            if i > n / 2 { sum += y * y }
        }
        return (sum / Double(n / 2)).squareRoot()
    }

    @Test func bandsBoostAndCutWhereTheyShould() {
        let flat = 1 / 2.0.squareRoot()
        #expect(rms(.shelf(150, gainDb: 12, high: false, sr: 44100), hz: 50) > flat * 3)
        #expect(rms(.shelf(150, gainDb: -12, high: false, sr: 44100), hz: 50) < flat / 3)
        #expect(abs(rms(.shelf(150, gainDb: 12, high: false, sr: 44100), hz: 8000) - flat) < 0.05)
        #expect(rms(.peak(1200, gainDb: 12, q: 0.8, sr: 44100), hz: 1200) > flat * 3)
        #expect(abs(rms(.peak(1200, gainDb: 12, q: 0.8, sr: 44100), hz: 60) - flat) < 0.08)
        #expect(rms(.shelf(6000, gainDb: 12, high: true, sr: 44100), hz: 12000) > flat * 3)
    }

    @Test func neutralSettingsNeedNoTap() {
        #expect(FxProcessor(kind: 0, gain: 1).isNeutral)
        #expect(!FxProcessor(kind: 0, gain: 1, eq: EQ(low: 3)).isNeutral)
        #expect(!FxProcessor(kind: 0, gain: 1, noiseReduction: 0.5).isNeutral)
        #expect(AudioTap.make(kind: 0, gain: 1) == nil)
        #expect(AudioTap.make(kind: 0, gain: 1, eq: EQ(high: 4)) != nil)
    }

    @Test func noiseReductionLowersSteadyNoiseButKeepsLoudSound() throws {
        let sr = 44100.0
        let frames = Int(sr * 3)
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: sr, channels: 1))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
        buffer.frameLength = AVAudioFrameCount(frames)
        let data = try #require(buffer.floatChannelData)[0]
        var seed: UInt64 = 7
        for i in 0..<frames {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            let noise = (Double(seed >> 33) / Double(1 << 31) - 0.5) * 0.004
            // Two seconds of quiet hiss, then a loud tone over it.
            let tone = i >= Int(sr * 2) ? 0.5 * sin(2 * .pi * 440 * Double(i) / sr) : 0
            data[i] = Float(noise + tone)
        }
        func level(_ range: Range<Int>) -> Double {
            (range.reduce(0.0) { $0 + Double(data[$1]) * Double(data[$1]) } / Double(range.count)).squareRoot()
        }
        let noiseBefore = level(Int(sr * 1.5)..<Int(sr * 1.9))
        let toneBefore = level(Int(sr * 2.5)..<Int(sr * 2.9))
        let fx = FxProcessor(kind: 0, gain: 1, noiseReduction: 1)
        fx.prepare(sampleRate: sr, channels: 1)
        fx.process(UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList), frames: frames, interleaved: false, channels: 1)
        #expect(level(Int(sr * 1.5)..<Int(sr * 1.9)) < noiseBefore / 4)
        #expect(level(Int(sr * 2.5)..<Int(sr * 2.9)) > toneBefore * 0.7)
    }
}

@Suite("Beats")
struct BeatTests {
    /// Clicks every `period` seconds at the detector's sample rate.
    private func clicks(period: Double, seconds: Double, offset: Double = 0.1) -> [Float] {
        let sr = BeatDetector.sampleRate
        var x = [Float](repeating: 0, count: Int(sr * seconds))
        var t = offset
        while t < seconds - 0.05 {
            let i = Int(t * sr)
            for k in 0..<200 where i + k < x.count { x[i + k] = Float(sin(Double(k) * 0.9) * exp(-Double(k) / 40)) }
            t += period
        }
        return x
    }

    @Test func findsAStableBeat() {
        let beats = BeatDetector.beats(in: clicks(period: 0.5, seconds: 12))
        #expect(beats.count >= 20)
        let gaps = zip(beats, beats.dropFirst()).map { $1 - $0 }
        let median = gaps.sorted()[gaps.count / 2]
        #expect(abs(median - 0.5) < 0.03)
        // Beats sit on the clicks.
        let onClick = beats.filter { b in
            let k = ((b - 0.1) / 0.5).rounded()
            return abs(b - (0.1 + k * 0.5)) < 0.06
        }
        #expect(Double(onClick.count) / Double(beats.count) > 0.8)
    }

    @Test func silenceHasNoBeats() {
        #expect(BeatDetector.beats(in: [Float](repeating: 0, count: 11025 * 5)).isEmpty)
        #expect(BeatDetector.beats(in: []).isEmpty)
    }

    @Test func beatsArePlacedOnTheTimelineWithRepeats() {
        var a = AudioTrack(file: "m", name: "m", duration: 2)
        a.start = 10
        a.srcStart = 1
        a.loop = true
        let t = a.timelineBeats([0.5, 1.5, 2.5, 3.5], total: 15)
        #expect(t == [10.5, 11.5, 12.5, 13.5, 14.5])
        a.loop = false
        #expect(a.timelineBeats([0.5, 1.5, 2.5, 3.5], total: 15) == [10.5, 11.5])
    }

    @MainActor
    @Test func beatsAreFoundOnceAndKeptOnDisk() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("beats-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let counter = BeatCounter()
        let detect: @Sendable (URL) async throws -> [Double] = { _ in
            counter.add()
            return [0.5, 1.0]
        }
        let store = BeatStore(directory: dir, detect: detect)
        #expect(store.beats(file: "song.mp3", url: URL(fileURLWithPath: "/dev/null")) == nil)
        await store.waitUntilIdle()
        #expect(store.beats(file: "song.mp3", url: URL(fileURLWithPath: "/dev/null")) == [0.5, 1.0])
        let again = BeatStore(directory: dir, detect: detect)
        _ = again.beats(file: "song.mp3", url: URL(fileURLWithPath: "/dev/null"))
        await again.waitUntilIdle()
        #expect(again.beats(file: "song.mp3", url: URL(fileURLWithPath: "/dev/null")) == [0.5, 1.0])
        #expect(counter.count == 1)
    }

    @Test func snappingIncludesBeats() {
        let s = Snapper.targets(of: TestMedia.project(file: "x.mp4", duration: 10), excluding: .none, playhead: nil, beats: [3.3])
        #expect(s.snap(3.35, tolerance: 0.1) == 3.3)
        let noParts = Snapper.targets(of: TestMedia.project(file: "x.mp4", duration: 10), excluding: .none, playhead: nil, beats: [],
                                      includeParts: false)
        #expect(noParts.targets.isEmpty)
    }
}

private final class BeatCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func add() { lock.withLock { n += 1 } }
    var count: Int { lock.withLock { n } }
}
