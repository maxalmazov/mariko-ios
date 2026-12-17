import Foundation
import Testing
@testable import Mariko

@Suite("Keyframe motion")
struct MotionTests {
    private let fixed = MotionState(cx: 0.5, cy: 0.5, scale: 0.3, rot: 0, alpha: 1)

    @Test func noKeysGiveTheFixedState() {
        #expect(Motion.state(of: [], at: 3, fallback: fixed) == fixed)
    }

    @Test func settingKeysSortsAndReplacesNearbyOnes() {
        var keys = Motion.setting(fixed, at: 2, in: [], length: 5)
        keys = Motion.setting(MotionState(cx: 0, cy: 0, scale: 1, rot: 0, alpha: 1), at: 1, in: keys, length: 5)
        #expect(keys.map(\.t) == [1, 2])
        keys = Motion.setting(fixed, at: 1.05, in: keys, length: 5)
        #expect(keys.count == 2 && keys[0].cx == 0.5)
        #expect(Motion.setting(fixed, at: 99, in: [], length: 5)[0].t == 5)
    }

    @Test(arguments: 0..<5)
    func presetsStartAndFinishAtTheState(kind: Int) {
        let keys = Motion.preset(kind, for: fixed, length: 4)
        #expect(keys.count >= 2)
        #expect(keys.first?.t == 0)
        #expect(keys[1].cx == fixed.cx && keys[1].scale == fixed.scale)
        #expect(keys.map(\.t) == keys.map(\.t).sorted())
    }

    @Test func flyInStartsOutsideTheFrame() {
        #expect(Motion.preset(0, for: fixed, length: 4)[0].cx < 0)
        #expect(Motion.preset(1, for: fixed, length: 4)[0].cx > 1)
    }
}

@Suite("Overlay window speed and motion")
struct OverlayMotionTests {
    private func makeOverlay() -> OverlayItem {
        var item = OverlayItem(file: "w.mov", name: "W", duration: 4, srcDuration: 20, dispW: 1920, dispH: 1080, hasAudio: true)
        item.start = 2
        item.srcStart = 2
        return item
    }

    @Test func speedKeepsTheSourcePart() {
        var item = makeOverlay()
        item.setSpeed(2, timelineLength: 30)
        #expect(item.speed == 2)
        #expect(item.duration == 2)
        #expect(item.srcSpan == 4)
        item.setSpeed(0.5, timelineLength: 30)
        #expect(item.duration == 8)
    }

    @Test func slowWindowIsCutAtTheEndOfTheVideo() {
        var item = makeOverlay()
        item.setSpeed(0.25, timelineLength: 10)
        #expect(item.duration == 8)
    }

    @Test func trimWithSpeedMovesTheSourceFaster() {
        var item = makeOverlay()
        item.setSpeed(2, timelineLength: 30)
        item.trimStart(by: 0.5)
        #expect(item.srcStart == 3)
        #expect(item.duration == 1.5)
        item.trimEnd(by: 100, timelineLength: 30)
        // (20 - 3) / 2 seconds of source are left.
        #expect(item.duration == 8.5)
    }

    @Test func motionKeysFollowTheWindow() {
        var item = makeOverlay()
        item.cx = 0.2
        item.setKey(at: 0)
        item.cx = 0.8
        item.setKey(at: 2)
        #expect(abs(item.motionState(at: 1).cx - 0.5) < 1e-9)
        item.applyMotion(at: 2)
        #expect(item.cx == 0.8)
        #expect(item.hasKey(near: 1.95))
        item.trimStart(by: 1)
        #expect(item.keys.map(\.t) == [1])
        item.removeKey(near: 1)
        #expect(item.keys.isEmpty)
    }

    @Test func cropChangesTheWindowShape() {
        var item = makeOverlay()
        #expect(!item.hasCrop)
        item.cropR = 0.5
        #expect(item.hasCrop)
        #expect(item.effW == 960)
    }

    @Test func oldWindowsStillOpen() throws {
        let json = #"{"file": "w.mov", "name": "W", "duration": 3, "srcDuration": 9, "dispW": 720, "dispH": 1280, "hasAudio": true, "cx": 0.1}"#
        let item = try JSONDecoder().decode(OverlayItem.self, from: Data(json.utf8))
        #expect(item.speed == 1)
        #expect(item.keys.isEmpty)
        #expect(item.cropR == 1)
        #expect(item.cx == 0.1)
    }

    @Test func looksOfWindowsDoNotRebuildButSpeedDoes() {
        var project = Project(name: "P")
        project.clips = [Clip(file: "a.mov", name: "A", duration: 10, srcStart: 0, srcDuration: 10, dispW: 1080, dispH: 1920, hasAudio: true)]
        project.overlays = [makeOverlay()]
        var looks = project
        looks.overlays[0].setKey(at: 1)
        looks.overlays[0].cropL = 0.2
        looks.overlays[0].rot = 30
        #expect(looks.compositionSignature() == project.compositionSignature())
        var faster = project
        faster.overlays[0].setSpeed(2, timelineLength: 10)
        #expect(faster.compositionSignature() != project.compositionSignature())
        var trimmed = project
        trimmed.audios = [AudioTrack(file: "m.m4a", name: "M", duration: 5)]
        var trimmedMore = trimmed
        trimmedMore.audios[0].trimStart(by: 1)
        #expect(trimmedMore.compositionSignature() != trimmed.compositionSignature())
    }
}
