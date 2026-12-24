import AVFoundation
import CoreImage
import Foundation
import Testing
@testable import Mariko

/// Red, green, blue, alpha (0...1) at (x, y) of a Core Image picture (origin bottom-left).
private func rgba(_ image: CIImage, _ x: CGFloat, _ y: CGFloat) -> (Double, Double, Double, Double) {
    var p = [UInt8](repeating: 0, count: 4)
    CIContext().render(image, toBitmap: &p, rowBytes: 4, bounds: CGRect(x: x, y: y, width: 1, height: 1),
                       format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
    return (Double(p[0]) / 255, Double(p[1]) / 255, Double(p[2]) / 255, Double(p[3]) / 255)
}

private func solid(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, size: CGFloat = 100) -> CIImage {
    CIImage(color: CIColor(red: r, green: g, blue: b)).cropped(to: CGRect(x: 0, y: 0, width: size, height: size))
}

@Suite("Color correction")
struct ColorAdjustTests {
    @Test func neutralChangesNothing() {
        let img = solid(0.3, 0.4, 0.5)
        #expect(ColorAdjust().isNeutral)
        #expect(ColorAdjust().apply(to: img) === img)
    }

    @Test func exposureBrightensAndSaturationRemovesColor() {
        let img = solid(0.25, 0.25, 0.25)
        var c = ColorAdjust()
        c.exposure = 1
        #expect(rgba(c.apply(to: img), 50, 50).0 > rgba(img, 50, 50).0 + 0.1)
        var grey = ColorAdjust()
        grey.saturation = -1
        let out = rgba(grey.apply(to: solid(0.9, 0.1, 0.1)), 50, 50)
        #expect(abs(out.0 - out.1) < 0.05 && abs(out.1 - out.2) < 0.05)
    }

    @Test func warmerMeansMoreRedThanBlue() {
        var c = ColorAdjust()
        c.temperature = 1
        let out = rgba(c.apply(to: solid(0.5, 0.5, 0.5)), 50, 50)
        #expect(out.0 > out.2)
    }

    @Test func extentIsKept() {
        var c = ColorAdjust()
        c.highlights = 0.8
        c.shadows = 0.5
        #expect(c.apply(to: solid(0.5, 0.5, 0.5)).extent == CGRect(x: 0, y: 0, width: 100, height: 100))
    }
}

@Suite("Chroma key")
struct ChromaKeyTests {
    @Test func greenGoesAndOtherColorsStay() {
        var k = ChromaKey()
        k.on = true
        #expect(k.alpha(r: 0, g: 1, b: 0) == 0)
        #expect(k.alpha(r: 0.2, g: 0.8, b: 0.25) == 0)
        #expect(k.alpha(r: 1, g: 0, b: 0) == 1)
        #expect(k.alpha(r: 0.5, g: 0.5, b: 0.5) == 1) // grey
        #expect(k.alpha(r: 0.02, g: 0.05, b: 0.02) == 1) // nearly black
        // The edge is soft: between the tolerance and tolerance + softness.
        let mid = k.alpha(r: 0.55, g: 0.9, b: 0.1)
        #expect(mid >= 0 && mid <= 1)
    }

    @Test func blueKeyRemovesBlue() {
        var k = ChromaKey()
        k.on = true
        k.hue = 230
        #expect(k.alpha(r: 0.1, g: 0.3, b: 1) == 0)
        #expect(k.alpha(r: 0, g: 1, b: 0) == 1)
    }

    @Test func appliedKeyMakesGreenTransparent() {
        var k = ChromaKey()
        k.on = true
        #expect(k.cube().count == ChromaKey.cubeSize * ChromaKey.cubeSize * ChromaKey.cubeSize * 4 * 4)
        #expect(rgba(k.apply(to: solid(0, 1, 0)), 50, 50).3 < 0.05)
        #expect(rgba(k.apply(to: solid(1, 0.2, 0.2)), 50, 50).3 > 0.95)
        k.on = false
        #expect(rgba(k.apply(to: solid(0, 1, 0)), 50, 50).3 > 0.99)
    }
}

@Suite("Masks")
struct MaskTests {
    @Test func ellipseKeepsTheMiddle() {
        var m = VideoMask()
        m.kind = 2
        m.w = 0.5
        m.h = 0.5
        m.feather = 0
        let out = m.apply(to: solid(1, 1, 1, size: 200))
        #expect(rgba(out, 100, 100).3 > 0.95)
        #expect(rgba(out, 5, 5).3 < 0.05)
        #expect(out.extent == CGRect(x: 0, y: 0, width: 200, height: 200))
        m.invert = true
        let inv = m.apply(to: solid(1, 1, 1, size: 200))
        #expect(rgba(inv, 100, 100).3 < 0.05)
        #expect(rgba(inv, 5, 5).3 > 0.95)
    }

    @Test func rectangleFollowsPosition() {
        var m = VideoMask()
        m.kind = 1
        m.cx = 0.25
        m.cy = 0.25 // upper left (y down)
        m.w = 0.3
        m.h = 0.3
        m.feather = 0
        let out = m.apply(to: solid(1, 1, 1, size: 200))
        #expect(rgba(out, 50, 150).3 > 0.95) // Core Image y is up: upper left is (50, 150)
        #expect(rgba(out, 150, 50).3 < 0.05)
    }

    @Test func linearMaskKeepsOneSide() {
        var m = VideoMask()
        m.kind = 3
        m.feather = 0.05
        let out = m.apply(to: solid(1, 1, 1, size: 200))
        #expect(rgba(out, 100, 180).3 > 0.95) // above the middle line
        #expect(rgba(out, 100, 20).3 < 0.05)
    }

    @Test func noMaskChangesNothing() {
        let img = solid(1, 0, 0)
        #expect(VideoMask().apply(to: img) === img)
    }
}

/// Reports the same shift for every pair of frames.
private struct SteadyDrift: FrameRegistering {
    let dx: CGFloat
    func shift(from previous: CGImage, to next: CGImage) throws -> CGPoint { CGPoint(x: dx, y: 0) }
}

@Suite("Stabilization")
struct StabilizationTests {
    @Test func correctionsCancelTheJitter() {
        let times = (0..<40).map { Double($0) / Stabilizer.rate }
        // A slow pan with a back-and-forth shake on top.
        let path = times.indices.map { i in CGPoint(x: Double(i) * 0.002 + (i % 2 == 0 ? 0.01 : -0.01), y: 0) }
        let keys = Stabilizer.corrections(times: times, path: path)
        // Shaken path + correction is close to the smooth pan in the middle.
        for i in 10..<30 {
            let steady = Double(path[i].x) + keys[i].dx
            #expect(abs(steady - Double(i) * 0.002) < 0.004)
        }
        let half = Stabilizer.corrections(times: times, path: path, strength: 0.5)
        #expect(abs(half[15].dx - keys[15].dx / 2) < 1e-9)
    }

    @Test func zoomCoversTheLargestShiftButIsLimited() {
        #expect(Stabilizer.zoom(for: []) == 1.01)
        // A picture zoomed z times can move by (1 - 1 / z) / 2 before its edge shows.
        for shift in [0.01, 0.05, 0.1, 0.12] {
            let zoom = Stabilizer.zoom(for: [StabKey(t: 0, dx: shift, dy: 0)])
            #expect((1 - 1 / zoom) / 2 >= shift)
        }
        #expect(Stabilizer.zoom(for: [StabKey(t: 0, dx: 0.5, dy: 0)]) == 1.35)
    }

    @Test func correctionInterpolates() {
        let keys = [StabKey(t: 0, dx: 0, dy: 0), StabKey(t: 1, dx: 0.1, dy: -0.1)]
        let c = Stabilizer.correction(keys, at: 0.5)
        #expect(abs(c.dx - 0.05) < 1e-9 && abs(c.dy + 0.05) < 1e-9)
        #expect(Stabilizer.correction(keys, at: 3).dx == 0.1)
        #expect(Stabilizer.correction([], at: 3).dx == 0)
    }

    @Test func analysisFollowsTheMeasuredShift() async throws {
        let video = try await TestMedia.makeVideo(seconds: 1, width: 160, height: 120)
        defer { try? FileManager.default.removeItem(at: video) }
        let r = try await Stabilizer.analyze(url: video, start: 0, duration: 1, registration: SteadyDrift(dx: 16)) { _ in }
        #expect(r.times.count >= 9)
        // 16 px of a 160 px frame per step.
        #expect(abs(Double(r.path[1].x) - 0.1) < 0.001)
        #expect(Double(r.path.last!.x) > 0.8)
    }

    @Test func oldPartsHaveNoEffects() throws {
        let c = try JSONDecoder().decode(Clip.self, from: Data(#"{"file": "a.mp4", "duration": 2, "srcDuration": 2, "dispW": 1, "dispH": 1}"#.utf8))
        #expect(c.color.isNeutral && !c.mask.isOn && c.stabilization.isEmpty)
        let partial = try JSONDecoder().decode(ColorAdjust.self, from: Data(#"{"exposure": 1}"#.utf8))
        #expect(partial.exposure == 1 && partial.contrast == 0)
    }
}

@Suite("Picture effects in export", .serialized)
struct EffectsExportTests {
    private func centerLuma(_ p: Project) async throws -> Double {
        var options = ExportOptions(quality: 480, fps: 24)
        options.subtitles = .none
        let url = try await Exporter.export(project: p, style: StyleSettings(), options: options) { _ in }
        defer { try? FileManager.default.removeItem(at: url) }
        let gen = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        gen.requestedTimeToleranceBefore = .zero
        gen.requestedTimeToleranceAfter = .zero
        let img = try await gen.image(at: CMTime(seconds: 0.5, preferredTimescale: 600)).image
        let c = rgba(CIImage(cgImage: img), CGFloat(img.width / 2), CGFloat(img.height / 2))
        return (c.0 + c.1 + c.2) / 3
    }

    @Test func colorAndMaskReachTheExport() async throws {
        let video = try await TestMedia.makeVideo(seconds: 1, in: MediaStore.dir)
        defer { try? FileManager.default.removeItem(at: video) }
        let p = TestMedia.project(file: video.lastPathComponent, duration: 1)
        let plain = try await centerLuma(p)
        var dark = p
        dark.clips[0].color.exposure = -2
        #expect(try await centerLuma(dark) < plain * 0.6)
        var masked = p
        masked.clips[0].mask.kind = 2
        masked.clips[0].mask.invert = true
        masked.clips[0].mask.feather = 0
        #expect(try await centerLuma(masked) < 0.05)
    }

    @Test func stabilizedPartExports() async throws {
        let video = try await TestMedia.makeVideo(seconds: 1, in: MediaStore.dir)
        defer { try? FileManager.default.removeItem(at: video) }
        var p = TestMedia.project(file: video.lastPathComponent, duration: 1)
        p.clips[0].stabilization = [StabKey(t: 0, dx: 0.05, dy: 0.02), StabKey(t: 1, dx: -0.05, dy: 0)]
        _ = try await centerLuma(p)
    }
}
