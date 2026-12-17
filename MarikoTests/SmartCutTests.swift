import Foundation
import Testing
@testable import Mariko

@Suite("Smart cut")
struct SmartCutTests {
    @Test func wordsAreNormalized() {
        #expect(SmartCut.normalizedWord("Like,") == "like")
        #expect(SmartCut.normalizedWord("-so-") == "so")
        #expect(SmartCut.normalizedWord("...") == "")
    }

    @Test func fillersAreFoundWithPhrases() {
        let cue = Cue(start: 0, end: 4, text: "So you know it was like great", wordStarts: [0, 0.5, 0.8, 1.2, 1.5, 2, 2.5])
        let hits = SmartCut.findFillers([cue], enabled: ["you know", "like"])
        #expect(hits.map(\.word) == ["you know", "like"])
        #expect(hits[0].wordIdx == 1 && hits[0].take == 2)
        #expect(hits[1].wordIdx == 5)
        #expect(hits[1].e <= 2.5)
    }

    @Test func cuesWithoutRealTimingsAreSkipped() {
        let cue = Cue(start: 0, end: 4, text: "like like")
        #expect(SmartCut.findFillers([cue], enabled: ["like"]).isEmpty)
    }

    @Test func removingWordsKeepsTimingsAndCapitalizes() {
        var cue = Cue(start: 0, end: 3, text: "um hello there", wordStarts: [0, 1, 2])
        SmartCut.removeWords(from: &cue, at: 0, count: 1)
        #expect(cue.text == "Hello there")
        #expect(cue.wordStarts == [1, 2])
    }

    @Test func rangesAreMergedAndFiltered() {
        let input = [SmartCut.Range(a: 5, b: 6), SmartCut.Range(a: 1, b: 2), SmartCut.Range(a: 1.5, b: 3), SmartCut.Range(a: 8, b: 8.05)]
        let merged = SmartCut.merged(input, minimumLength: 0.15)
        #expect(merged.map(\.a) == [1, 5])
        #expect(merged.map(\.b) == [3, 6])
    }

    @Test func pausesAreFoundInLoudness() {
        // 2 s of speech, 1 s of silence, 2 s of speech (20 ms windows).
        let db = [Float](repeating: -20, count: 100) + [Float](repeating: -80, count: 50) + [Float](repeating: -20, count: 100)
        let pauses = SmartCut.findPauses(db: db, samples: db.count * 320, minPause: 0.5, keep: 0.1)
        #expect(pauses.count == 1)
        #expect(abs(pauses[0].a - 2.1) < 1e-6)
        #expect(abs(pauses[0].b - 2.9) < 1e-6)
    }

    @Test func shortPausesAndFlatSoundAreIgnored() {
        let short = [Float](repeating: -20, count: 100) + [Float](repeating: -80, count: 10) + [Float](repeating: -20, count: 100)
        #expect(SmartCut.findPauses(db: short, samples: short.count * 320, minPause: 0.5, keep: 0.1).isEmpty)
        let flat = [Float](repeating: -30, count: 300)
        #expect(SmartCut.findPauses(db: flat, samples: flat.count * 320, minPause: 0.5, keep: 0.1).isEmpty)
    }

    @Test func samplesAndLoudnessGiveTheSamePauses() {
        var samples = [Float]()
        for i in 0..<(16000 * 2) { samples.append(0.3 * sin(Float(i) * 0.05)) }
        samples += [Float](repeating: 0, count: 16000)
        for i in 0..<(16000 * 2) { samples.append(0.3 * sin(Float(i) * 0.05)) }
        let pauses = SmartCut.findPauses(samples, minPause: 0.5, keep: 0.1)
        #expect(pauses.count == 1)
        #expect(abs(pauses[0].a - 2.1) < 0.05)
        #expect(abs(pauses[0].b - 2.9) < 0.05)
    }

    @Test func fillerListsAreLoaded() {
        #expect(SmartCut.fillers.count > 1)
        #expect(SmartCut.all.contains(SmartCut.hesitation))
    }
}
