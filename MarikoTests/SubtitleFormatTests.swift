import Foundation
import Testing
@testable import Mariko

@Suite("Subtitle building and SRT")
struct SubtitleFormatTests {
    @Test func srtTimeFormat() {
        #expect(Srt.time(0) == "00:00:00,000")
        #expect(Srt.time(3723.456) == "01:02:03,456")
        #expect(Srt.time(-5) == "00:00:00,000")
    }

    @Test func srtRoundTrip() {
        let cues = [Cue(start: 1, end: 2.5, text: "Hello"), Cue(start: 3, end: 4, text: "World")]
        let parsed = Srt.parse(Srt.make(cues))
        #expect(parsed.map(\.text) == ["Hello", "World"])
        #expect(parsed.map(\.start) == [1, 3])
        #expect(parsed.map(\.end) == [2.5, 4])
    }

    @Test func srtParsingIsForgiving() {
        let text = "2\r\n00:00:05,000 --> 00:00:05,000\r\nLate\r\nline\r\n\r\n1\r\n00:00:01,000 --> 00:00:02,000\r\nEarly\r\n\r\ngarbage"
        let cues = Srt.parse(text)
        #expect(cues.map(\.text) == ["Early", "Late line"])
        // A zero-length line gets a minimal length.
        #expect(abs(cues[1].end - 5.2) < 1e-9)
    }

    private func words(_ list: [(String, Double, Double)]) -> [CueBuilder.Word] {
        list.map { CueBuilder.Word(w: $0.0, s: $0.1, e: $0.2) }
    }

    @Test func wordsAreGroupedIntoLines() {
        let input = words([("hello", 0, 0.4), ("world", 0.5, 0.9), ("again", 3, 3.4)])
        let cues = CueBuilder.build(input, maxChars: 40)
        // The long gap starts a new line.
        #expect(cues.map(\.text) == ["Hello world", "Again"])
        #expect(cues[0].wordStarts == [0, 0.5])
        #expect(cues[0].end <= cues[1].start)
    }

    @Test func linesRespectTheLengthLimit() {
        let input = words([("aaaa", 0, 0.2), ("bbbb", 0.3, 0.5), ("cccc", 0.6, 0.8)])
        let cues = CueBuilder.build(input, maxChars: 9)
        #expect(cues.map(\.text) == ["Aaaa bbbb", "Cccc"])
    }

    @Test func shortLinesStayOnScreenLongEnough() {
        let cues = CueBuilder.build(words([("hi", 1, 1.1)]), maxChars: 40)
        #expect(cues[0].end >= 1.7)
    }
}
