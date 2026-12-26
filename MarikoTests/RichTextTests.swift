import CoreGraphics
import CoreImage
import Foundation
import SwiftUI
import Testing
import UIKit
@testable import Mariko

@Suite("A text as it was written")
struct RichTextTests {
    private let wide = CGSize(width: 1920, height: 1080), tall = CGSize(width: 1080, height: 1920)
    private var style: StyleSettings { TextTitle.defaultStyle }

    @Test func linesAreTheWrittenOnes() {
        let text = "One\n\n  two three\n• four"
        #expect(RichText.Sheet(RichText(text).attributed).lines == ["One", "", "  two three", "• four"])
        #expect(RichText(RichText(text).attributed, alignment: .center) == RichText(text))
    }

    /// A line that is too long is broken where the window has broken it, on any video and at any zoom.
    @Test func aPictureIsTheSheetEnlarged() throws {
        let text = RichText("A long line that does not fit the sheet and a short one\nend")
        #expect(RichText.Sheet(text.attributed).lines.count > 2)
        var shapes: [Double] = []
        for canvas in [wide, tall, CGSize(width: 540, height: 960)] {
            for scale in [0.5, 1, 1.7] {
                var s = style
                s.scale = scale
                let r = try #require(text.render(style: s, canvas: canvas))
                shapes.append(Double(r.size.width / r.size.height))
                let k = min(canvas.width, canvas.height) * 0.9 / RichText.width * CGFloat(scale)
                #expect(r.size.width <= (RichText.width + 24) * k + 1)
            }
        }
        #expect((shapes.max() ?? 0) - (shapes.min() ?? 0) < 0.03, "\(shapes)")
    }

    @Test func everyPieceHasItsOwnLook() throws {
        var big = RichText.Look()
        big.size = 64
        big.color = 0xFFFF0000
        let text = RichText(runs: [.init(text: "small ", look: .init()), .init(text: "BIG", look: big)])
        let back = try JSONDecoder().decode(RichText.self, from: JSONEncoder().encode(text))
        #expect(back == text && back.text == "small BIG" && back.color == nil)
        #expect(text.colored(0xFF00FF00).color == 0xFF00FF00)
        let plain = try #require(RichText("small BIG").render(style: style, canvas: wide)), mixed = try #require(text.render(style: style, canvas: wide))
        #expect(mixed.size.height > plain.size.height * 1.5)
    }

    @Test func theColorAndTheBoxAreDrawn() throws {
        var look = RichText.Look()
        look.color = 0xFFFF0000
        look.size = 100
        var s = style
        s.outline = false
        s.boxOpacity = 100
        s.boxColor = 0xFF0000FF
        let r = try #require(RichText("\u{2588}\u{2588}", look: look).render(style: s, canvas: CGSize(width: 400, height: 400)))
        let colors = try #require(PixelColors(r.image))
        let corner = colors.color(at: CGPoint(x: 0.5, y: 0.03)), middle = colors.color(at: CGPoint(x: 0.4, y: 0.5))
        #expect(corner & 0xFF > 200 && (corner >> 16) & 0xFF < 60, "\(String(corner, radix: 16))")
        #expect((middle >> 16) & 0xFF > 200 && middle & 0xFF < 60, "\(String(middle, radix: 16))")
    }

    @Test func emptyLinesAroundTheTextAreCutOff() {
        #expect(RichText("\n\nHi\nthere \n\n").trimmed.text == "Hi\nthere")
        #expect(RichText(" \n ").isBlank && RichText(" \n ").trimmed.text.trimmingCharacters(in: .whitespaces).isEmpty)
    }

    @Test func aTallTextStartsSmallerToBeSeenWhole() throws {
        let text = RichText(Array(repeating: "line", count: 30).joined(separator: "\n")), scale = text.fittingScale(canvas: wide)
        #expect(scale < 1 && RichText("Hi").fittingScale(canvas: wide) == 1)
        var s = style
        s.scale = scale
        #expect(try #require(text.render(style: s, canvas: wide)).size.height <= wide.height * 0.91)
    }

    @Test func theLargestZoomIsWhatIsDrawn() throws {
        let text = RichText("Hello"), largest = text.maxScale(canvas: tall)
        var s = style
        s.scale = largest
        let a = try #require(text.render(style: s, canvas: tall))
        s.scale = largest * 3
        #expect(try #require(text.render(style: s, canvas: tall)).size == a.size)
        #expect(max(a.size.width, a.size.height) <= 2 * tall.height + 2)
    }

    /// Titles of older versions keep their lines and nearly their size when they are opened for writing.
    @Test(arguments: [CGSize(width: 1920, height: 1080), CGSize(width: 1080, height: 1920)])
    func olderTitlesKeepTheirLook(canvas: CGSize) throws {
        for text in ["Title", "Several words that take more than one line of the frame", "Supercalifragilisticexpialidocious"] {
            var old = TextTitle(text: text, start: 0, end: 3)
            old.style.scale = 1.2
            let before = try #require(TitleImages.render(old, canvas: canvas))
            let (rich, scale) = RichText.converted(from: old, canvas: canvas)
            let lines = SubtitleRenderer.lines(of: text, style: old.style, canvas: canvas).lines
            #expect(RichText.Sheet(rich.attributed).lines == lines, "\(text)")
            #expect(lines.count == SubtitleRenderer.lineCount(text, style: old.style, canvas: canvas) || lines.count == 1)
            old.setScale(scale)
            old.write(rich)
            let after = try #require(TitleImages.render(old, canvas: canvas))
            #expect(abs(after.size.width / before.size.width - 1) < 0.1, "\(text): \(before.size) → \(after.size)")
            #expect(abs(after.size.height / before.size.height - 1) < 0.2, "\(text): \(before.size) → \(after.size)")
        }
    }
}

@Suite("Lists in a text")
struct TextListTests {
    private func apply(_ edits: [TextList.Edit], to text: String) -> String {
        edits.reduce(text) { ($0 as NSString).replacingCharacters(in: $1.range, with: $1.text) }
    }

    @Test func linesBecomeAListAndBack() {
        let text = "one\ntwo\nthree", all = NSRange(location: 0, length: (text as NSString).length)
        let bullets = apply(TextList.bullets.toggled(in: text, at: all), to: text)
        #expect(bullets == "• one\n• two\n• three")
        let whole = NSRange(location: 0, length: (bullets as NSString).length)
        #expect(TextList.kind(in: bullets, at: whole) == .bullets)
        let numbers = apply(TextList.numbers.toggled(in: bullets, at: whole), to: bullets)
        #expect(numbers == "1. one\n2. two\n3. three")
        #expect(apply(TextList.numbers.toggled(in: numbers, at: NSRange(location: 0, length: (numbers as NSString).length)), to: numbers) == text)
    }

    @Test func onlyTheLineOfTheCursorIsChanged() {
        #expect(apply(TextList.bullets.toggled(in: "one\ntwo", at: NSRange(location: 5, length: 0)), to: "one\ntwo") == "one\n• two")
        #expect(TextList.kind(in: "one\n• two", at: NSRange(location: 0, length: 6)) == nil)
        #expect(apply(TextList.numbers.toggled(in: "", at: NSRange(location: 0, length: 0)), to: "") == "1. ")
    }

    @Test func returnGoesOnWithTheListAndEndsIt() {
        #expect(TextList.afterReturn(in: "• one", at: NSRange(location: 5, length: 0)) == .init(range: NSRange(location: 5, length: 0), text: "\n• "))
        #expect(TextList.afterReturn(in: "9. one", at: NSRange(location: 6, length: 0))?.text == "\n10. ")
        #expect(TextList.afterReturn(in: "• one\n• ", at: NSRange(location: 8, length: 0)) == .init(range: NSRange(location: 6, length: 2), text: ""))
        #expect(TextList.afterReturn(in: "one", at: NSRange(location: 3, length: 0)) == nil)
        #expect(TextList.afterReturn(in: "• one", at: NSRange(location: 0, length: 0)) == nil, "Before the mark")
    }

    @Test func numbersStayInOrder() {
        #expect(apply(TextList.renumbered("1. a\n2. b\n2. c\ntext\n5. d"), to: "1. a\n2. b\n2. c\ntext\n5. d") == "1. a\n2. b\n3. c\ntext\n1. d")
        #expect(TextList.renumbered("1. a\n2. b").isEmpty)
        #expect(TextList.mark(of: "2026. ") == nil && TextList.mark(of: "3.5 kg") == nil)
    }

    @Test func deletingBeforeTheFirstLetterTakesTheMark() {
        #expect(TextList.deletingMark(in: "a\n• b", range: NSRange(location: 3, length: 1)) == .init(range: NSRange(location: 2, length: 2), text: ""))
        #expect(TextList.deletingMark(in: "a\n• b", range: NSRange(location: 4, length: 1)) == nil)
    }
}

@Suite("The window of a title", .serialized)
@MainActor
struct TitleWriterTests {
    private func type(_ text: String, into w: TitleWriter) {
        for c in text {
            let range = w.view.selectedRange
            guard w.textView(w.view, shouldChangeTextIn: range, replacementText: String(c)) else { continue }
            w.view.textStorage.replaceCharacters(in: range, with: NSAttributedString(string: String(c), attributes: w.view.typingAttributes))
            w.view.selectedRange = NSRange(location: range.location + (String(c) as NSString).length, length: 0)
            w.textViewDidChange(w.view)
        }
    }

    @Test func aListIsWrittenWithReturns() {
        let w = TitleWriter(RichText(""))
        #expect(w.isBlank && !w.isChanged)
        type("Buy\n", into: w)
        w.toggle(.numbers)
        type("milk\nbread\n\nend", into: w)
        #expect(w.text.text == "Buy\n1. milk\n2. bread\nend", "\(w.text.text)")
        #expect(w.list == nil && !w.isBlank && w.isChanged)
    }

    @Test func aLookIsForTheSelectionOrForAll() {
        let w = TitleWriter(RichText("one two"))
        w.view.selectedRange = NSRange(location: 4, length: 3)
        w.change { $0.isItalic = true }
        #expect(w.text.runs.map(\.text) == ["one ", "two"] && w.text.runs.map(\.look.isItalic) == [false, true])
        w.view.selectedRange = NSRange(location: 7, length: 0)
        w.change { $0.size = 50 }
        #expect(w.text.runs.allSatisfy { $0.look.size == 50 } && w.text.runs.count == 2)
        type("!", into: w)
        #expect(w.text.runs.last?.text == "two!")
        w.align(.leading)
        #expect(w.text.alignment == .leading && w.text.text == "one two!")
    }

    @Test func pastedTextGetsTheLook() {
        let w = TitleWriter(RichText("a"))
        w.view.textStorage.append(NSAttributedString(string: "b", attributes: [.font: UIFont.systemFont(ofSize: 5)]))
        w.textViewDidChange(w.view)
        #expect(w.text == RichText("ab"))
    }

    @Test func theWindowAndTheVideoHaveTheSameLines() {
        let text = RichText("A long line that does not fit the sheet, and one more with other words in it")
        let w = TitleWriter(text)
        w.view.layoutIfNeeded()
        var lines: [String] = []
        let manager = w.view.layoutManager
        manager.enumerateLineFragments(forGlyphRange: manager.glyphRange(for: w.view.textContainer)) { _, _, _, glyphs, _ in
            lines.append((w.view.text as NSString).substring(with: manager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)))
        }
        #expect(lines == RichText.Sheet(text.attributed).lines && lines.count > 1)
    }

    private func editor() -> Editor {
        let ed = Editor()
        ed.project = TestMedia.project(file: "a.mp4", duration: 10)
        ed.panel = .layers
        ed.pos = 2
        return ed
    }

    @Test func doneAddsTheTextAndItIsSeenAtOnce() throws {
        let ed = editor()
        ed.startTitle()
        let draft = try #require(ed.titleDraft)
        #expect(ed.project.titles.isEmpty)
        ed.finish(draft, with: RichText(" \n"))
        #expect(ed.titleDraft == nil && ed.project.titles.isEmpty && !ed.canUndo)
        ed.startTitle()
        ed.finish(draft, with: RichText("Hello\nthere\n"))
        let t = try #require(ed.project.titles.first)
        #expect(t.text == "Hello\nthere" && t.rich?.text == t.text && t.start == 2 && ed.isOpen(.title(t.id)))
        #expect(TitleAnimation.look(t, at: 0).alpha < 0.01 && ed.look(of: t, at: ed.pos).alpha == 1, "Its appearance would hide it")
        ed.select(nil)
        #expect(ed.look(of: t, at: ed.pos).alpha < 0.01)
        ed.undo()
        #expect(ed.project.titles.isEmpty)
    }

    @Test func writingAgainIsOneStepAndNothingIfNothingChanged() throws {
        let ed = editor()
        ed.project.titles = [TextTitle(text: "Old title", start: 1, end: 5)]
        ed.selectedTitle = ed.project.titles[0].id
        let old = ed.project.titles[0]
        ed.editTitle()
        var draft = try #require(ed.titleDraft)
        ed.finish(draft, with: draft.text)
        #expect(ed.project.titles[0] == old && !ed.canUndo, "Older titles stay as they are until they are changed")
        ed.editTitle()
        draft = try #require(ed.titleDraft)
        ed.finish(draft, with: RichText("New"))
        #expect(ed.project.titles[0].text == "New" && ed.project.titles[0].rich != nil)
        ed.undo()
        #expect(ed.project.titles[0] == old && !ed.canUndo)
    }
}

@Suite("Titles that move")
@MainActor
struct TitleMotionTests {
    private func title() -> TextTitle {
        var look = RichText.Look()
        look.size = 60
        look.color = 0xFFFF0000
        var t = TextTitle(RichText("\u{2588}\u{2588}\u{2588}", look: look), start: 1, end: 5)
        t.anim = 0
        t.style.outline = false
        t.keys = [MotionKey(t: 0, cx: 0.25, cy: 0.5, scale: 1, rot: 0, alpha: 1), MotionKey(t: 2, cx: 0.75, cy: 0.5, scale: 0.5, rot: 0, alpha: 1)]
        return t
    }

    @Test func itTravelsBetweenItsKeysInTheExport() throws {
        let size = CGSize(width: 400, height: 200), t = title(), track = TitleTrack([t]), ctx = CIContext()
        let black = CIImage(color: .black).cropped(to: CGRect(origin: .zero, size: size))
        func isRed(_ x: Double, at time: Double) throws -> Bool {
            let image = try #require(ctx.createCGImage(track.draw(over: black, at: time, canvas: size), from: black.extent))
            return ((try #require(PixelColors(image)).color(at: CGPoint(x: x, y: 0.5)) >> 16) & 0xFF) > 150
        }
        #expect(try isRed(0.25, at: 1.01) && !isRed(0.75, at: 1.01))
        #expect(try !isRed(0.25, at: 3.5) && isRed(0.75, at: 3.5))
        // One picture for all sizes of the motion.
        let first = try #require(TitleImages.posed(t, at: 0, canvas: size)), last = try #require(TitleImages.posed(t, at: 2, canvas: size))
        #expect(first.image === last.image && abs(first.factor - 1) < 0.001 && abs(last.factor - 0.5) < 0.001)
    }

    @Test func aChangeWritesAKeyAndTheStartLeavesThemInPlace() {
        var t = title()
        var s = t.motionState(at: 1)
        s.cy = 0.2
        t.place(s, at: 1)
        #expect(t.keys.count == 3 && t.keys[1].cy == 0.2)
        t.moveStart(to: 1.5)
        #expect(t.keys.map(\.t) == [-0.5, 0.5, 1.5] && t.motionState(at: 0.5).cy == 0.2)
        t.setScale(t.style.scale * 2)
        #expect(t.keys[0].scale == 2 && t.keys[2].scale == 1)
    }

    @Test func projectsKeepTheMotion() throws {
        let t = title()
        #expect(try JSONDecoder().decode(TextTitle.self, from: JSONEncoder().encode(t)) == t)
        let old = try JSONDecoder().decode(TextTitle.self, from: Data(#"{"text": "Hi", "start": 1}"#.utf8))
        #expect(old.rich == nil && old.keys.isEmpty)
    }
}

@Suite("Room for the panel")
@MainActor
struct EmptyLaneTests {
    /// Lanes that only offer to add something give their room to an open panel, except the one of the panel itself.
    @Test func emptyLanesAreHiddenWhileSomethingElseIsEdited() {
        let ed = Editor()
        ed.project = TestMedia.project(file: "a.mp4", duration: 10)
        func height() -> CGFloat {
            UIHostingController(rootView: TimelineView(ed: ed, onAddClip: {})).sizeThatFits(in: CGSize(width: 390, height: 1000)).height
        }
        let all = height()
        ed.panel = .layers
        let layers = height()
        #expect(all - layers > 45, "\(all) → \(layers)")
        ed.panel = .captions
        #expect(height() > layers + 15)
        ed.panel = .sound
        #expect(height() > layers + 15 && height() < all)
    }

    @Test func theSizeOverTheVideoCanBeRead() {
        for theme in Theme.themes { #expect(Theme.contrast(theme[0], theme[3]) >= 4.5) }
    }
}
