import CoreGraphics
import Foundation
import Testing
@testable import Mariko

private let fire = "\u{1F525}"

/// Cases shared with Android (docs/keywords-and-zoom.md).
private struct KeywordCases: Decodable {
    struct Find: Decodable { let name: String, lines: [String], manual: [[Int]]?, expect: [Int?] }
    struct Emoji: Decodable { let word: String, expect: [String] }
    struct Edit: Decodable { let name: String, before: String, marked: [Int], after: String, expect: [Int] }
    let find: [Find]
    let emoji: [Emoji]
    let edits: [Edit]

    private final class Anchor {}

    static func load() throws -> KeywordCases {
        let url = try #require(Bundle(for: Anchor.self).url(forResource: "keywords", withExtension: "json"))
        return try JSONDecoder().decode(KeywordCases.self, from: Data(contentsOf: url))
    }
}

@Suite("Keywords: rules")
struct KeywordRuleTests {
    @Test func sharedCasesForFinding() throws {
        for c in try KeywordCases.load().find {
            var cues = c.lines.map { Cue(start: 0, end: 1, text: $0) }
            for m in c.manual ?? [] { cues[m[0]].setMark(WordMark(word: m[1])) }
            let found = try KeywordFinder().marking(cues, addingEmoji: false).map { $0.marks.first { $0.isAutomatic }?.word }
            #expect(found == c.expect, "\(c.name)")
        }
    }

    @Test func sharedCasesForEmoji() throws {
        for c in try KeywordCases.load().emoji {
            #expect(KeywordLexicon.shared.suggestions(for: c.word) == c.expect, "\(c.word)")
        }
    }

    @Test func sharedCasesForEditing() throws {
        for c in try KeywordCases.load().edits {
            var cue = Cue(start: 0, end: 1, text: c.before, marks: c.marked.map { WordMark(word: $0) })
            cue.setText(c.after)
            #expect(cue.marks.map(\.word) == c.expect, "\(c.name)")
            #expect(cue.text == c.after)
        }
    }

    @Test func marksSetByHandAreKept() throws {
        let line = "\u{41C}\u{44B} \u{43A}\u{443}\u{43F}\u{438}\u{43B}\u{438} 5 \u{431}\u{438}\u{43B}\u{435}\u{442}\u{43E}\u{432}"
        let byHand = Cue(start: 0, end: 1, text: line, marks: [WordMark(word: 1, emoji: fire)])
        #expect(try KeywordFinder().marking([byHand], addingEmoji: true) == [byHand])
        // An automatic mark is found again.
        let old = Cue(start: 0, end: 1, text: line, marks: [WordMark(word: 1, isAutomatic: true)])
        #expect(try KeywordFinder().marking([old], addingEmoji: false)[0].marks == [WordMark(word: 2, isAutomatic: true)])
    }

    @Test func emojiAreAddedOnlyWhenAsked() throws {
        // "Our celebration" in Russian.
        let cue = Cue(start: 0, end: 1, text: "\u{43D}\u{430}\u{448} \u{43F}\u{440}\u{430}\u{437}\u{434}\u{43D}\u{438}\u{43A}")
        #expect(try KeywordFinder().marking([cue], addingEmoji: false)[0].marks.first?.emoji == nil)
        #expect(try KeywordFinder().marking([cue], addingEmoji: true)[0].marks.first?.emoji == "\u{1F389}")
    }

    @Test func namesFromTheSystemOnlyAdd() throws {
        // A name in the first place is not seen by the rules alone.
        let line = "\u{41C}\u{430}\u{448}\u{430} \u{43F}\u{440}\u{438}\u{448}\u{43B}\u{430}"
        #expect(try KeywordFinder().keywords(in: [line]) == [nil])
        let key = WordMatching.key("\u{41C}\u{430}\u{448}\u{430}")
        #expect(try KeywordFinder(knownNames: [key]).keywords(in: [line]) == [0])
    }

    /// Only reports what this system supports; the rules above do not depend on it.
    @Test func systemSupportIsReported() throws {
        let names = try SystemNames.keys(in: ["\u{412}\u{447}\u{435}\u{440}\u{430} \u{41C}\u{430}\u{440}\u{438}\u{44F} \u{443}\u{435}\u{445}\u{430}\u{43B}\u{430} \u{432} \u{41C}\u{43E}\u{441}\u{43A}\u{432}\u{443}"])
        print("KEYWORDS names in Russian supported by NaturalLanguage: \(SystemNames.supportsRussian), found \(names.count) of 2")
        if !SystemNames.supportsRussian { #expect(names.isEmpty) }
    }

    @Test func searchStopsWhenCancelled() async {
        let cues = (0..<200).map { Cue(start: Double($0), end: Double($0) + 1, text: "word number \($0)") }
        let task = Task {
            while !Task.isCancelled { await Task.yield() }
            return try KeywordFinder().marking(cues, addingEmoji: false)
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { _ = try await task.value }
    }

    @Test func onlyPicturesCountAsEmoji() {
        #expect(Character(fire).isEmojiPicture)
        #expect(Character("\u{2764}\u{FE0F}").isEmojiPicture)
        #expect(!Character("5").isEmojiPicture && !Character("a").isEmojiPicture && !Character("#").isEmojiPicture)
        #expect(KeywordEditor.palette.allSatisfy { $0.count == 1 && $0.first?.isEmojiPicture == true })
        #expect(Set(KeywordEditor.palette).count == KeywordEditor.palette.count)
    }
}

@Suite("Keywords: marks stay on their words")
struct WordMarkTests {
    private func cue(_ text: String, _ marked: Int..., from start: Double = 0) -> Cue {
        let n = Cue.words(in: text).count
        return Cue(start: start, end: start + Double(n), text: text, wordStarts: (0..<n).map { start + Double($0) },
                   marks: marked.map { WordMark(word: $0, emoji: fire) })
    }

    private func marked(_ c: Cue) -> [String] {
        let w = Cue.words(in: c.text)
        return c.marks.map { w[$0.word] }
    }

    @Test func mergingJoinsTheMarks() {
        let m = cue("a b", 1).merged(with: cue("c d e", 0, 2, from: 2))
        #expect(marked(m) == ["b", "c", "e"])
        #expect(m.marks.allSatisfy { $0.emoji == fire })
    }

    @Test func splittingDividesTheMarks() {
        var head = cue("a b c d", 0, 2, 3)
        let tail = head.split(afterWord: 2, at: 2)
        #expect(marked(head) == ["a"])
        #expect(marked(tail) == ["c", "d"])
    }

    @Test func removingWordsMovesTheMarks() {
        var c = cue("a b c d e", 0, 2, 4)
        SmartCut.removeWords(from: &c, at: 1, count: 2)
        // The first letter becomes a capital one.
        #expect(marked(c) == ["A", "e"])
    }

    @Test func cuttingAPauseKeepsTheMarksOnBothSides() {
        var cues = [cue("a b c d", 1, 3)]
        let ranges = [SmartCut.Range(a: 1.8, b: 2)]
        SmartCut.prepareCues(&cues, ranges: ranges)
        #expect(cues.count == 2)
        #expect(cues.map(marked) == [["b"], ["d"]])
    }

    @Test func cuttingFillersOutOfTheProjectKeepsTheMarks() {
        var clip = Clip(file: "a.mov", name: "A", duration: 5, srcStart: 0, srcDuration: 5, dispW: 16, dispH: 9, hasAudio: true)
        clip.cues = [cue("a b c d e", 0, 3)]
        SmartCut.dropWords(in: &clip.cues, ranges: [SmartCut.Range(a: 1, b: 3)])
        #expect(marked(clip.cues[0]) == ["A", "d"])
    }

    @Test func splittingTrimmingAndSpeedKeepTheMarks() {
        var clip = Clip(file: "a.mov", name: "A", duration: 6, srcStart: 0, srcDuration: 6, dispW: 16, dispH: 9, hasAudio: true)
        clip.cues = [cue("a b", 1), cue("c d", 0, from: 3)]
        clip.setSpeed(2)
        let tail = clip.split(at: 1.25)
        #expect(clip.cues.flatMap(marked) == ["b"] && tail.cues.flatMap(marked) == ["c"])
        clip.trim(srcStart: 0.5, duration: 1)
        #expect(clip.cues.flatMap(marked) == ["b"])
    }

    @Test func newRecognitionKeepsMarksOnTheSameWords() {
        let old = [cue("one two three", 1), cue("two four", 0, 1, from: 10)]
        // Other line breaks, other times within a second, one word heard differently.
        let new = [cue("one"), cue("two three", from: 1.3), cue("Two, five", from: 10.4)].keepingMarks(of: old)
        #expect(new.map(marked) == [[], ["two"], ["Two,"]])
        #expect(new[1].marks[0].emoji == fire)
        // Nothing marked: nothing changes.
        #expect([cue("a")].keepingMarks(of: [cue("a")])[0].marks.isEmpty)
    }

    @Test func theSameWordFarAwayIsAnotherWord() {
        #expect([cue("two", from: 30)].keepingMarks(of: [cue("two", 0)])[0].marks.isEmpty)
    }

    @Test func subtitleFilesHavePlainText() throws {
        var p = TestMedia.project(file: "a.mov", duration: 6)
        p.clips[0].cues = [cue("one two", 1)]
        let srt = Srt.make(p.globalCues())
        #expect(srt == "1\n00:00:00,000 --> 00:00:02,000\none two\n\n")
        #expect(TimedText.segments(of: p.globalCues(), total: 6).map(\.text) == ["one two", ""])
    }

    @Test func oldProjectsAndStylesOpenUnchanged() throws {
        let old = #"{"id": "5E2B0D7C-7D0B-4A0B-9C53-0D7E1C3B2A10", "start": 1, "end": 2, "text": "a b", "wordStarts": [1, 1.5]}"#
        let c = try JSONDecoder().decode(Cue.self, from: Data(old.utf8))
        #expect(c.marks.isEmpty && c.text == "a b" && c.wordStarts == [1, 1.5])
        let s = try JSONDecoder().decode(StyleSettings.self, from: Data(#"{"hlMode": 3}"#.utf8))
        #expect(s.keywordPct == 100 && s.keywordColor == StyleSettings().keywordColor && s.hlMode == 3)
        #expect(!(try JSONDecoder().decode(AppPrefs.self, from: Data("{}".utf8))).autoEmoji)
    }

    @Test func marksAreSaved() throws {
        var c = cue("a b c", 0)
        c.setMark(WordMark(word: 2, isAutomatic: true))
        #expect(try JSONDecoder().decode(Cue.self, from: JSONEncoder().encode(c)) == c)
    }

    @Test func anInterruptedExportNoticesTheNewFields() {
        let p = TestMedia.project(file: "a.mov", duration: 3)
        let options = ExportOptions(quality: 480, fps: 24)
        func hash(_ p: Project, _ s: StyleSettings = StyleSettings()) -> String {
            ExportJob.fingerprint(project: p, style: s, options: options, appVersion: "1")
        }
        var plain = p
        plain.clips[0].cues = [Cue(start: 0, end: 1, text: "a b")]
        var marked = plain
        marked.clips[0].cues[0].setMark(WordMark(word: 0))
        var emoji = marked
        emoji.clips[0].cues[0].setMark(WordMark(word: 0, emoji: fire))
        var faces = plain
        faces.clips[0].faces = [FaceSample(t: 0, faces: [CGRect(x: 0, y: 0, width: 0.1, height: 0.1)])]
        var colored = StyleSettings()
        colored.keywordColor = 0xFF112233
        var larger = StyleSettings()
        larger.keywordPct = 130
        #expect(Set([hash(plain), hash(marked), hash(emoji), hash(faces), hash(plain, colored), hash(plain, larger)]).count == 6)
    }
}

@Suite("Keywords in the editor")
@MainActor
struct KeywordEditorTests {
    private func editor(_ lines: [String]) -> Editor {
        let ed = Editor()
        ed.project = TestMedia.project(file: "a.mov", duration: Double(lines.count) * 2)
        ed.project.clips[0].cues = lines.enumerated().map { Cue(start: Double($0) * 2, end: Double($0) * 2 + 2, text: $1) }
        ed.pos = 0.5
        return ed
    }

    @Test func tappingAWordIsOneStep() {
        let ed = editor(["one two"])
        ed.markKeyword(1)
        #expect(ed.project.clips[0].cues[0].marks == [WordMark(word: 1)])
        ed.setKeywordEmoji(fire, word: 1)
        #expect(ed.project.clips[0].cues[0].marks == [WordMark(word: 1, emoji: fire)])
        ed.undo()
        #expect(ed.project.clips[0].cues[0].marks == [WordMark(word: 1)])
        ed.undo()
        #expect(ed.project.clips[0].cues[0].marks.isEmpty && !ed.canUndo)
        ed.redo()
        ed.redo()
        #expect(ed.project.clips[0].cues[0].marks == [WordMark(word: 1, emoji: fire)])
    }

    @Test func nothingChangedIsNoStep() {
        let ed = editor(["one two"])
        ed.unmarkKeyword(0)
        ed.setKeywordEmoji(fire, word: 0)
        #expect(!ed.canUndo)
        ed.markKeyword(0)
        ed.undo()
        ed.markKeyword(0)
        ed.markKeyword(0)
        ed.setKeywordEmoji(nil, word: 0)
        ed.undo()
        #expect(!ed.canUndo)
    }

    @Test func anAutomaticMarkChangedByHandBelongsToTheUser() {
        let ed = editor(["one two"])
        ed.project.clips[0].cues[0].marks = [WordMark(word: 1, isAutomatic: true)]
        ed.setKeywordEmoji(fire, word: 1)
        #expect(ed.project.clips[0].cues[0].marks[0].isAutomatic == false)
    }

    @Test func theWholeSearchIsOneStepAndTheSecondOneAddsNone() async throws {
        let ed = editor(["costs 100 euros", "and 200 more", "so it is"])
        var track = AudioTrack(file: "v.m4a", name: "V", duration: 3)
        track.cues = [Cue(start: 0, end: 1, text: "plus 300")]
        ed.project.audios = [track]
        let before = ed.allCues
        ed.findKeywords()
        #expect(await eventually { ed.project.clips[0].cues[0].marks.count == 1 && ed.work == nil })
        #expect(ed.allCues.map { $0.marks.map(\.word) } == [[1], [1], [], [1]])
        ed.findKeywords()
        #expect(await eventually { ed.work == nil })
        ed.undo()
        #expect(ed.allCues == before)
        #expect(!ed.canUndo)
    }

    @Test func typingKeepsTheMark() {
        let ed = editor(["one two"])
        ed.markKeyword(1)
        for text in ["o one two", "on one two", "on one two!", "on one twos"] { ed.updateCueText(text) }
        #expect(ed.project.clips[0].cues[0].marks.map(\.word) == [2])
        ed.replaceAllTexts(["one twos"])
        #expect(ed.project.clips[0].cues[0].marks.map(\.word) == [1])
    }

    @Test func splitAndMergeInTheEditorKeepTheMarks() {
        let ed = editor(["one two three four"])
        ed.markKeyword(3)
        ed.pos = 1
        ed.splitCue()
        #expect(ed.project.clips[0].cues.count == 2)
        let last = ed.project.clips[0].cues[1]
        #expect(last.marks.map { Cue.words(in: last.text)[$0.word] } == ["four"])
        ed.pos = 0.3
        ed.mergeCueWithNext()
        #expect(ed.project.clips[0].cues[0].marks.map(\.word) == [3])
    }

    @Test func keywordStyleIsUndone() {
        let ed = editor(["one"])
        let old = ed.style
        defer { ed.style = old }
        ed.style = StyleSettings()
        for v in [110.0, 120, 130] { ed.adjustStyle { $0.keywordPct = v } }
        ed.endStyleAdjustment()
        #expect(ed.style.keywordPct == 130)
        ed.undo()
        #expect(ed.style.keywordPct == 100 && !ed.canUndo)
        // A ready-made look keeps the key words as they are.
        ed.style.keywordColor = 0xFF010203
        #expect(Presets.look(ed.style, 3).keywordColor == 0xFF010203)
    }
}

@Suite("Keywords in the picture")
struct KeywordRenderTests {
    private let canvas = CGSize(width: 720, height: 1280)
    private let text = "one two three four five six seven eight"

    private func style(_ mode: Int, size: Double = 6, _ change: (inout StyleSettings) -> Void = { _ in }) -> StyleSettings {
        var s = StyleSettings()
        s.sizePct = size
        s.outline = false
        s.hlMode = mode
        s.textColor = 0xFFFFFFFF
        s.hlColor = 0xFFFF0000
        s.keywordColor = 0xFF00FF00
        change(&s)
        return s
    }

    /// RGBA rows of a picture.
    private func pixels(_ image: CGImage) throws -> [UInt8] {
        var out = [UInt8](repeating: 0, count: image.width * image.height * 4)
        try out.withUnsafeMutableBytes { p in
            let ctx = try #require(CGContext(data: p.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                                             bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return out
    }

    private func count(_ image: CGImage, where match: (UInt8, UInt8, UInt8, UInt8) -> Bool) throws -> Int {
        let p = try pixels(image)
        return stride(from: 0, to: p.count, by: 4).filter { match(p[$0], p[$0 + 1], p[$0 + 2], p[$0 + 3]) }.count
    }

    private func green(_ image: CGImage) throws -> Int { try count(image) { r, g, b, a in a > 200 && g > 200 && r < 60 && b < 60 } }
    private func red(_ image: CGImage) throws -> Int { try count(image) { r, g, b, a in a > 200 && r > 200 && g < 60 && b < 60 } }

    @Test func whatWinsWhenTheKeywordIsSpoken() {
        func tint(_ mode: Int, spoken: Bool) -> WordTint { WordTint.of(mode: mode, isKeyword: true, isSpoken: spoken, wasSpoken: false) }
        #expect((0...7).map { tint($0, spoken: true) } == [.keyword, .highlight, .onBox, .highlight, .highlight, .keyword, .keyword, .keyword])
        #expect((0...7).allSatisfy { tint($0, spoken: false) == .keyword })
        // After it was said, it is a key word again also where the other words stay highlighted.
        #expect(WordTint.of(mode: 4, isKeyword: true, isSpoken: false, wasSpoken: true) == .keyword)
        #expect(WordTint.of(mode: 4, isKeyword: false, isSpoken: false, wasSpoken: true) == .highlight)
    }

    @Test func otherWordsLookAsBefore() {
        func tint(_ mode: Int, _ spoken: Bool, _ was: Bool = false) -> WordTint { WordTint.of(mode: mode, isKeyword: false, isSpoken: spoken, wasSpoken: was) }
        #expect((0...7).map { tint($0, true) } == [.text, .highlight, .onBox, .highlight, .highlight, .text, .text, .highlight])
        #expect((0...6).map { tint($0, false) } == [.text, .text, .text, .text, .text, .dimmed, .text])
    }

    @Test(arguments: 0...7)
    func theKeywordIsVisibleInEveryMode(mode: Int) throws {
        let marks = [WordMark(word: 1)]
        // Another word is spoken (word by word shows only the spoken one, so there it is the key word).
        let active = mode == 7 ? 1 : 0
        let r = try #require(SubtitleRenderer.render("one two", style: style(mode), canvas: canvas, active: mode == 0 ? -1 : active, marks: marks))
        #expect(try green(r.image) > 50)
        let plain = try #require(SubtitleRenderer.render("one two", style: style(mode), canvas: canvas, active: mode == 0 ? -1 : active))
        #expect(try green(plain.image) == 0)
    }

    @Test func theSpokenColorWinsForItsMoment() throws {
        let r = try #require(SubtitleRenderer.render("one two", style: style(1), canvas: canvas, active: 1, marks: [WordMark(word: 1)]))
        #expect(try green(r.image) == 0)
        #expect(try red(r.image) > 50)
    }

    @Test(arguments: 1...6)
    func theBlockDoesNotJumpWhileWordsAreSpoken(mode: Int) throws {
        let marks = [WordMark(word: 1, emoji: fire), WordMark(word: 5)]
        let s = style(mode) { $0.keywordPct = 160; $0.outline = true }
        let sizes = try (0..<8).map { try #require(SubtitleRenderer.render(text, style: s, canvas: canvas, active: $0, marks: marks)).size }
        #expect(Set(sizes.map(\.height)).count == 1, "heights \(sizes.map(\.height))")
        // Several lines, or the test shows nothing.
        #expect(sizes[0].height > canvas.height * 0.06 * 2.5)
        if mode != 3 { #expect(Set(sizes.map(\.width)).count == 1) }
    }

    @Test func aLargerKeywordTakesMoreRoom() throws {
        func width(_ pct: Double) throws -> CGFloat {
            try #require(SubtitleRenderer.render("one two", style: style(0) { $0.keywordPct = pct }, canvas: canvas, active: -1, marks: [WordMark(word: 0)])).size.width
        }
        #expect(try width(150) > width(100) + 10)
        // Without marks the setting changes nothing.
        let a = try #require(SubtitleRenderer.render("one two", style: style(0) { $0.keywordPct = 150 }, canvas: canvas, active: -1))
        let b = try #require(SubtitleRenderer.render("one two", style: style(0), canvas: canvas, active: -1))
        #expect(try pixels(a.image) == pixels(b.image))
    }

    @Test func emojiAreInColorAndHaveNoOutline() throws {
        func picture(_ outline: UInt32) throws -> CGImage {
            let s = style(0, size: 10) { $0.outline = true; $0.outlineColor = outline }
            return try #require(SubtitleRenderer.render("i", style: s, canvas: canvas, active: -1, marks: [WordMark(word: 0, emoji: fire)])).image
        }
        let a = try picture(0xFF0000FF), b = try picture(0xFF000000)
        #expect(a.width == b.width && a.height == b.height)
        let pa = try pixels(a), pb = try pixels(b)
        // The right half holds the emoji only: it does not depend on the outline color.
        var different = 0, colored = 0
        for y in 0..<a.height { for x in (a.width / 2)..<a.width {
            let i = (y * a.width + x) * 4
            if pa[i..<(i + 4)] != pb[i..<(i + 4)] { different += 1 }
            if pa[i + 3] > 200, pa[i] > 200, pa[i + 2] < 100 { colored += 1 }
        } }
        #expect(different == 0)
        #expect(colored > 100)
        #expect(pa != pb)
    }

    @Test func aLongLineWithKeywordsStillFitsTheFrame() throws {
        let marks = [WordMark(word: 0, emoji: fire), WordMark(word: 3, emoji: fire)]
        for mode in [0, 3] {
            let s = style(mode, size: 14) { $0.keywordPct = 160; $0.outline = true }
            let r = try #require(SubtitleRenderer.render(text, style: s, canvas: canvas, active: 0, marks: marks))
            #expect(r.size.width <= canvas.width && r.size.height <= canvas.height)
        }
    }

    @MainActor
    @Test func thePreviewNoticesAChangedMark() throws {
        let cache = SubtitleImageCache()
        let a = try #require(cache.render("one two", style: style(0), canvas: canvas, active: -1))
        let b = try #require(cache.render("one two", style: style(0), canvas: canvas, active: -1, marks: [WordMark(word: 0, emoji: fire)]))
        #expect(b.size.width > a.size.width)
    }

    @Test func thePictureOfTheExportHasTheKeyword() throws {
        let cue = Cue(start: 0, end: 2, text: "one two", marks: [WordMark(word: 0, emoji: fire)])
        let marked = try #require(SubtitleTrack(cues: [cue], style: style(0)).image(at: 1, canvas: canvas))
        let plain = try #require(SubtitleTrack(cues: [Cue(start: 0, end: 2, text: "one two")], style: style(0)).image(at: 1, canvas: canvas))
        #expect(marked.extent.width > plain.extent.width)
    }
}
