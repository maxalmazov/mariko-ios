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

    @Test func automaticPointsAreOneStepAndTheSecondRunAddsNone() async throws {
        let ed = editor(part(12) { c in
            c.hasAudio = false
            c.faces = stride(from: 0.0, through: 12, by: 0.3).map { FaceSample(t: $0, faces: [CGRect(x: 0.5, y: 0.3, width: 0.2, height: 0.3)]) }
            c.cues = [0.0, 3, 6, 9].map { Cue(start: $0, end: $0 + 2, text: "aa bb", wordStarts: [$0, $0 + 0.3]) }
        })
        let before = ed.project.clips[0]
        ed.pos = 1
        #expect(ed.hasSubtitles(for: .part) && ed.hasSubtitles(for: .video))
        ed.autoZoom(AutoZoom.Settings(strength: 1.3, isSmooth: false, spacing: 1.5), scope: .video)
        #expect(await eventually { ed.work == nil && !ed.project.clips[0].zoomKeys.isEmpty })
        let keys = ed.project.clips[0].zoomKeys
        #expect(keys.map(\.t) == [0, 3, 6, 9] && keys.map(\.isCloser) == [false, true, false, true])
        // Around the face, its middle is at (0.6, 0.45).
        #expect(close(keys[1].cx, 0.6) && close(keys[1].cy, 0.45))
        ed.autoZoom(AutoZoom.Settings(strength: 1.3, isSmooth: false, spacing: 1.5), scope: .video)
        #expect(await eventually { ed.work == nil })
        ed.undo()
        #expect(ed.project.clips[0] == before && !ed.canUndo)
    }

    @Test func withoutSubtitlesNothingIsZoomed() {
        let ed = editor(part())
        #expect(!ed.hasSubtitles(for: .part) && !ed.hasSubtitles(for: .video))
        ed.autoZoom(AutoZoom.Settings(), scope: .video)
        #expect(ed.work == nil && !ed.canUndo)
    }
}

/// Answers from a script instead of Vision.
private struct ScriptedFaces: FaceDetecting {
    let rects: [CGRect]
    func faces(in image: CGImage) throws -> [CGRect] { rects }
}

@Suite("Auto zoom")
struct AutoZoomTests {
    private struct Cases: Decodable {
        struct Part: Decodable { let duration: Double, photo: Bool?, manual: [[Double]]? }
        struct Line: Decodable { let start: Double, end: Double, text: String, words: [Double] }
        struct Expected: Decodable {
            let entry: Bool?
            let changes: [AutoZoom.Change]

            private enum Keys: CodingKey { case entry, changes }

            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: Keys.self)
                entry = try c.decodeIfPresent(Bool.self, forKey: .entry)
                var list = try c.nestedUnkeyedContainer(forKey: .changes)
                var out: [AutoZoom.Change] = []
                while !list.isAtEnd {
                    var item = try list.nestedUnkeyedContainer()
                    out.append(AutoZoom.Change(start: try item.decode(Double.self), end: try item.decode(Double.self), isCloser: try item.decode(Bool.self)))
                }
                changes = out
            }
        }
        struct Plan: Decodable { let name: String, smooth: Bool, spacing: Double, parts: [Part], lines: [Line], expect: [Expected] }
        let plan: [Plan]
    }

    private final class Anchor {}

    private func cases() throws -> [Cases.Plan] {
        let url = try #require(Bundle(for: Anchor.self).url(forResource: "zoom", withExtension: "json"))
        return try JSONDecoder().decode(Cases.self, from: Data(contentsOf: url)).plan
    }

    private func clips(_ c: Cases.Plan) -> [Clip] {
        c.parts.map { p in
            part(p.duration, from: 20) { clip in
                clip.isPhoto = p.photo ?? false
                clip.zoomKeys = (p.manual ?? []).map { ZoomKey(t: 20 + $0[0], zoom: $0[1]) }
            }
        }
    }

    private func cues(_ c: Cases.Plan) -> [Cue] { c.lines.map { Cue(start: $0.start, end: $0.end, text: $0.text, wordStarts: $0.words) } }

    @Test func sharedCases() throws {
        for c in try cases() {
            let plans = AutoZoom.plan(clips: clips(c), cues: cues(c), settings: AutoZoom.Settings(isSmooth: c.smooth, spacing: c.spacing))
            #expect(plans.count == c.expect.count)
            for (got, want) in zip(plans, c.expect) {
                #expect(got.entry == want.entry, "\(c.name)")
                #expect(got.changes.count == want.changes.count, "\(c.name)")
                for (a, b) in zip(got.changes, want.changes) {
                    #expect(close(a.start, b.start) && close(a.end, b.end) && a.isCloser == b.isCloser, "\(c.name): \(a)")
                }
            }
        }
    }

    /// Speech with uneven lines and pauses, always the same.
    private func speech(_ seconds: Double, seed: UInt64) -> [Cue] {
        var state = seed
        func random() -> Double {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Double(state >> 33) / Double(UInt32.max >> 1)
        }
        var out: [Cue] = [], t = random()
        while t < seconds - 1 {
            var starts: [Double] = [], words: [String] = []
            let start = t
            for _ in 0..<(1 + Int(random() * 7)) {
                let word = String(repeating: "a", count: 2 + Int(random() * 9))
                starts.append(t)
                words.append(word)
                t += SmartCut.estimatedDuration(ofWord: word) + (random() < 0.2 ? random() : 0)
            }
            out.append(Cue(start: start, end: t, text: words.joined(separator: " "), wordStarts: starts))
            t += random() < 0.4 ? random() * 1.5 : 0
        }
        return out
    }

    @Test(arguments: [1.5, 4.0, 7.0], [true, false])
    func changesAreSpacedAndNeverInsideAWord(spacing: Double, smooth: Bool) {
        for seed in 1...20 as ClosedRange<UInt64> {
            let cues = speech(60, seed: seed), words = AutoZoom.words(in: cues)
            let parts = [part(13), part(9), part(38)]
            let plans = AutoZoom.plan(clips: parts, cues: cues, settings: AutoZoom.Settings(isSmooth: smooth, spacing: spacing))
            var all: [(start: Double, end: Double)] = []
            var begin = 0.0, state = false
            for (clip, plan) in zip(parts, plans) {
                if (plan.entry ?? false) != state { all.append((begin, begin)) }
                state = plan.changes.last?.isCloser ?? (plan.entry ?? false)
                all += plan.changes.map { (begin + $0.start, begin + $0.end) }
                begin += clip.duration
            }
            for (a, b) in zip(all, all.dropFirst()) { #expect(b.start - a.end >= spacing - 1e-6) }
            for c in all { #expect(!words.contains { c.start > $0.start + 1e-6 && c.start < $0.end - 1e-6 }, "change at \(c.start)") }
            #expect(all.allSatisfy { $0.start >= spacing - 1e-6 && 60 - $0.end >= 1.5 - 1e-6 })
            if spacing == 1.5 { #expect(!all.isEmpty) }
        }
    }

    @Test func aRepeatedRunReplacesOnlyAutomaticPoints() {
        let cues = [0.0, 3, 6, 9, 12].map { Cue(start: $0, end: $0 + 2, text: "aa bb", wordStarts: [$0, $0 + 0.3]) }
        let byHand = ZoomKey(t: 1, zoom: 1.7, cx: 0.2, cy: 0.2)
        var c = part(16) { $0.zoomKeys = [byHand, ZoomKey(t: 5, zoom: 1.1, isAutomatic: true)] }
        for strength in [1.2, 1.3] {
            let settings = AutoZoom.Settings(strength: strength, isSmooth: true, spacing: 1.5)
            let plan = AutoZoom.plan(clips: [c], cues: cues, settings: settings)[0]
            c.zoomKeys = AutoZoom.keys(for: plan, in: c, settings: settings) { _ in AutoZoom.defaultCenter }
            #expect(c.zoomKeys.first == byHand)
            #expect(c.zoomKeys.dropFirst().allSatisfy { $0.isAutomatic && (!$0.isCloser || close($0.zoom, strength)) })
            #expect(zip(c.zoomKeys.dropFirst().map(\.t), [3.0, 6, 9, 12]).allSatisfy { close($0, $1) } && c.zoomKeys.count == 5)
        }
    }

    @Test func pointsFollowTheSpeedOfThePart() {
        var c = part(12, from: 2)
        c.setSpeed(2)
        let settings = AutoZoom.Settings(isSmooth: true, spacing: 1.5)
        let plan = AutoZoom.PartPlan(entry: false, changes: [AutoZoom.Change(start: 2.6, end: 3, isCloser: true)])
        let keys = AutoZoom.keys(for: plan, in: c, settings: settings) { _ in CGPoint(x: 0, y: 0) }
        #expect(keys.count == 2 && close(keys[1].t, 8) && close(keys[1].travel ?? 0, 0.8))
        // The stored middle is the shown one: as close to the corner as the edges allow.
        #expect(close(keys[1].cx, 0.5 / 1.2) && close(keys[1].cy, 0.5 / 1.2))
    }

    @Test func aFaceIsPlacedInTheShownPicture() throws {
        let face = CGRect(x: 0.7, y: 0.4, width: 0.1, height: 0.2)
        let samples = [FaceSample(t: 1, faces: [face])]
        let plain = try #require(AutoZoom.faceCenter(in: samples, of: part(), at: 1, outputAspect: 16.0 / 9.0))
        #expect(close(plain.x, 0.75) && close(plain.y, 0.5))
        let cropped = part { $0.cropL = 0.5 }
        let inside = try #require(AutoZoom.faceCenter(in: samples, of: cropped, at: 1, outputAspect: 1))
        #expect(close(inside.x, 0.5))
        #expect(AutoZoom.faceCenter(in: samples, of: part { $0.cropR = 0.5 }, at: 1, outputAspect: 1) == nil)
        #expect(AutoZoom.faceCenter(in: [], of: part(), at: 1, outputAspect: 1) == nil)
    }

    @Test func facesAreLookedForInTheFile() async throws {
        let video = try await TestMedia.makeVideo(seconds: 6, width: 160, height: 90, in: MediaStore.dir)
        defer { try? FileManager.default.removeItem(at: video) }
        var c = Clip(file: video.lastPathComponent, name: "A", duration: 6, srcStart: 0, srcDuration: 6, dispW: 160, dispH: 90, hasAudio: false)
        c.cues = []
        let cues = [0.0, 3].map { Cue(start: $0, end: $0 + 1, text: "aa bb", wordStarts: [$0, $0 + 0.3]) }
        let settings = AutoZoom.Settings(strength: 1.2, isSmooth: false, spacing: 1.5)
        let found = try await AutoZoom.run(clips: [c], cues: cues, settings: settings, outputAspect: 16.0 / 9.0,
                                           detector: ScriptedFaces(rects: [CGRect(x: 0.45, y: 0.5, width: 0.2, height: 0.1)])) { _ in }
        #expect(found[0].count == 2 && close(found[0][1].cx, 0.55) && close(found[0][1].cy, 0.55))
        // No face: slightly above the middle.
        let none = try await AutoZoom.run(clips: [c], cues: cues, settings: settings, outputAspect: 16.0 / 9.0,
                                          detector: ScriptedFaces(rects: [])) { _ in }
        #expect(close(none[0][1].cx, 0.5) && close(none[0][1].cy, 0.45))
        let task = Task {
            while !Task.isCancelled { await Task.yield() }
            return try await AutoZoom.run(clips: [c], cues: cues, settings: settings, outputAspect: 1, detector: ScriptedFaces(rects: [])) { _ in }
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { _ = try await task.value }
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
        // The same place shown by a crop: twice as close to the right side.
        var cropped = p
        (cropped.clips[0].cropL, cropped.clips[0].cropT, cropped.clips[0].cropB) = (0.5, 0.25, 0.75)
        let expected = try await edges(cropped, at: 0)
        p.clips[0].zoomKeys = [ZoomKey(t: 0, zoom: 2, cx: 1, cy: 0.5)]
        let right = try await edges(p, at: 0)
        #expect(abs(right.left - expected.left) < 4 && abs(right.right - expected.right) < 4)
        // The blue of the test video grows from left to right.
        #expect(right.left - whole.left > 80)
        #expect(abs(right.right - whole.right) < 14)
    }
}
