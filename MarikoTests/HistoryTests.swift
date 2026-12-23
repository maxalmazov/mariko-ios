import Foundation
import Testing
@testable import Mariko

@Suite("Undo and redo history")
struct HistoryTests {
    @Test func undoThenRedoRestoresTheState() {
        var h = EditHistory<Int>()
        var current = 1
        h.record(current); current = 2
        current = h.undo(from: current) ?? current
        #expect(current == 1)
        current = h.redo(from: current) ?? current
        #expect(current == 2)
        #expect(!h.canRedo && h.canUndo)
    }

    @Test func manyUndosAndRedosWalkTheHistory() {
        var h = EditHistory<Int>()
        var current = 0
        for v in 1...5 { h.record(current); current = v }
        for expected in [4, 3, 2] { current = h.undo(from: current) ?? current; #expect(current == expected) }
        for expected in [3, 4, 5] { current = h.redo(from: current) ?? current; #expect(current == expected) }
        #expect(h.redo(from: current) == nil)
    }

    @Test func newEditDropsTheRedoBranch() {
        var h = EditHistory<String>()
        var current = "a"
        h.record(current); current = "b"
        current = h.undo(from: current) ?? current
        #expect(h.canRedo)
        h.record(current); current = "c"
        #expect(!h.canRedo)
        #expect(h.redo(from: current) == nil)
        current = h.undo(from: current) ?? current
        #expect(current == "a")
    }

    @Test func nothingToRedoAtStart() {
        var h = EditHistory<Int>()
        #expect(!h.canRedo && !h.canUndo)
        #expect(h.redo(from: 1) == nil)
        #expect(h.undo(from: 1) == nil)
    }

    @Test func limitKeepsTheNewestSteps() {
        var h = EditHistory<Int>(limit: 3)
        var current = 0
        for v in 1...10 { h.record(current); current = v }
        #expect(h.undoStates == [7, 8, 9])
    }

    @Test func complexProjectStateRoundTrips() {
        var project = TestMedia.project(file: "a.mov", duration: 4)
        project.audios = [AudioTrack(file: "m.m4a", name: "M", duration: 3)]
        project.overlays = [OverlayItem(file: "w.mov", name: "W", duration: 2, srcDuration: 2, dispW: 10, dispH: 10, hasAudio: false)]
        project.stickers = [Sticker(key: "v:star", start: 0, end: 1)]
        var h = EditHistory<EditableContent>()
        let before = EditableContent(of: project)

        // One edit touching crop, filters, keyframes, order and duration at once.
        h.record(EditableContent(of: project))
        project.clips[0].cropL = 0.3
        project.clips[0].filter = 4
        project.clips[0].trim(srcStart: 1, duration: 2)
        project.overlays[0].setKey(at: 0.5)
        project.overlays[0].rot = 45
        project.stickers[0].setKey(0.2)
        project.audios[0].trimStart(by: 1)
        project.clips[0].cues = [Cue(start: 0, end: 1, text: "hi")]
        let after = EditableContent(of: project)

        if let undone = h.undo(from: EditableContent(of: project)) { undone.apply(to: &project) }
        #expect(EditableContent(of: project) == before)
        if let redone = h.redo(from: EditableContent(of: project)) { redone.apply(to: &project) }
        #expect(EditableContent(of: project) == after)
    }

    @Test func videoSoundSettingsAreUndoneAndRedone() {
        var project = TestMedia.project(file: "a.mov", duration: 4)
        var h = EditHistory<EditableContent>()
        let before = EditableContent(of: project)
        h.record(EditableContent(of: project))
        project.videoEq = EQ(low: -4, mid: 3, high: 2)
        project.videoNoiseReduction = 0.6
        project.preservePitch = false
        let after = EditableContent(of: project)
        #expect(after != before)

        if let undone = h.undo(from: EditableContent(of: project)) { undone.apply(to: &project) }
        #expect(project.videoEq == EQ())
        #expect(project.videoNoiseReduction == 0)
        #expect(project.preservePitch)
        if let redone = h.redo(from: EditableContent(of: project)) { redone.apply(to: &project) }
        #expect(project.videoEq == EQ(low: -4, mid: 3, high: 2))
        #expect(project.videoNoiseReduction == 0.6)
        #expect(!project.preservePitch)
    }

    /// The sound check turns noise reduction on and promises that Undo puts everything back.
    @MainActor
    @Test func editorUndoesNoiseReductionFromTheSoundCheck() {
        let ed = Editor()
        ed.project = TestMedia.project(file: "a.mov", duration: 4)
        ed.pushUndo()
        ed.project.videoNoiseReduction = max(ed.project.videoNoiseReduction, 0.6)
        ed.undo()
        #expect(ed.project.videoNoiseReduction == 0)
        ed.redo()
        #expect(ed.project.videoNoiseReduction == 0.6)
    }

    /// The subtitle style lives outside the project, but an Undo step must still bring it back.
    @MainActor
    @Test func undoBringsBackTheSubtitleStyle() {
        let ed = Editor()
        ed.project = TestMedia.project(file: "a.mov", duration: 4)
        ed.style = StyleSettings()
        ed.pushUndo()
        ed.style.textColor = 0xFF00FF00
        ed.undo()
        #expect(ed.style == StyleSettings())
        ed.redo()
        #expect(ed.style.textColor == 0xFF00FF00)
    }

    @MainActor
    @Test func theFrameFormatIsUndoneAndRedone() {
        let ed = Editor()
        ed.project = TestMedia.project(file: "a.mov", duration: 4)
        ed.setAspect(1)
        #expect(ed.canUndo)
        ed.undo()
        #expect(ed.project.aspectIdx == 0)
        ed.redo()
        #expect(ed.project.aspectIdx == 1)
        // Choosing the same format again is not a change.
        ed.undo()
        ed.setAspect(0)
        #expect(!ed.canUndo)
    }

    @Test func historyKeepsItsMediaFiles() {
        var project = TestMedia.project(file: "first.mov", duration: 4)
        var h = EditHistory<EditableContent>()
        h.record(EditableContent(of: project))
        // The part is replaced; "first.mov" now lives only in the history.
        project.clips = [Clip(file: "second.mov", name: "B", duration: 1, srcStart: 0, srcDuration: 1, dispW: 1, dispH: 1, hasAudio: false)]
        let kept = h.allStates.reduce(project.mediaFiles) { $0.union($1.mediaFiles) }
        #expect(kept == ["first.mov", "second.mov"])
    }
}
