import AVFoundation
import Foundation
import Testing
@testable import Mariko

@Suite("Speed curves")
struct SpeedCurveTests {
    private func clip(_ seconds: Double = 10) -> Clip {
        var c = Clip(file: "a.mp4", name: "A", duration: seconds, srcStart: 2, srcDuration: 30, dispW: 160, dispH: 120, hasAudio: true)
        c.cues = [Cue(start: 1, end: 2, text: "one two", wordStarts: [1, 1.5]), Cue(start: 5, end: 6, text: "middle")]
        return c
    }

    @Test func valuesInterpolateBetweenPoints() {
        #expect(SpeedCurve.value([1, 3], at: 0.5) == 2)
        #expect(SpeedCurve.value([1, 2, 4], at: 1) == 4)
        #expect(abs(SpeedCurve.lengthFactor([2, 2, 2]) - 0.5) < 1e-9)
        #expect(abs(SpeedCurve.lengthFactor([1, 1]) - 1) < 1e-9)
    }

    @Test func shareAndPositionAreInverse() {
        let t = SpeedCurve.table([2, 0.5, 1, 3, 1])
        for x in stride(from: 0.0, through: 1.0, by: 0.05) {
            let s = SpeedCurve.share(t, at: x)
            #expect(abs(SpeedCurve.position(t, atShare: s) - x) < 1e-3)
        }
        // Slow middle: half of the source is reached later than half of the time.
        let slow = SpeedCurve.table([1, 1, 0.3, 1, 1])
        #expect(abs(SpeedCurve.share(slow, at: 0.5) - 0.5) < 1e-3)
        #expect(SpeedCurve.share(slow, at: 0.4) < 0.4)
    }

    @Test func curveChangesLengthAndKeepsSubtitlesOnTheirWords() {
        var c = clip()
        let before = c.timeMap
        let wordSource = before.sourceOffset(local: 1.5)
        c.setSpeedCurve(SpeedCurve.presets[1].curve, base: 1) // "Hero": slow middle
        #expect(c.duration > 10)
        #expect(abs(c.speed - c.srcSpan / c.duration) < 1e-9)
        #expect(abs(c.srcSpan - 10) < 1e-6)
        // The word plays at the same source moment, at its new timeline time.
        let w = c.cues[0].wordStarts![1]
        #expect(abs(c.timeMap.sourceOffset(local: w) - wordSource) < 0.01)
        #expect(c.cues[1].start > 5)
        // Back to constant: the old timing returns.
        c.setSpeedCurve([], base: 1)
        #expect(abs(c.duration - 10) < 1e-6)
        #expect(abs(c.cues[0].wordStarts![1] - 1.5) < 0.01)
        #expect(c.speedCurve.isEmpty)
    }

    @Test func speedWithACurveScalesItsBase() {
        var c = clip()
        c.setSpeedCurve([2, 1, 0.5, 1, 2], base: 1)
        let d = c.duration
        c.setSpeed(2)
        #expect(abs(c.duration - d / 2) < 1e-6)
        #expect(c.speedCurve.count == 5)
        #expect(abs(c.baseSpeed - 2) < 1e-6)
    }

    @Test func splittingACurvedPartKeepsTheTiming() {
        var c = clip()
        c.setSpeedCurve([1, 1, 0.3, 1, 1], base: 1)
        let total = c.duration
        let map = c.timeMap
        let local = total * 0.4
        let tail = c.split(at: local)
        #expect(abs(c.duration + tail.duration - total) < 1e-9)
        #expect(abs(tail.srcStart - (2 + map.sourceOffset(local: local))) < 1e-6)
        #expect(abs(c.srcSpan + tail.srcSpan - 10) < 1e-3)
        // A moment in the tail plays the same source as before the split.
        let probe = total * 0.7
        #expect(abs(tail.timeMap.source(local: probe - local) - map.source(local: probe)) < 0.05)
    }

    @Test func constantPartsMapLinearly() {
        var c = clip()
        c.setSpeed(2)
        let m = c.timeMap
        #expect(abs(m.source(local: 1) - (2 + 2)) < 1e-9)
        #expect(abs(m.local(sourceOffset: 4) - 2) < 1e-9)
        #expect(SpeechSource(clip: c).local(4) == 2)
    }

    @Test func oldPartsHaveNoCurveAndKeepPitch() throws {
        let c = try JSONDecoder().decode(Clip.self, from: Data(#"{"file": "a.mp4", "duration": 2, "srcDuration": 2, "dispW": 1, "dispH": 1}"#.utf8))
        #expect(c.speedCurve.isEmpty)
        let p = try JSONDecoder().decode(Project.self, from: Data(#"{"id": "x", "name": "Old"}"#.utf8))
        #expect(p.preservePitch && p.pitchAlgorithm == .spectral)
    }

    @Test func curvedPartExportsWithItsNewLength() async throws {
        let video = try await TestMedia.makeVideo(seconds: 3, in: MediaStore.dir)
        defer { try? FileManager.default.removeItem(at: video) }
        var p = TestMedia.project(file: video.lastPathComponent, duration: 3)
        p.clips[0].setSpeedCurve([2, 1, 0.5, 1, 2], base: 1)
        let expected = p.clips[0].duration
        let built = try await CompositionBuilder.build(project: p, renderSize: CGSize(width: 160, height: 120), fps: 24, subtitles: nil)
        #expect(abs(built.asset.duration.seconds - expected) < 0.02)
        var options = ExportOptions(quality: 480, fps: 24)
        options.subtitles = .none
        let url = try await Exporter.export(project: p, style: StyleSettings(), options: options) { _ in }
        defer { try? FileManager.default.removeItem(at: url) }
        let d = try await AVURLAsset(url: url).load(.duration).seconds
        #expect(abs(d - expected) < 0.15)
    }
}
