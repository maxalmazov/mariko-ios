import Foundation
import Testing
@testable import Mariko

@Suite("Volume points of the video sound")
struct ClipVolumeTests {
    /// Ten seconds of a file starting at its 5th second, with points at 2 s (100 %) and 6 s (20 %).
    private func part() -> Clip {
        var c = Clip(file: "a.mov", name: "A", duration: 10, srcStart: 5, srcDuration: 30, dispW: 160, dispH: 120, hasAudio: true)
        c.setVolumeKey(at: 2, pct: 100)
        c.setVolumeKey(at: 6, pct: 20)
        return c
    }

    private func value(_ ramps: [Ducking.Ramp], at t: Double) -> Double {
        var v = 0.0
        for r in ramps where r.start <= t {
            v = t >= r.end ? r.to : r.from + (r.to - r.from) * (t - r.start) / max(1e-9, r.end - r.start)
        }
        return v
    }

    @Test func pointsUseTheSameMathsAsTracks() {
        let c = part()
        let track = [VolumeKey(t: 2, pct: 100), VolumeKey(t: 6, pct: 20)]
        for t in stride(from: 0.0, through: 10.0, by: 0.25) {
            #expect(abs(c.volumeKeyGain(at: t) - AudioEnvelope.keyGain(track, at: t)) < 1e-9)
        }
        #expect(c.visibleVolumeKeys == track)
    }

    @Test func pointsAreMultipliedByPartAndOverallVolume() {
        var c = part()
        c.volPct = 50
        let ramps = AudioEnvelope.videoRamps(parts: [VideoSoundPart(clip: c, start: 0, end: 10)], muted: [(8, 9)], base: 0.8)
        #expect(abs(value(ramps, at: 1) - 0.4) < 1e-6)
        #expect(abs(value(ramps, at: 4) - 0.8 * 0.5 * 0.6) < 1e-3)
        #expect(abs(value(ramps, at: 7) - 0.8 * 0.5 * 0.2) < 1e-3)
        #expect(value(ramps, at: 8.5) == 0)
        #expect(abs(value(ramps, at: 9.5) - 0.08) < 1e-3)
        // Ramps never overlap: AVFoundation refuses overlapping ones.
        for (a, b) in zip(ramps, ramps.dropFirst()) { #expect(a.end <= b.start + 1e-9) }
    }

    @Test func cuttingKeepsTheCurveInBothHalves() {
        var head = part()
        let whole = head
        let tail = head.split(at: 4)
        for t in stride(from: 0.0, to: 10.0, by: 0.25) {
            let g = t < 4 ? head.volumeKeyGain(at: t) : tail.volumeKeyGain(at: t - 4)
            #expect(abs(g - whole.volumeKeyGain(at: t)) < 1e-9)
        }
        #expect(head.visibleVolumeKeys.count == 1 && tail.visibleVolumeKeys.count == 1)
        #expect(abs(tail.visibleVolumeKeys[0].t - 2) < 1e-9)
    }

    @Test func trimmingHidesPointsAndBringsThemBack() {
        var c = part()
        c.trim(srcStart: 8, duration: 7)
        #expect(c.visibleVolumeKeys.map(\.pct) == [20])
        #expect(abs(c.volumeKeyGain(at: 0) - part().volumeKeyGain(at: 3)) < 1e-9)
        c.trim(srcStart: 5, duration: 10)
        #expect(c.visibleVolumeKeys == part().visibleVolumeKeys)
    }

    @Test func speedMovesThePointsWithTheSound() {
        var c = part()
        c.setSpeed(2)
        #expect(c.visibleVolumeKeys.map(\.t) == [1, 3])
        c.setSpeedCurve([2, 1, 0.5, 1, 2], base: 1)
        // The point is still heard at the same moment of the recording.
        #expect(abs(c.timeMap.source(local: c.visibleVolumeKeys[1].t) - 11) < 0.01)
        let ramps = AudioEnvelope.videoRamps(parts: [VideoSoundPart(clip: c, start: 0, end: c.duration)], muted: [], base: 1)
        for t in stride(from: 0.3, to: c.duration - 0.1, by: 0.37) { #expect(abs(value(ramps, at: t) - c.volumeKeyGain(at: t)) < 0.02) }
    }

    @MainActor
    @Test func reorderingAndCopyingCarryThePoints() {
        let ed = Editor()
        ed.project = TestMedia.project(file: "b.mov", duration: 3)
        ed.project.clips.insert(part(), at: 0)
        ed.pos = 1
        ed.moveClip(1)
        #expect(ed.project.clips[1].visibleVolumeKeys == part().visibleVolumeKeys)
        #expect(ed.project.clips[0].volumeKeys.isEmpty)
        ed.duplicateClip()
        #expect(ed.project.clips[2].volumeKeys == part().volumeKeys)
    }

    @MainActor
    @Test func pointsAreEditedAtThePlayheadAndUndone() {
        let ed = Editor()
        ed.project = TestMedia.project(file: "a.mov", duration: 4)
        ed.pos = 1
        ed.setClipVolumeKey(pct: 30)
        ed.pos = 3
        ed.setClipVolumeKey(pct: 90)
        #expect(ed.project.clips[0].visibleVolumeKeys == [VolumeKey(t: 1, pct: 30), VolumeKey(t: 3, pct: 90)])
        ed.setClipVolumeKey(pct: 90)
        ed.undo()
        #expect(ed.project.clips[0].visibleVolumeKeys == [VolumeKey(t: 1, pct: 30)])
        ed.redo()
        #expect(ed.project.clips[0].volumeKeys.count == 2)
        ed.removeClipVolumeKey()
        #expect(ed.project.clips[0].visibleVolumeKeys == [VolumeKey(t: 1, pct: 30)])
        ed.pos = 1
        ed.removeClipVolumeKey()
        #expect(ed.project.clips[0].volumeKeys.isEmpty)
    }

    @MainActor
    @Test func theOverallVolumeIsUndone() {
        let ed = Editor()
        ed.project = TestMedia.project(file: "a.mov", duration: 4)
        ed.setOrigVolume(40)
        ed.undo()
        #expect(ed.project.origVolPct == 100)
        ed.setOrigVolume(100)
        #expect(!ed.canUndo)
    }

    @Test func pointsAreSavedAndOldProjectsHaveNone() throws {
        let c = try JSONDecoder().decode(Clip.self, from: JSONEncoder().encode(part()))
        #expect(c.volumeKeys == part().volumeKeys)
        let old = try JSONDecoder().decode(Clip.self, from: Data(#"{"file":"a.mov","duration":3,"srcDuration":3,"dispW":10,"dispH":10}"#.utf8))
        #expect(old.volumeKeys.isEmpty)
        #expect(old.volumeKeyGain(at: 1) == 1)
    }

    /// The same promise for music and voice tracks: a cut or a trim used to leave the points behind.
    @Test func trackPointsStayOnTheirSoundToo() {
        var a = AudioTrack(file: "m.m4a", name: "M", duration: 10)
        a.volumeKeys = [VolumeKey(t: 2, pct: 100), VolumeKey(t: 6, pct: 20)]
        let whole = a
        var trimmed = a
        trimmed.trimStart(by: 3)
        #expect(abs(AudioEnvelope.keyGain(trimmed.volumeKeys, at: 1) - AudioEnvelope.keyGain(whole.volumeKeys, at: 4)) < 1e-9)
        let tail = a.split(at: 4)
        #expect(abs(AudioEnvelope.keyGain(tail.volumeKeys, at: 1) - AudioEnvelope.keyGain(whole.volumeKeys, at: 5)) < 1e-9)
        #expect(abs(AudioEnvelope.keyGain(a.volumeKeys, at: 3) - AudioEnvelope.keyGain(whole.volumeKeys, at: 3)) < 1e-9)
    }
}
