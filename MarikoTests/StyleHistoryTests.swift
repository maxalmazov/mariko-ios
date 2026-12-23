import Foundation
import Testing
@testable import Mariko

@Suite("Undo of the subtitle style", .serialized)
@MainActor
struct StyleHistoryTests {
    private func editor() -> Editor {
        let ed = Editor()
        ed.project = TestMedia.project(file: "a.mov", duration: 4)
        ed.style = StyleSettings()
        return ed
    }

    @Test func aStyleChangeIsOneStep() {
        let ed = editor()
        let original = ed.style
        ed.changeStyle { $0.textColor = 0xFF00FF00 }
        #expect(ed.canUndo)
        ed.undo()
        #expect(ed.style == original)
        #expect(!ed.canUndo)
        ed.redo()
        #expect(ed.style.textColor == 0xFF00FF00)
    }

    @Test func aSliderMoveIsOneStep() {
        let ed = editor()
        let original = ed.style
        for size in [5.0, 6, 7, 8] { ed.adjustStyle { $0.sizePct = size } }
        ed.endStyleAdjustment()
        #expect(ed.style.sizePct == 8)
        ed.undo()
        #expect(ed.style == original)
        #expect(!ed.canUndo)
        ed.redo()
        #expect(ed.style.sizePct == 8)
    }

    @Test func nothingChangedMakesNoStep() {
        let ed = editor()
        let size = ed.style.sizePct
        ed.changeStyle { $0.sizePct = size }
        #expect(!ed.canUndo)
        ed.adjustStyle { $0.sizePct = size + 1 }
        ed.adjustStyle { $0.sizePct = size }
        ed.endStyleAdjustment()
        #expect(!ed.canUndo)
    }

    @Test func templatesAndResetAreUndone() throws {
        let ed = editor()
        let original = ed.style
        // The first template that looks different from the standard style.
        let index = try #require(Presets.templateNames.indices.first { i in
            var t = original
            t.applyFull(Presets.template(original, i))
            return t != original
        })
        ed.changeStyle { $0.applyFull(Presets.template($0, index)) }
        let templated = ed.style
        #expect(templated != original)
        ed.resetStyle()
        #expect(ed.style == StyleSettings())
        ed.undo()
        #expect(ed.style == templated)
        ed.undo()
        #expect(ed.style == original)
    }

    @Test func undoingAnEditDoesNotSpoilTheStyle() {
        let ed = editor()
        let original = ed.style
        ed.pushUndo()
        ed.project.clips[0].filter = 3
        ed.changeStyle { $0.bold.toggle() }
        let styled = ed.style
        ed.undo()
        #expect(ed.style == original)
        #expect(ed.project.clips[0].filter == 3)
        ed.undo()
        #expect(ed.style == original)
        #expect(ed.project.clips[0].filter == 0)
        ed.redo()
        #expect(ed.style == original)
        #expect(ed.project.clips[0].filter == 3)
        ed.redo()
        #expect(ed.style == styled)
    }

    @Test func historyStillKeepsItsMediaFiles() {
        let ed = editor()
        ed.pushUndo()
        ed.project.clips = [Clip(file: "second.mov", name: "B", duration: 1, srcStart: 0, srcDuration: 1, dispW: 1, dispH: 1, hasAudio: false)]
        #expect(ed.mediaInUse.isSuperset(of: ["a.mov", "second.mov"]))
    }
}
