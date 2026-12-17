import Foundation
import Testing
@testable import Mariko

@Suite("Recognized words")
struct RecognizerTests {
    @Test func subwordTokensAreJoinedIntoWords() {
        let tokens = ["▁hel", "lo", "▁wor", "ld", ","]
        let words = GigaEngine.words(fromTokens: tokens, timestamps: [0.3, 0.5, 1.0, 1.2, 1.4], segmentDuration: 2,
                                     offset: 10, voiceStart: 0.25, voiceEnd: 1.8)
        #expect(words.map(\.w) == ["hello", "world,"])
        #expect(abs(words[0].s - 10.3) < 1e-6)
        #expect(abs(words[1].s - 11.0) < 1e-6)
        #expect(words[0].e <= words[1].s)
    }

    @Test func timesAreEstimatedWithoutTimestamps() {
        let words = GigaEngine.words(fromTokens: ["▁one", "▁two", "▁three"], timestamps: [], segmentDuration: 3,
                                     offset: 0, voiceStart: 0.25, voiceEnd: 2.75)
        #expect(words.map(\.w) == ["one", "two", "three"])
        #expect(words[0].s >= 0.25)
        #expect(words[0].s < words[1].s && words[1].s < words[2].s)
    }

    @Test func unknownTokensAreDropped() {
        let words = GigaEngine.words(fromTokens: ["<unk>", "▁ok"], timestamps: [], segmentDuration: 1,
                                     offset: 0, voiceStart: 0, voiceEnd: 1)
        #expect(words.map(\.w) == ["ok"])
        #expect(GigaEngine.words(fromTokens: [], timestamps: [], segmentDuration: 1, offset: 0, voiceStart: 0, voiceEnd: 1).isEmpty)
    }
}
