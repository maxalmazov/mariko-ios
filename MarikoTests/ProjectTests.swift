import Foundation
import Testing
@testable import Mariko

@Suite("Project")
struct ProjectTests {
    private func makeProject() -> Project {
        var project = Project(name: "Test")
        project.clips = [Clip(file: "a.mov", name: "A", duration: 5, srcStart: 0, srcDuration: 5, dispW: 1080, dispH: 1920, hasAudio: true),
                         Clip(file: "b.mov", name: "B", duration: 3, srcStart: 1, srcDuration: 9, dispW: 1080, dispH: 1920, hasAudio: false)]
        project.overlays = [OverlayItem(file: "w.mov", name: "W", duration: 2, srcDuration: 4, dispW: 720, dispH: 720, hasAudio: true)]
        return project
    }

    @Test func totalIsTheSumOfClips() {
        #expect(makeProject().total == 8)
    }

    @Test func looksDoNotNeedANewComposition() {
        let project = makeProject()
        var changed = project
        changed.clips[0].filter = 5
        changed.clips[0].filterPct = 40
        changed.clips[1].trans = 2
        changed.clips[0].cropL = 0.2
        changed.clips[0].cues = [Cue(start: 0, end: 1, text: "hi")]
        changed.overlays[0].cx = 0.1
        changed.overlays[0].scale = 0.8
        changed.overlays[0].shape = 2
        changed.stickers = [Sticker(key: "v:star", start: 0, end: 1)]
        changed.position = 3
        changed.name = "Other"
        #expect(changed.compositionSignature() == project.compositionSignature())
    }

    @Test func timingAndSoundNeedANewComposition() {
        let project = makeProject()
        var a = project
        a.clips[0].duration = 4
        var b = project
        b.overlays[0].start = 1
        var c = project
        c.origVolPct = 50
        var d = project
        d.clips.swapAt(0, 1)
        for changed in [a, b, c, d] { #expect(changed.compositionSignature() != project.compositionSignature()) }
    }

    @Test func roundTripThroughJSON() throws {
        var project = makeProject()
        project.stickers = [Sticker(key: "t:WOW|1", start: 1, end: 2)]
        let data = try JSONEncoder().encode(project)
        let back = try JSONDecoder().decode(Project.self, from: data)
        #expect(back.clips == project.clips)
        #expect(back.overlays == project.overlays)
        #expect(back.stickers == project.stickers)
        #expect(back.name == project.name)
    }

    @Test func oldProjectsStillOpen() throws {
        // A project saved before windows, stickers, filters and crop existed.
        let json = """
        {"id": "p1", "name": "Old", "clips": [{"id": "\\(UUID().uuidString)", "file": "a.mov", "name": "A", "duration": 2,
          "srcStart": 0, "srcDuration": 2, "dispW": 1280, "dispH": 720, "hasAudio": true}]}
        """
        let project = try JSONDecoder().decode(Project.self, from: Data(json.utf8))
        #expect(project.clips.count == 1)
        #expect(project.clips[0].filter == 0)
        #expect(project.clips[0].cropR == 1)
        #expect(project.clips[0].speed == 1)
        #expect(project.overlays.isEmpty)
        #expect(project.stickers.isEmpty)
        #expect(project.fps == 30)
    }

    @Test func preferencesFallBackToDefaults() throws {
        let prefs = try JSONDecoder().decode(AppPrefs.self, from: Data("{\\"maxChars\\": 55}".utf8))
        #expect(prefs.maxChars == 55)
        #expect(prefs.engine == .giga)
        #expect(prefs.autoRecognize)
    }
}
