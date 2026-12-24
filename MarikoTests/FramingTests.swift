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
            var steady = p
            steady.clips[0].cropL = 0.25
            steady.clips[0].cropR = 0.75
            steady.clips[0].stabilization = [StabKey(t: 0, dx: 0.06, dy: 0), StabKey(t: 1, dx: 0.06, dy: 0)]
            // The same place shown by a crop alone: zoom 1 / (1 - 2 * 0.12) + 0.01, middle moved by 0.06.
            let half = 0.25 / (1 / 0.76 + 0.01)
            var expected = p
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
