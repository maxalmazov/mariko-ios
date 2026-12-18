import AVFoundation
import Foundation
import Testing
@testable import Mariko

@Suite("Music ducking")
struct DuckingTests {
    private let speech: [ClosedRange<Double>] = [2...4]

    @Test func musicIsLowerDuringSpeech() {
        let r = Ducking.ramps(speech: speech, base: 0.8, levelPct: 25, attack: 0.25, release: 0.5, total: 10)
        #expect(abs(Ducking.volume(at: 3, base: 0.8, ramps: r) - 0.2) < 1e-9)
        #expect(Ducking.volume(at: 1, base: 0.8, ramps: r) == 0.8)
    }

    @Test func musicReturnsAfterSpeech() {
        let r = Ducking.ramps(speech: speech, base: 0.8, levelPct: 25, attack: 0.25, release: 0.5, total: 10)
        #expect(Ducking.volume(at: 4.6, base: 0.8, ramps: r) == 0.8)
        #expect(Ducking.volume(at: 9, base: 0.8, ramps: r) == 0.8)
        // Halfway through the release it is halfway back.
        #expect(abs(Ducking.volume(at: 4.25, base: 0.8, ramps: r) - 0.5) < 1e-9)
    }

    @Test func overlappingAndCloseSpeechIsMerged() {
        let merged = Ducking.merged([1...2, 1.5...3, 3.2...4, 8...9], bridging: 0.35)
        #expect(merged == [1...4, 8...9])
        // Close enough for the fades to meet: one dip, not two.
        let r = Ducking.ramps(speech: [1...2, 2.5...3], base: 1, levelPct: 20, attack: 0.25, release: 0.5, total: 10)
        #expect(r.count == 2)
        #expect(Ducking.volume(at: 2.25, base: 1, ramps: r) == 0.2)
    }

    @Test func transitionsAreSmooth() {
        let r = Ducking.ramps(speech: [1...2, 5...6], base: 1, levelPct: 10, attack: 0.3, release: 0.6, total: 10)
        var previous = Ducking.volume(at: 0, base: 1, ramps: r)
        var t = 0.0
        while t < 10 {
            t += 0.01
            let v = Ducking.volume(at: t, base: 1, ramps: r)
            // At most the steepest ramp (0.9 over 0.3 s) per 10 ms, plus rounding.
            #expect(abs(v - previous) <= 0.9 / 0.3 * 0.01 + 1e-6)
            previous = v
        }
        #expect(r.allSatisfy { $0.end > $0.start })
        #expect(zip(r, r.dropFirst()).allSatisfy { $0.end <= $1.start })
    }

    @Test func noSpeechChangesNothing() {
        #expect(Ducking.ramps(speech: [], base: 1, levelPct: 20, attack: 0.25, release: 0.5, total: 10).isEmpty)
        #expect(Ducking.ramps(speech: speech, base: 1, levelPct: 100, attack: 0.25, release: 0.5, total: 10).isEmpty)
    }

    @Test func speechComesFromWordsAcrossParts() {
        var project = TestMedia.project(file: "a.mov", duration: 5)
        project.clips.append(Clip(file: "b.mov", name: "B", duration: 5, srcStart: 0, srcDuration: 5, dispW: 1, dispH: 1, hasAudio: true))
        project.clips[0].cues = [Cue(start: 1, end: 2, text: "one two", wordStarts: [1, 1.5])]
        project.clips[1].cues = [Cue(start: 0.5, end: 1, text: "three", wordStarts: [0.5])]
        var voice = AudioTrack(file: "v.m4a", name: "Voice", duration: 2)
        voice.voice = true
        voice.start = 8
        voice.cues = [Cue(start: 0, end: 1, text: "four", wordStarts: [0])]
        project.audios = [voice]
        let s = Ducking.speechIntervals(in: project)
        // "one two" (a short pause between the words is bridged), "three" in the second part (starts at 5),
        // and "four" in the voice track at 8.
        #expect(s.count == 3)
        #expect(s[0].lowerBound == 1 && s[0].upperBound <= 2)
        #expect(abs(s[1].lowerBound - 5.5) < 1e-9)
        #expect(s[2].lowerBound == 8)
    }

    @Test func editedSubtitlesRebuildTheSound() {
        var project = TestMedia.project(file: "a.mov", duration: 5)
        project.clips[0].cues = [Cue(start: 1, end: 2, text: "hello")]
        var music = AudioTrack(file: "m.m4a", name: "M", duration: 5)
        project.audios = [music]
        var edited = project
        edited.clips[0].cues = [Cue(start: 3, end: 4, text: "hello")]
        // Without ducking subtitles do not matter for the sound.
        #expect(edited.compositionSignature() == project.compositionSignature())
        music.duck = true
        project.audios = [music]
        edited.audios = [music]
        #expect(edited.compositionSignature() != project.compositionSignature())
    }

    @Test func oldTracksHaveDuckingOff() throws {
        let json = #"{"file": "old.m4a", "name": "Old", "duration": 3}"#
        let track = try JSONDecoder().decode(AudioTrack.self, from: Data(json.utf8))
        #expect(!track.duck)
        #expect(track.duckLevelPct == 25)
    }

    @Test func previewAndExportGetTheSameVolumeRamps() async throws {
        let video = try await TestMedia.makeVideo(seconds: 3, in: MediaStore.dir)
        let audio = try TestMedia.makeAudio(seconds: 3, in: MediaStore.dir)
        defer {
            try? FileManager.default.removeItem(at: video)
            try? FileManager.default.removeItem(at: audio)
        }
        var project = TestMedia.project(file: video.lastPathComponent, duration: 3)
        project.clips[0].cues = [Cue(start: 1, end: 2, text: "speech here", wordStarts: [1, 1.5])]
        var music = AudioTrack(file: audio.lastPathComponent, name: "Music", duration: 3)
        music.duck = true
        music.duckAttack = 0.4
        project.audios = [music]

        func volume(_ size: CGSize, at t: Double) async throws -> Double? {
            let built = try await CompositionBuilder.build(project: project, renderSize: size, fps: 24, subtitles: nil)
            let params = try #require(built.audioMix?.inputParameters.last)
            return params.volume(at: t)
        }
        // Preview (960 px) and export (480 px) audio mixes duck the same way: 0.4 s down to 25 % before 1 s.
        let preview = try #require(try await volume(CGSize(width: 960, height: 720), at: 0.8))
        let export = try #require(try await volume(CGSize(width: 160, height: 120), at: 0.8))
        #expect(preview == export)
        #expect(abs(preview - 0.625) < 0.01)
        let during = try #require(try await volume(CGSize(width: 160, height: 120), at: 1.5))
        #expect(abs(during - 0.25) < 0.01)
    }
}

extension AVAudioMixInputParameters {
    /// The volume the mix plays at `t` seconds (inside a ramp: interpolated).
    func volume(at t: Double) -> Double? {
        var from: Float = 0, to: Float = 0, range = CMTimeRange.zero
        guard getVolumeRamp(for: CMTime(seconds: t, preferredTimescale: 600), startVolume: &from, endVolume: &to, timeRange: &range) else { return nil }
        let d = range.duration.seconds
        let f = d > 0 ? (t - range.start.seconds) / d : 1
        return Double(from) + Double(to - from) * max(0, min(1, f))
    }
}
