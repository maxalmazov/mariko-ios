import Foundation
import Testing
@testable import Mariko

@Suite("Clip")
struct ClipTests {
    private func makeClip(duration: Double = 10) -> Clip {
        var clip = Clip(file: "a.mov", name: "A", duration: duration, srcStart: 0, srcDuration: duration,
                        dispW: 1920, dispH: 1080, hasAudio: true)
        clip.cues = [Cue(start: 1, end: 3, text: "first"), Cue(start: 4, end: 6, text: "middle"), Cue(start: 8, end: 9, text: "last")]
        return clip
    }

    @Test func splitDividesLengthAndCues() {
        var head = makeClip()
        head.trans = 2
        let tail = head.split(at: 5)
        #expect(head.duration == 5)
        #expect(tail.duration == 5)
        #expect(tail.srcStart == 5)
        #expect(tail.id != head.id)
        // The cue on the border is kept in both parts.
        #expect(head.cues.map(\.text) == ["first", "middle"])
        #expect(tail.cues.map(\.text) == ["middle", "last"])
        #expect(tail.cues[0].start == 0)
        #expect(head.cues[1].end == 5)
        // The transition stays before the first part only.
        #expect(head.trans == 2 && tail.trans == 0)
    }

    @Test func splitRespectsSpeed() {
        var clip = makeClip()
        clip.setSpeed(2)
        let tail = clip.split(at: 2)
        #expect(tail.srcStart == 4)
    }

    @Test func setSpeedRescalesLengthAndCues() {
        var clip = makeClip()
        clip.setSpeed(2)
        #expect(clip.speed == 2)
        #expect(clip.duration == 5)
        #expect(clip.cues[0].start == 0.5)
        #expect(clip.srcSpan == 10)
    }

    @Test func setSpeedIsClamped() {
        var clip = makeClip()
        clip.setSpeed(100)
        #expect(clip.speed == 10)
        clip.setSpeed(0.01)
        #expect(clip.speed == 0.25)
    }

    @Test func eightAndTenTimesAreOffered() {
        #expect(SpeedFmt.values.contains(8))
        #expect(SpeedFmt.values.contains(10))
        #expect(SpeedFmt.label(10) == "10×")
        var clip = makeClip()
        clip.setSpeed(10)
        #expect(clip.speed == 10)
        #expect(abs(clip.duration - 1) < 0.0001)
        #expect(clip.srcSpan == 10)
    }

    @Test func trimMovesCuesWithTheStart() {
        var clip = makeClip()
        clip.trim(srcStart: 2, duration: 5)
        #expect(clip.srcStart == 2)
        #expect(clip.duration == 5)
        // "first" (1...3) becomes 0...1, "middle" 2...4, "last" falls outside.
        #expect(clip.cues.map(\.text) == ["first", "middle"])
        #expect(clip.cues[0].start == 0)
        #expect(clip.cues[0].end == 1)
    }

    @Test func cropChangesEffectiveSize() {
        var clip = makeClip()
        #expect(!clip.hasCrop)
        clip.cropL = 0.25
        clip.cropR = 0.75
        #expect(clip.hasCrop)
        #expect(clip.effW == 960)
        #expect(clip.effH == 1080)
    }
}
