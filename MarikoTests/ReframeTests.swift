import AVFoundation
import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import Mariko

private func face(x: Double, size: Double = 0.2, y: Double = 0.4) -> CGRect {
    CGRect(x: x - size / 2, y: y - size / 2, width: size, height: size)
}

private func samples(_ seconds: Double, rate: Double = 3, _ faces: (Double) -> [CGRect]) -> [FaceSample] {
    stride(from: 0.0, through: seconds, by: 1 / rate).map { FaceSample(t: $0, faces: faces($0)) }
}

/// Answers from a script instead of Vision.
private struct ScriptedDetector: FaceDetecting {
    let rects: [CGRect]
    func faces(in image: CGImage) throws -> [CGRect] { rects }
}

private let landscape = 16.0 / 9.0
private let vertical = 9.0 / 16.0

@Suite("Auto reframe path")
struct ReframePathTests {
    private var w: Double { Reframe.windowWidth(sourceAspect: landscape, outputAspect: vertical) }

    @Test func windowWidthIsTheVerticalSlice() {
        #expect(abs(w - 0.3164) < 0.001)
        #expect(Reframe.windowWidth(sourceAspect: 0.5, outputAspect: vertical) == 1)
    }

    @Test func stillFaceGivesAStillFrame() {
        let keys = Reframe.path(samples(5) { _ in [face(x: 0.7)] }, sourceAspect: landscape, outputAspect: vertical)
        #expect(keys.allSatisfy { abs($0.cx - 0.7) < 0.001 })
    }

    @Test func noFacesKeepTheMiddle() {
        let keys = Reframe.path(samples(3) { _ in [] }, sourceAspect: landscape, outputAspect: vertical)
        #expect(keys.allSatisfy { $0.cx == 0.5 })
    }

    @Test func windowNeverLeavesTheFrame() {
        let keys = Reframe.path(samples(3) { _ in [face(x: 0.02)] }, sourceAspect: landscape, outputAspect: vertical)
        #expect(keys.allSatisfy { $0.cx >= w / 2 - 0.0001 && $0.cx <= 1 - w / 2 + 0.0001 })
    }

    @Test func smallMovesInsideTheDeadZoneAreIgnored() {
        let keys = Reframe.path(samples(4) { t in [face(x: 0.5 + 0.02 * sin(t * 7))] }, sourceAspect: landscape, outputAspect: vertical)
        let spread = (keys.map(\.cx).max() ?? 0) - (keys.map(\.cx).min() ?? 0)
        #expect(spread < 0.025)
    }

    @Test func followsAMovingFaceSmoothly() {
        let s = Reframe.Settings()
        let keys = Reframe.path(samples(8) { t in [face(x: t < 2 ? 0.25 : 0.75)] }, sourceAspect: landscape, outputAspect: vertical, settings: s)
        #expect(abs(keys.last!.cx - 0.75) < 0.02)
        // Speed limit between samples.
        for (a, b) in zip(keys, keys.dropFirst()) {
            #expect(abs(b.cx - a.cx) <= s.maxSpeed * (b.t - a.t) + 1e-9)
        }
    }

    @Test func doesNotJumpBetweenTwoSimilarFaces() {
        // Two faces of about the same size; which one Vision lists first changes every sample.
        let keys = Reframe.path(samples(6) { t in
            let a = face(x: 0.25, size: 0.2), b = face(x: 0.75, size: 0.21)
            return Int(t * 3) % 2 == 0 ? [a, b] : [b, a]
        }, sourceAspect: landscape, outputAspect: vertical)
        let spread = (keys.map(\.cx).max() ?? 0) - (keys.map(\.cx).min() ?? 0)
        #expect(spread < 0.01)
    }

    @Test func switchesToAMuchMoreProminentFaceOnlyAfterAWhile() {
        let s = Reframe.Settings()
        // A small face on the left; from 2 s a big one appears on the right.
        let input = samples(6) { t in t < 2 ? [face(x: 0.25, size: 0.12)] : [face(x: 0.25, size: 0.12), face(x: 0.7, size: 0.35)] }
        let keys = Reframe.path(input, sourceAspect: landscape, outputAspect: vertical, settings: s)
        let justAfter = keys.first { $0.t >= 2.2 }!
        #expect(abs(justAfter.cx - 0.25) < 0.02)
        #expect(keys.last!.cx > 0.6)
    }

    @Test func centerInterpolatesAndAddsTheManualShift() {
        let keys = [ReframeKey(t: 0, cx: 0.3), ReframeKey(t: 2, cx: 0.7)]
        #expect(abs(Reframe.center(keys, at: 1, offset: 0, width: 0.3) - 0.5) < 1e-9)
        #expect(abs(Reframe.center(keys, at: 1, offset: 0.1, width: 0.3) - 0.6) < 1e-9)
        #expect(abs(Reframe.center(keys, at: 5, offset: 0.5, width: 0.3) - 0.85) < 1e-9)
        #expect(Reframe.center([], at: 1, offset: 0, width: 0.3) == 0.5)
    }

    @Test func oldClipsHaveNoReframe() throws {
        let c = try JSONDecoder().decode(Clip.self, from: Data(#"{"file": "a.mp4", "duration": 2, "srcDuration": 2, "dispW": 160, "dispH": 90}"#.utf8))
        #expect(c.reframe.isEmpty && !c.reframeOn && c.reframeOffset == 0)
    }
}

@Suite("Auto reframe analysis and export", .serialized)
struct ReframeMediaTests {
    @Test func analysisSamplesTheRangeAndReportsProgress() async throws {
        let video = try await TestMedia.makeVideo(seconds: 2, width: 240, height: 120)
        defer { try? FileManager.default.removeItem(at: video) }
        let fractions = Fractions()
        let result = try await Reframe.analyze(url: video, start: 0.5, duration: 1, rate: 4,
                                               detector: ScriptedDetector(rects: [face(x: 0.6)])) { fractions.add($0) }
        #expect(result.count == 4)
        #expect(result.first?.t == 0.5)
        #expect(result.allSatisfy { $0.faces.count == 1 })
        #expect(fractions.values.last == 1)
    }

    @Test func analysisStopsWhenCancelled() async throws {
        let video = try await TestMedia.makeVideo(seconds: 2, width: 240, height: 120)
        defer { try? FileManager.default.removeItem(at: video) }
        let task = Task {
            try await Reframe.analyze(url: video, start: 0, duration: 2, rate: 30, detector: ScriptedDetector(rects: [])) { _ in }
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { _ = try await task.value }
    }

    @Test func realDetectorFindsNothingInAGradient() async throws {
        let video = try await TestMedia.makeVideo(seconds: 1, width: 240, height: 120)
        defer { try? FileManager.default.removeItem(at: video) }
        let result = try await Reframe.analyze(url: video, start: 0, duration: 1, rate: 2) { _ in }
        #expect(result.allSatisfy { $0.faces.isEmpty })
    }

    /// Blue of the middle pixel of the first exported frame. The test video's blue grows from left to right.
    private func middleBlue(cx: Double, on: Bool, aspectIdx: Int) async throws -> Double {
        let video = try await TestMedia.makeVideo(seconds: 1, width: 240, height: 120, in: MediaStore.dir)
        defer { try? FileManager.default.removeItem(at: video) }
        var p = TestMedia.project(file: video.lastPathComponent, duration: 1, width: 240, height: 120)
        p.aspectIdx = aspectIdx
        p.clips[0].reframe = [ReframeKey(t: 0, cx: cx), ReframeKey(t: 1, cx: cx)]
        p.clips[0].reframeOn = on
        var options = ExportOptions(quality: 480, fps: 24)
        options.subtitles = .none
        let url = try await Exporter.export(project: p, style: StyleSettings(), options: options) { _ in }
        defer { try? FileManager.default.removeItem(at: url) }
        let gen = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        gen.requestedTimeToleranceBefore = .zero
        gen.requestedTimeToleranceAfter = .zero
        let img = try await gen.image(at: .zero).image
        let ctx = try #require(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                         space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.draw(try #require(img.cropping(to: CGRect(x: img.width / 2 - 1, y: img.height / 2 - 1, width: 2, height: 2))),
                 in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return Double(try #require(ctx.data).assumingMemoryBound(to: UInt8.self)[2]) / 255
    }

    @Test func exportShowsTheWindowThePathChose() async throws {
        let left = try await middleBlue(cx: 0.2, on: true, aspectIdx: 1)
        let right = try await middleBlue(cx: 0.8, on: true, aspectIdx: 1)
        #expect(right - left > 0.3)
        // Turned off: the whole frame is fitted, its middle is the source middle.
        let off = try await middleBlue(cx: 0.8, on: false, aspectIdx: 1)
        #expect(abs(off - 0.47) < 0.15)
    }

    @Test func pathIsIgnoredOutsideVerticalFormats() async throws {
        let wide = try await middleBlue(cx: 0.9, on: true, aspectIdx: 2)
        #expect(abs(wide - 0.47) < 0.15)
    }
}

private final class Fractions: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [Double] = []
    func add(_ v: Double) { lock.withLock { list.append(v) } }
    var values: [Double] { lock.withLock { list } }
}
