import Foundation
import Testing
@testable import Mariko

@Suite("Audio track trimming")
struct AudioTrackTests {
    private func makeTrack() -> AudioTrack {
        var track = AudioTrack(file: "m.m4a", name: "Music", duration: 10)
        track.start = 4
        track.cues = [Cue(start: 1, end: 2, text: "one"), Cue(start: 5, end: 6, text: "two")]
        return track
    }

    @Test func newTrackCoversTheWholeFile() {
        let track = AudioTrack(file: "m.m4a", name: "Music", duration: 12)
        #expect(track.srcStart == 0)
        #expect(track.srcDuration == 12)
    }

    @Test func trimStartMovesTheInPointAndTheSubtitles() {
        var track = makeTrack()
        track.trimStart(by: 3)
        #expect(track.start == 7)
        #expect(track.srcStart == 3)
        #expect(track.duration == 7)
        // "one" (1...2) is cut off, "two" (5...6) is now at 2...3.
        #expect(track.cues.map(\.text) == ["two"])
        #expect(track.cues[0].start == 2)
    }

    @Test func trimStartCannotGoBeforeTheFile() {
        var track = makeTrack()
        track.trimStart(by: -3)
        #expect(track.srcStart == 0)
        #expect(track.start == 4)
        #expect(track.duration == 10)
    }

    @Test func trimEndStaysInsideTheFile() {
        var track = makeTrack()
        track.trimEnd(by: -5.5)
        #expect(track.duration == 4.5)
        #expect(track.cues.map(\.text) == ["one"])
        track.trimEnd(by: 100)
        #expect(track.duration == 10)
        track.trimEnd(by: -100)
        #expect(abs(track.duration - AudioTrack.minimumDuration) < 1e-9)
    }

    @Test func loopingTrackEndsWithTheVideo() {
        var track = makeTrack()
        track.loop = true
        #expect(track.end(total: 30) == 30)
        track.loop = false
        #expect(track.end(total: 30) == 14)
    }

    @Test func oldTracksStillOpen() throws {
        let json = #"{"file": "old.m4a", "name": "Old", "duration": 33.5, "start": 2}"#
        let track = try JSONDecoder().decode(AudioTrack.self, from: Data(json.utf8))
        #expect(track.srcStart == 0)
        #expect(track.srcDuration == 33.5)
        #expect(track.volPct == 100)
        #expect(!track.loop)
    }
}
