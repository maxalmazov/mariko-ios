import AVFoundation
import CoreGraphics
import Foundation
import Testing
@testable import Mariko

private func close(_ a: Double, _ b: Double, _ e: Double = 1e-6) -> Bool { abs(a - b) < e }

private func part(_ duration: Double = 10, from start: Double = 0, _ change: (inout Clip) -> Void = { _ in }) -> Clip {
    var c = Clip(file: "a.mov", name: "A", duration: duration, srcStart: start, srcDuration: 60, dispW: 1920, dispH: 1080, hasAudio: true)
    change(&c)
    return c
}

@Suite("Zoom points")
struct ZoomPointTests {
    @Test func theWindowNeverLeavesThePicture() {
        for zoom in [0.5, 1, 1.3, 2, 5] {
            for c in [-1.0, 0, 0.1, 0.5, 0.95, 1, 3] {
                let w = ZoomWindow(zoom: zoom, cx: c, cy: 1 - c)
                #expect(w.x >= 0 && w.y >= 0 && w.x + w.size <= 1 + 1e-12 && w.y + w.size <= 1 + 1e-12)
                #expect(w.zoom >= 1 && w.zoom <= 2 + 1e-9)
            }
        }
    }

    @Test func movementIsSmoothAndStaysInside() {
        let keys = [ZoomKey(t: 1, zoom: 1), ZoomKey(t: 3, zoom: 2, cx: 1, cy: 0), ZoomKey(t: 4, zoom: 1.2, cx: 0, cy: 1)]
        #expect(ZoomPath.window(of: keys, at: 0) == keys[0].window)
        #expect(ZoomPath.window(of: keys, at: 9) == keys[2].window)
        var last = ZoomPath.window(of: keys, at: 1)
        for t in stride(from: 1.0, through: 4.0, by: 0.01) {
            let w = ZoomPath.window(of: keys, at: t)
            #expect(w.x >= -1e-12 && w.y >= -1e-12 && w.x + w.size <= 1 + 1e-12 && w.y + w.size <= 1 + 1e-12)
            #expect(abs(w.x - last.x) < 0.02 && abs(w.size - last.size) < 0.02)
            last = w
        }
        // Half way in time is half way between the edges.
        #expect(close(ZoomPath.window(of: keys, at: 2).size, 0.75))
    }

    @Test func travelSetsHowLongTheMovementTakes() {
        let slow = [ZoomKey(t: 0, zoom: 1), ZoomKey(t: 4, zoom: 2, travel: 1)]
        #expect(ZoomPath.window(of: slow, at: 2.9).size == 1)
        #expect(close(ZoomPath.window(of: slow, at: 3.5).size, 0.75))
        let jump = [ZoomKey(t: 0, zoom: 1), ZoomKey(t: 4, zoom: 2, travel: 0)]
        #expect(ZoomPath.window(of: jump, at: 3.999).size == 1)
        #expect(close(ZoomPath.window(of: jump, at: 4).size, 0.5))
        // Longer than the way from the previous point: the whole way.
        let long = [ZoomKey(t: 2, zoom: 1), ZoomKey(t: 4, zoom: 2, travel: 10)]
        #expect(close(ZoomPath.window(of: long, at: 3).size, 0.75))
    }

    @Test func theFingersHoldThePicture() {
        let w = ZoomWindow(zoom: 1.5, cx: 0.5, cy: 0.5)
        let anchor = CGPoint(x: 0.8, y: 0.3)
        let closer = w.pinched(by: 1.2, around: anchor)
        #expect(close(closer.zoom, 1.8))
        // The place under the fingers is the same before and after.
        #expect(close(w.x + 0.8 * w.size, closer.x + 0.8 * closer.size))
        #expect(close(w.y + 0.3 * w.size, closer.y + 0.3 * closer.size))
        // The picture moves with the finger: to the right shows more of the left.
        #expect(close(w.dragged(by: CGSize(width: 0.1, height: 0)).x, w.x - 0.1 * w.size))
        #expect(w.pinched(by: 0.1, around: anchor) == .whole)
        #expect(close(w.pinched(by: 10, around: anchor).zoom, 2))
        #expect(ZoomWindow.whole.dragged(by: CGSize(width: 0.5, height: 0.5)) == .whole)
    }

    @Test func pointsAreSetReplacedAndMoved() {
        var c = part(from: 5)
        // Nothing to zoom: no point.
        c.setZoom(.whole, at: 2)
        #expect(c.zoomKeys.isEmpty)
        c.setZoom(ZoomWindow(zoom: 1.5, cx: 0.5, cy: 0.5), at: 2)
        c.setZoom(ZoomWindow(zoom: 1.4, cx: 0.5, cy: 0.5), at: 2.05)
        c.setZoom(.whole, at: 6)
        #expect(c.zoomKeys.map(\.t) == [7, 11])
        #expect(close(c.zoomKeys[0].zoom, 1.4))
        #expect(c.zoomKeyIndex(near: 6.05) == 1 && c.zoomKeyIndex(near: 5) == nil)
        c.moveZoomKey(at: 0, to: 9)
        #expect(close(c.visibleZoomKeys[0].local, 5.9))
        c.moveZoomKey(at: 0, to: -3)
        #expect(close(c.visibleZoomKeys[0].local, 0))
        c.removeZoomKey(at: 1)
        #expect(c.zoomKeys.count == 1)
    }

    @Test func aChangedAutomaticPointBelongsToTheUser() {
        var c = part { $0.zoomKeys = [ZoomKey(t: 1, zoom: 1.2, travel: 0.4, isAutomatic: true), ZoomKey(t: 5, zoom: 1, isAutomatic: true)] }
        c.setZoom(ZoomWindow(zoom: 1.2, cx: 0.5, cy: 0.5), at: 1)
        #expect(c.zoomKeys[0].isAutomatic)
        c.setZoom(ZoomWindow(zoom: 1.3, cx: 0.5, cy: 0.5), at: 1)
        #expect(!c.zoomKeys[0].isAutomatic && c.zoomKeys[0].travel == 0.4)
        c.setZoomKeyInstant(true, at: 1)
        #expect(!c.zoomKeys[1].isAutomatic && c.zoomKeys[1].travel == 0)
    }

    @Test func cuttingTrimmingAndSpeedKeepTheZoomOnThePicture() {
        var head = part(from: 3) {
            $0.zoomKeys = [ZoomKey(t: 4, zoom: 1), ZoomKey(t: 8, zoom: 1.8, cx: 0.3, cy: 0.6), ZoomKey(t: 12, zoom: 1)]
        }
        func same(_ c: Clip, _ original: Clip) {
            for t in stride(from: 0.0, through: c.duration, by: 0.25) {
                let source = c.timeMap.source(local: t)
                #expect(c.zoomWindow(at: t).matches(ZoomPath.window(of: original.zoomKeys, at: source)))
            }
        }
        let whole = head
        head.setSpeedCurve([0.5, 1, 3, 1, 0.5], base: 1)
        same(head, whole)
        let tail = head.split(at: head.duration * 0.55)
        same(head, whole)
        same(tail, whole)
        var trimmed = whole
        trimmed.trim(srcStart: 6, duration: 3)
        same(trimmed, whole)
        #expect(trimmed.visibleZoomKeys.count == 1)
        trimmed.setSpeed(2)
        same(trimmed, whole)
        #expect(close(trimmed.visibleZoomKeys[0].local, 1))
    }

    @Test func removingTheLastVisiblePointRemovesTheHiddenOnes() {
        var c = part(4, from: 5) { $0.zoomKeys = [ZoomKey(t: 1, zoom: 2), ZoomKey(t: 7, zoom: 1.5)] }
        c.removeZoomKey(at: 1)
        #expect(c.zoomKeys.isEmpty)
    }

    @Test func theZoomComesAfterCropStabilizationAndReframe() {
        let frame = CGSize(width: 1920, height: 1080)
        let c = part { c in
            c.cropL = 0.2
            c.stabilization = [StabKey(t: 0, dx: 0.02, dy: 0), StabKey(t: 10, dx: 0.02, dy: 0)]
            c.reframe = [ReframeKey(t: 0, cx: 0.7), ReframeKey(t: 10, cx: 0.7)]
            c.reframeOn = true
        }
        var zoomed = c
        zoomed.zoomKeys = [ZoomKey(t: 0, zoom: 2, cx: 0, cy: 1)]
        for vertical in [true, false] {
            let aspect = vertical ? 9.0 / 16.0 : 16.0 / 9.0
            let base = PictureWindow(of: c, vertical: vertical).rect(at: 4, frame: frame, outputAspect: aspect)
            let seen = PictureWindow(of: zoomed, vertical: vertical).rect(at: 4, frame: frame, outputAspect: aspect)
            // The lower left quarter of what was shown without zoom.
            #expect(close(seen.minX, base.minX) && close(seen.maxY, base.maxY))
            #expect(close(seen.width, base.width / 2) && close(seen.height, base.height / 2))
        }
    }

    @Test func partsWithoutZoomAreUntouched() throws {
        #expect(PictureWindow(of: part(), vertical: false).isWhole)
        var c = part { $0.zoomKeys = [ZoomKey(t: 0, zoom: 1), ZoomKey(t: 4, zoom: 1)] }
        #expect(PictureWindow(of: c, vertical: false).isWhole)
        // A photo keeps its own motion.
        c.zoomKeys = [ZoomKey(t: 0, zoom: 2)]
        c.isPhoto = true
        #expect(PictureWindow(of: c, vertical: false).isWhole)
        let old = try JSONDecoder().decode(Clip.self, from: Data(#"{"file": "a.mp4", "duration": 2, "srcDuration": 2, "dispW": 160, "dispH": 90}"#.utf8))
        #expect(old.zoomKeys.isEmpty)
        let bare = try JSONDecoder().decode(ZoomKey.self, from: Data(#"{"t": 3}"#.utf8))
        #expect(bare == ZoomKey(t: 3, zoom: 1))
    }

    @Test func pointsAreSavedAndNoticedByAnInterruptedExport() throws {
        let c = part { $0.zoomKeys = [ZoomKey(t: 1, zoom: 1.5, cx: 0.2, cy: 0.7, travel: 0.4, isAutomatic: true)] }
        #expect(try JSONDecoder().decode(Clip.self, from: JSONEncoder().encode(c)) == c)
        var p = Project(name: "P")
        p.clips = [c]
        var q = p
        q.clips[0].zoomKeys[0].zoom = 1.6
        let o = ExportOptions(quality: 480, fps: 24)
        #expect(ExportJob.fingerprint(project: p, style: StyleSettings(), options: o) != ExportJob.fingerprint(project: q, style: StyleSettings(), options: o))
        // The preview only gets new instructions, not a new composition.
        #expect(p.compositionSignature() == q.compositionSignature())
    }
}

@Suite("Zoom in the editor")
@MainActor
struct ZoomEditorTests {
    private func editor(_ clips: Clip...) -> Editor {
        let ed = Editor()
        ed.project = Project(name: "P")
        ed.project.clips = clips
        return ed
    }

    @Test func oneGestureIsOneStep() {
        let ed = editor(part())
        ed.pos = 2
        let original = ed.project.clips[0]
        for k in [1.1, 1.3, 1.5] {
            var c = original
            c.setZoom(ZoomWindow.whole.pinched(by: k, around: CGPoint(x: 0.5, y: 0.5)), at: 2)
            ed.showZoom(of: c, at: 0)
        }
        ed.finishZoom(from: original)
        #expect(ed.project.clips[0].zoomKeys.count == 1 && close(ed.project.clips[0].zoomKeys[0].zoom, 1.5))
        ed.undo()
        #expect(ed.project.clips[0] == original && !ed.canUndo)
        ed.redo()
        #expect(close(ed.project.clips[0].zoomKeys[0].zoom, 1.5))
    }

    @Test func aGestureThatChangesNothingIsNoStep() {
        let ed = editor(part())
        ed.finishZoom(from: ed.project.clips[0])
        ed.updateClip { $0.setZoom(.whole, at: 1) }
        ed.updateClip { $0.moveZoomKey(at: 0, to: 3) }
        #expect(!ed.canUndo)
    }

    @Test func aFreezeFrameKeepsTheZoomOfItsMoment() throws {
        let ed = editor(part { $0.zoomKeys = [ZoomKey(t: 0, zoom: 1), ZoomKey(t: 4, zoom: 2, cx: 0.25, cy: 0.25)] })
        let source = ed.project.clips[0]
        ed.insertFreeze(file: "still.jpg", size: CGSize(width: 1920, height: 1080), of: source.id, at: 2, seconds: 2)
        let still = try #require(ed.project.clips.first { $0.isPhoto })
        // Half way: three quarters of the picture, from its corner.
        #expect(close(still.cropL, 0) && close(still.cropR, 0.75) && close(still.cropT, 0) && close(still.cropB, 0.75))
        #expect(still.zoomKeys.isEmpty)
    }
}

@Suite("Zoom in the export", .serialized)
struct ZoomExportTests {
    /// Average color of the middle of the left and right edges of the frame at `t`.
    private func edges(_ p: Project, at t: Double) async throws -> (left: Double, right: Double) {
        var options = ExportOptions(quality: 480, fps: 24)
        options.subtitles = .none
        let url = try await Exporter.export(project: p, style: StyleSettings(), options: options) { _ in }
        defer { try? FileManager.default.removeItem(at: url) }
        let gen = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        gen.requestedTimeToleranceBefore = .zero
        gen.requestedTimeToleranceAfter = .zero
        let image = try await gen.image(at: CMTime(seconds: t, preferredTimescale: 600)).image
        let pixels = try #require(PixelColors(image))
        func blue(_ x: Double) -> Double { Double(pixels.color(at: CGPoint(x: x, y: 0.5), radius: 2) & 0xFF) }
        return (blue(0.05), blue(0.95))
    }

    @Test func theExportShowsTheChosenPlace() async throws {
        let video = try await TestMedia.makeVideo(seconds: 1, width: 240, height: 120, in: MediaStore.dir)
        defer { try? FileManager.default.removeItem(at: video) }
        var p = TestMedia.project(file: video.lastPathComponent, duration: 1, width: 240, height: 120)
        p.aspectIdx = 2
        let whole = try await edges(p, at: 0)
        // Twice as close to the right side: the blue there grows by one level per source pixel.
        p.clips[0].zoomKeys = [ZoomKey(t: 0, zoom: 2, cx: 1, cy: 0.5)]
        let right = try await edges(p, at: 0)
        #expect(abs((right.right - right.left) - (whole.right - whole.left) / 2) < 14)
        #expect(right.left - whole.left > 80)
        #expect(abs(right.right - whole.right) < 14)
    }
}
