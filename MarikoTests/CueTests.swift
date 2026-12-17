import Foundation
import Testing
@testable import Mariko

@Suite("Cue")
struct CueTests {
    @Test func wordsAreSplitByWhitespace() {
        #expect(Cue.words(in: "  one two\tthree\nfour ") == ["one", "two", "three", "four"])
        #expect(Cue.words(in: "   ").isEmpty)
    }

    @Test func estimatedWordStartsFollowWordLengths() {
        let cue = Cue(start: 0, end: 10, text: "aaaa bbbbbb")
        let starts = cue.resolvedWordStarts()
        #expect(starts.count == 2)
        #expect(starts[0] == 0)
        #expect(abs(starts[1] - 4) < 1e-9)
    }

    @Test func knownWordStartsAreUsedWhenCountMatches() {
        let cue = Cue(start: 1, end: 3, text: "a b", wordStarts: [1, 2.5])
        #expect(cue.resolvedWordStarts() == [1, 2.5])
    }

    @Test func staleWordStartsAreIgnored() {
        let cue = Cue(start: 0, end: 2, text: "a b c", wordStarts: [0, 1])
        #expect(cue.resolvedWordStarts().count == 3)
    }

    @Test func activeWordIndex() {
        let cue = Cue(start: 0, end: 3, text: "one two three", wordStarts: [0, 1, 2])
        #expect(cue.activeWordIndex(at: -1) == 0)
        #expect(cue.activeWordIndex(at: 1.5) == 1)
        #expect(cue.activeWordIndex(at: 2.9) == 2)
        #expect(Cue(start: 0, end: 1, text: "").activeWordIndex(at: 0.5) == -1)
    }

    @Test func shiftingMovesTimesAndWords() {
        var cue = Cue(start: 1, end: 2, text: "a b", wordStarts: [1, 1.5])
        cue.shift(by: 2)
        #expect(cue.start == 3 && cue.end == 4)
        #expect(cue.wordStarts == [3, 3.5])
    }

    @Test func shiftedCopyGetsANewIdentity() {
        let cue = Cue(start: 0, end: 1, text: "a")
        let copy = cue.shifted(by: 1)
        #expect(copy.id != cue.id)
        #expect(copy.start == 1)
        #expect(cue.start == 0)
    }

    @Test func splitAfterWord() {
        var cue = Cue(start: 0, end: 4, text: "one two three four", wordStarts: [0, 1, 2, 3])
        let tail = cue.split(afterWord: 2, at: 2)
        #expect(cue.text == "one two")
        #expect(cue.end == 2)
        #expect(cue.wordStarts == [0, 1])
        #expect(tail.text == "three four")
        #expect(tail.start == 2 && tail.end == 4)
        #expect(tail.wordStarts == [2, 3])
    }

    @Test func clampWordStartsKeepsWordsInsideTheCue() {
        var cue = Cue(start: 1, end: 2, text: "a b", wordStarts: [0.5, 3])
        cue.clampWordStarts()
        let starts = cue.wordStarts ?? []
        #expect(starts[0] == 1)
        #expect(starts[1] < 2)
    }
}
