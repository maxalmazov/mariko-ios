import Foundation
import Testing
@testable import Mariko

@Suite("Reviewable cuts")
struct CutReviewTests {
    @Test func itemsFollowTheTimelineAndCanBeNarrowed() {
        let a = UUID(), b = UUID()
        let p = PendingCuts(ranges: [b: [SmartCut.Range(a: 1, b: 2)], a: [SmartCut.Range(a: 3, b: 3.5), SmartCut.Range(a: 0.5, b: 1)]],
                            count: 3, seconds: 2, pauses: true, fillers: nil)
        let items = p.items(offsets: [a: 0, b: 10])
        #expect(items.map(\.start) == [0.5, 3, 11])
        #expect(items.map(\.id) == [0, 1, 2])
        let kept = p.keeping([items[0], items[2]])
        #expect(kept.count == 2)
        #expect(abs(kept.seconds - 1.5) < 1e-9)
        #expect(kept.ranges[a]?.count == 1 && kept.ranges[b]?.count == 1)
        #expect(kept.pauses)
    }

    @Test func onlyWordsInsideTheRangesLeaveTheText() {
        var cues = [Cue(start: 0, end: 3, text: "one umm two umm three", wordStarts: [0, 0.6, 1.2, 1.8, 2.4])]
        SmartCut.dropWords(in: &cues, ranges: [SmartCut.Range(a: 0.63, b: 1.0)])
        #expect(cues[0].text.lowercased() == "one two umm three")
        #expect(cues[0].wordStarts?.count == 4)
        var gone = [Cue(start: 0, end: 1, text: "umm", wordStarts: [0.2])]
        SmartCut.dropWords(in: &gone, ranges: [SmartCut.Range(a: 0.2, b: 0.6)])
        #expect(gone.isEmpty)
    }
}

@Suite("Transcript")
struct TranscriptTests {
    private func project() -> Project {
        var p = TestMedia.project(file: "x.mp4", duration: 10)
        p.clips[0].cues = [
            Cue(start: 0.5, end: 1.5, text: "hello umm", wordStarts: [0.5, 1.0]),
            Cue(start: 4, end: 5, text: "world", wordStarts: [4]),
        ]
        return p
    }

    @Test func wordsPausesAndFillersInOrder() {
        let t = Transcript.tokens(of: project(), pauseThreshold: 1)
        #expect(t.map(\.text).filter { !$0.isEmpty }.count == 4)
        #expect(t[0].text == "hello" && !t[0].isFiller)
        #expect(t[1].text == "umm" && t[1].isFiller)
        #expect(t[2].isPause && t[2].end == 4)
        #expect(t[3].text == "world")
        #expect(t.map(\.id) == [0, 1, 2, 3])
        #expect(Transcript.tokens(of: project(), pauseThreshold: 5).allSatisfy { !$0.isPause })
    }

    @Test func selectedTokensBecomeJoinedRanges() {
        let t = Transcript.tokens(of: project(), pauseThreshold: 1)
        let r = Transcript.ranges(of: Array(t[1...3]))
        let list = r[t[0].clipID] ?? []
        #expect(list.count == 1)
        #expect(list[0].a < 1.0 && list[0].b > 4)
    }
}

@Suite("Sound check")
struct SoundCheckTests {
    private func db(floor: Float, speech: Float) -> [Float] {
        (0..<200).map { $0 % 2 == 0 ? floor : speech }
    }

    @Test func cleanSpeechHasNoIssues() {
        let m = SoundCheck.measure(db: db(floor: -60, speech: -18), peaks: [100, 120])!
        #expect(SoundCheck.issues([m]).isEmpty)
    }

    @Test func noiseQuietClippingAndUnevenAreFound() {
        let noisy = SoundCheck.measure(db: db(floor: -35, speech: -25), peaks: [])!
        #expect(SoundCheck.issues([noisy]).map(\.kind).contains(.noise))
        let quiet = SoundCheck.measure(db: db(floor: -80, speech: -40), peaks: [])!
        #expect(SoundCheck.issues([quiet]).map(\.kind).contains(.quiet))
        let clipped = SoundCheck.measure(db: db(floor: -70, speech: -10), peaks: Array(repeating: 255, count: 10) + Array(repeating: 50, count: 990))!
        #expect(SoundCheck.issues([clipped]).map(\.kind) == [.clipping])
        let a = SoundCheck.measure(db: db(floor: -70, speech: -12), peaks: [])!
        let b = SoundCheck.measure(db: db(floor: -70, speech: -24), peaks: [])!
        #expect(SoundCheck.issues([a, b]).map(\.kind) == [.uneven])
    }

    @Test func tooShortSoundIsNotJudged() {
        #expect(SoundCheck.measure(db: [-20, -30], peaks: []) == nil)
        #expect(SoundCheck.issues([]).isEmpty)
    }
}
