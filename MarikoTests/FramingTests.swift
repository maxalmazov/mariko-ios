import AVFoundation
import CoreGraphics
import Foundation
import Testing
@testable import Mariko

/// Stabilization and auto reframe are measured on the whole frame; these tests check that they stay right on
/// parts with a crop, and that a freeze frame shows what was visible at its moment.
@Suite("Framing of cropped parts", .serialized)
struct FramingExportTests {
    /// Blue of the first exported frame at `x` (0...1 of the output width), in the middle row. The blue of the
    /// test video grows by one level per source pixel from left to right, so it tells which column is shown.
    private func column(_ p: Project, at x: Double) async throws -> Double {
        var options = ExportOptions(quality: 480, fps: 24)
        options.subtitles = .none
        options.compression = 2
        let url = try await Exporter.export(project: p, style: StyleSettings(), options: options) { _ in }
        defer { try? FileManager.default.removeItem(at: url) }
        let gen = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        gen.requestedTimeToleranceBefore = .zero
        gen.requestedTimeToleranceAfter = .zero
        let img = try await gen.image(at: .zero).image
        let w = max(2, img.width / 60), h = max(2, img.height / 10)
        let ctx = try #require(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                         space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.interpolationQuality = .high
        let part = CGRect(x: Int(Double(img.width - w) * x), y: (img.height - h) / 2, width: w, height: h)
        ctx.draw(try #require(img.cropping(to: part)), in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return Double(try #require(ctx.data).assumingMemoryBound(to: UInt8.self)[2])
    }

    private func withProject(_ body: (Project) async throws -> Void) async throws {
        let video = try await TestMedia.makeVideo(seconds: 1, width: 240, height: 120, in: MediaStore.dir)
        defer { try? FileManager.default.removeItem(at: video) }
        try await body(TestMedia.project(file: video.lastPathComponent, duration: 1, width: 240, height: 120))
    }

    @Test func stabilizationOfACroppedPartMovesByTheMeasuredDistance() async throws {
        try await withProject { p in
            // The picture moved by 6 % of the whole frame. The visible half must move by the same distance.
            // A square format, so both videos have the same size and are compared at the same pixels.
            var steady = p
            steady.aspectIdx = 3
            steady.clips[0].cropL = 0.25
            steady.clips[0].cropR = 0.75
            steady.clips[0].stabilization = [StabKey(t: 0, dx: 0.06, dy: 0), StabKey(t: 1, dx: 0.06, dy: 0)]
            // The same place shown by a crop alone: zoom 1 / (1 - 2 * 0.12) + 0.01, middle moved by 0.06.
            let half = 0.25 / (1 / 0.76 + 0.01)
            var expected = p
            expected.aspectIdx = 3
            expected.clips[0].cropL = 0.44 - half
            expected.clips[0].cropR = 0.44 + half
            expected.clips[0].cropT = 0.5 - half * 2
            expected.clips[0].cropB = 0.5 + half * 2
            for x in [0.5, 0.95] {
                let shown = try await column(steady, at: x), right = try await column(expected, at: x)
                #expect(abs(shown - right) < 4, "at \(x): column \(shown), expected \(right)")
            }
        }
    }

    @Test func reframeOfACroppedPartShowsTheFace() async throws {
        try await withProject { p in
            // The right half of the frame with a face in its middle, at 0.75 of the whole frame.
            var follow = p
            follow.aspectIdx = 1
            follow.clips[0].cropL = 0.5
            follow.clips[0].reframe = [ReframeKey(t: 0, cx: 0.75), ReframeKey(t: 1, cx: 0.75)]
            follow.clips[0].reframeOn = true
            let shown = try await column(follow, at: 0.5)
            var still = follow
            still.clips[0].reframeOn = false
            let middle = try await column(still, at: 0.5)
            #expect(abs(shown - middle) < 6, "column \(shown), the face is at \(middle)")
        }
    }
}

@Suite("Freeze frame looks like its moment")
@MainActor
struct FreezeFrameTests {
    private func frozen(aspect: Int = 0, at local: Double = 2, _ change: (inout Clip) -> Void) throws -> (still: Clip, of: Clip) {
        let ed = Editor()
        ed.project = TestMedia.project(file: "a.mov", duration: 4, width: 1920, height: 1080)
        ed.project.aspectIdx = aspect
        change(&ed.project.clips[0])
        let source = ed.project.clips[0]
        ed.insertFreeze(file: "still.jpg", size: CGSize(width: 1920, height: 1080), of: source.id, at: local, seconds: 2)
        return (try #require(ed.project.clips.first { $0.isPhoto }), source)
    }

    @Test func keepsColorAndMask() throws {
        let r = try frozen { c in
            c.color.exposure = 0.7
            c.color.saturation = -0.3
            c.mask.kind = 2
            c.filter = 3
        }
        #expect(r.still.color == r.of.color)
        #expect(r.still.mask == r.of.mask)
        #expect(r.still.filter == 3)
    }

    @Test func keepsTheBackgroundOfAZoomedPart() throws {
        let r = try frozen { c in
            c.backdrop = Backdrop(kind: .blur, strength: 0.8)
            c.cropL = 0.2
            c.zoomKeys = [ZoomKey(t: 0, zoom: 1.5)]
        }
        #expect(r.still.backdrop == r.of.backdrop)
        // The picture is zoomed, its background is not.
        #expect(r.still.cropR - r.still.cropL < 0.6)
        let crop = try #require(r.still.stillCrop)
        #expect(zip(crop, [0.2, 0, 1, 1]).allSatisfy { abs($0 - $1) < 1e-6 }, "\(crop)")
        #expect(try frozen { $0.cropL = 0.2 }.still.stillCrop == nil)
    }

    @Test func keepsTheSteadiedPicture() throws {
        let r = try frozen { c in c.stabilization = [StabKey(t: 0, dx: 0.05, dy: 0), StabKey(t: 4, dx: 0.05, dy: 0)] }
        // Zoomed in, and moved against the shake.
        #expect(r.still.cropR - r.still.cropL < 0.92)
        #expect((r.still.cropL + r.still.cropR) / 2 < 0.46)
        #expect(r.still.keys.isEmpty && r.still.stabilization.isEmpty)
    }

    @Test func keepsTheFollowedFace() throws {
        let r = try frozen(aspect: 1) { c in
            c.reframe = [ReframeKey(t: 0, cx: 0.3), ReframeKey(t: 4, cx: 0.7)]
            c.reframeOn = true
        }
        // At 2 s the window is in the middle, 9:16 wide.
        #expect(abs((r.still.cropL + r.still.cropR) / 2 - 0.5) < 0.001)
        #expect(abs((r.still.cropR - r.still.cropL) - 0.3164) < 0.001)
        #expect(!r.still.reframeOn)
    }
}

@Suite("The visible part of the frame")
struct PictureWindowTests {
    private let full = CGSize(width: 1920, height: 1080)
    private let vertical = 9.0 / 16.0

    private func clip(_ change: (inout Clip) -> Void = { _ in }) -> Clip {
        var c = Clip(file: "a.mov", name: "A", duration: 4, srcStart: 0, srcDuration: 4, dispW: 1920, dispH: 1080, hasAudio: false)
        change(&c)
        return c
    }

    private func face(x: Double, y: Double = 0.45, size: Double = 0.1) -> CGRect {
        CGRect(x: x - size / 2, y: y - size / 2, width: size, height: size)
    }

    private func close(_ a: CGRect, _ b: CGRect, _ e: Double = 1e-9) -> Bool {
        abs(a.minX - b.minX) < e && abs(a.minY - b.minY) < e && abs(a.maxX - b.maxX) < e && abs(a.maxY - b.maxY) < e
    }

    @Test func anUntouchedPartShowsTheWholeFrame() {
        let w = PictureWindow(of: clip(), vertical: true)
        #expect(w.isWhole && !w.moves)
        #expect(close(w.rect(at: 1, frame: full, outputAspect: vertical), CGRect(x: 0, y: 0, width: 1, height: 1)))
    }

    @Test func theShakeIsCorrectedByTheSameDistanceWithAnyCrop() {
        let shaky = [StabKey(t: 0, dx: 0.02, dy: -0.01), StabKey(t: 4, dx: 0.02, dy: -0.01)]
        for crop in [(0.0, 0.0, 1.0, 1.0), (0.25, 0.0, 0.75, 1.0), (0.5, 0.4, 1.0, 1.0)] {
            // The crop is set after the analysis: the keys stay as measured.
            let c = clip { c in
                c.stabilization = shaky
                (c.cropL, c.cropT, c.cropR, c.cropB) = crop
            }
            let seen = PictureWindow(of: c, vertical: false).rect(at: 1, frame: full, outputAspect: 16.0 / 9.0)
            #expect(abs(seen.midX - ((crop.0 + crop.2) / 2 - 0.02)) < 1e-9)
            #expect(abs(seen.midY - ((crop.1 + crop.3) / 2 + 0.01)) < 1e-9)
            #expect(seen.minX >= crop.0 - 1e-9 && seen.maxX <= crop.2 + 1e-9)
            #expect(seen.minY >= crop.1 - 1e-9 && seen.maxY <= crop.3 + 1e-9)
        }
    }

    @Test func correctionsAreNeverCutOff() {
        // From tiny to far beyond the largest zoom: the edge never shows.
        for shift in stride(from: 0.0, through: 0.4, by: 0.01) {
            let keys = (0..<40).map { StabKey(t: Double($0) / 10, dx: $0 == 20 ? shift : 0.01, dy: 0) }
            let p = Stabilizer.path(for: keys)
            #expect(p.zoom <= Stabilizer.maxZoom)
            #expect(p.keys.allSatisfy { abs($0.dx) <= Stabilizer.room(at: p.zoom) + 1e-9 })
        }
    }

    @Test func aJerkWeakensTheCorrectionOnlyAroundIt() {
        let keys = (0..<60).map { StabKey(t: Double($0) / 10, dx: $0 == 30 ? 0.4 : 0.05, dy: 0) }
        let p = Stabilizer.path(for: keys)
        #expect(p.keys[10].dx == 0.05 && p.keys[50].dx == 0.05)
        #expect(p.keys[30].dx < 0.4)
        // The strength changes gradually on the way to the jerk.
        for i in 11..<30 {
            #expect(abs(p.keys[i].dx - p.keys[i - 1].dx) < 0.05 * 0.2)
            #expect(p.keys[i].dx <= p.keys[i - 1].dx + 1e-12)
        }
    }

    @Test func nothingJumpsAtTheLargestZoom() {
        let limit = Stabilizer.room(at: Stabilizer.maxZoom)
        func path(_ m: Double) -> SteadyPath { Stabilizer.path(for: [StabKey(t: 0, dx: m, dy: 0), StabKey(t: 1, dx: 0.03, dy: 0)]) }
        let below = path(limit - 1e-6), above = path(limit + 1e-6)
        #expect(abs(below.zoom - above.zoom) < 1e-4)
        #expect(abs(below.keys[0].dx - above.keys[0].dx) < 1e-4)
        #expect(abs(below.keys[1].dx - above.keys[1].dx) < 1e-4)
    }

    @Test func aFaceIsFollowedInsideTheCrop() {
        let c = clip { c in
            c.faces = stride(from: 0.0, through: 4, by: 0.5).map { FaceSample(t: $0, faces: [face(x: 0.8)]) }
            c.reframe = [ReframeKey(t: 0, cx: 0.8), ReframeKey(t: 4, cx: 0.8)]
            c.reframeOn = true
            (c.cropL, c.cropT, c.cropR, c.cropB) = (0.5, 0, 1, 1)
        }
        let seen = PictureWindow(of: c, vertical: true).rect(at: 2, frame: full, outputAspect: vertical)
        #expect(abs(seen.midX - 0.8) < 1e-6)
        // Another crop later: no new analysis, the face is still in the middle.
        var other = c
        (other.cropL, other.cropT, other.cropR, other.cropB) = (0.3, 0.2, 1, 0.9)
        let moved = PictureWindow(of: other, vertical: true).rect(at: 2, frame: full, outputAspect: vertical)
        #expect(abs(moved.midX - 0.8) < 1e-6)
        #expect(moved.minY >= 0.2 - 1e-9 && moved.maxY <= 0.9 + 1e-9)
    }

    @Test func aFaceOutsideTheCropIsNotFollowed() {
        let samples = [FaceSample(t: 0, faces: [face(x: 0.2, size: 0.4), face(x: 0.8)])]
        let inside = Reframe.samples(samples, inside: CGRect(x: 0.5, y: 0, width: 0.5, height: 1))
        #expect(inside[0].faces.count == 1)
        #expect(abs(inside[0].faces[0].midX - 0.6) < 1e-9)
    }

    @Test func savedPathsWithoutFacesStillWork() {
        let old = clip { c in
            c.reframe = [ReframeKey(t: 0, cx: 0.3), ReframeKey(t: 4, cx: 0.7)]
            c.reframeOn = true
        }
        // Without a crop exactly as saved.
        #expect(old.facePath == old.reframe)
        var cropped = old
        cropped.cropL = 0.2
        let seen = PictureWindow(of: cropped, vertical: true).rect(at: 4, frame: full, outputAspect: vertical)
        #expect(abs(seen.midX - 0.7) < 1e-9)
        // No faces were found: the middle of what is shown.
        cropped.reframe = [ReframeKey(t: 0, cx: 0.5), ReframeKey(t: 4, cx: 0.5)]
        let middle = PictureWindow(of: cropped, vertical: true).rect(at: 1, frame: full, outputAspect: vertical)
        #expect(abs(middle.midX - 0.6) < 1e-9)
    }

    @Test func withoutACropTheFacesGiveTheSavedPath() {
        let samples = stride(from: 0.0, through: 6, by: 1.0 / 3).map { t in FaceSample(t: t, faces: [face(x: t < 2 ? 0.3 : 0.7)]) }
        let c = clip { $0.faces = samples }
        #expect(c.facePath == Reframe.path(samples, sourceAspect: 16.0 / 9.0, outputAspect: vertical))
    }

    @Test func theWindowIsUsedOnlyWhereTheOutputIsVertical() {
        let c = clip { c in
            c.reframe = [ReframeKey(t: 0, cx: 0.7)]
            c.reframeOn = true
        }
        #expect(PictureWindow(of: c, vertical: false).isWhole)
        #expect(PictureWindow(of: c, vertical: true).moves)
    }

    @Test func splitPartsShowTheSameMoments() {
        var head = clip { c in
            c.stabilization = (0...40).map { StabKey(t: Double($0) / 10, dx: 0.03 * sin(Double($0)), dy: 0) }
            c.cropL = 0.1
        }
        let whole = PictureWindow(of: head, vertical: false)
        let tail = head.split(at: 1.5)
        let part = PictureWindow(of: tail, vertical: false)
        for t in stride(from: 0.0, through: 2.4, by: 0.3) {
            #expect(close(part.rect(at: t, frame: full, outputAspect: 1), whole.rect(at: 1.5 + t, frame: full, outputAspect: 1), 1e-6))
        }
    }

    @Test func facesAreSavedAndOldProjectsHaveNone() throws {
        let c = clip { $0.faces = [FaceSample(t: 0.5, faces: [face(x: 0.4)])] }
        #expect(try JSONDecoder().decode(Clip.self, from: JSONEncoder().encode(c)) == c)
        let old = try JSONDecoder().decode(Clip.self, from: Data(#"{"file": "a.mp4", "duration": 2, "srcDuration": 2, "dispW": 160, "dispH": 90}"#.utf8))
        #expect(old.faces.isEmpty)
    }
}
