import AVFoundation
import CoreImage
import Foundation
import Testing
@testable import Mariko

/// Red, green, blue (0...1) of the pixel at (x, y), origin at the top-left corner.
private func pixel(_ image: CIImage, x: Int, y: Int) -> (Double, Double, Double) {
    let ctx = CIContext()
    var p = [UInt8](repeating: 0, count: 4)
    let ciY = Int(image.extent.height) - 1 - y
    ctx.render(image, toBitmap: &p, rowBytes: 4, bounds: CGRect(x: x, y: ciY, width: 1, height: 1),
               format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
    return (Double(p[0]) / 255, Double(p[1]) / 255, Double(p[2]) / 255)
}

/// A title of one big solid box so its pixels are easy to find.
private func boxTitle(start: Double = 0, end: Double = 3, anim: Int = 0) -> TextTitle {
    var t = TextTitle(text: "MMMM", start: start, end: end)
    t.style.textColor = 0xFFFFFFFF
    t.style.boxColor = 0xFF00FF00
    t.style.boxOpacity = 100
    t.style.outline = false
    t.style.sizePct = 20
    t.style.posPct = 50
    t.style.posXPct = 50
    t.anim = anim
    return t
}

@Suite("Text titles")
struct TitleModelTests {
    @Test func oldProjectsHaveNoTitles() throws {
        let p = try JSONDecoder().decode(Project.self, from: Data(#"{"id": "a", "name": "Old"}"#.utf8))
        #expect(p.titles.isEmpty)
    }

    @Test func titleSurvivesSavingAndFillsMissingFields() throws {
        var p = Project(name: "P")
        p.titles = [boxTitle()]
        let back = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(p))
        #expect(back.titles == p.titles)
        let partial = try JSONDecoder().decode(TextTitle.self, from: Data(#"{"text": "Hi", "start": 1}"#.utf8))
        #expect(partial.end == 4)
        #expect(partial.anim == 1)
        #expect(partial.style.hlMode == 0)
    }

    @Test func titlesNeverHighlightWords() {
        var s = StyleSettings()
        s.hlMode = 3
        #expect(TextTitle(text: "a", start: 0, end: 1, style: s).style.hlMode == 0)
    }

    @Test func titlesAreNotSubtitles() {
        var p = Project(name: "P")
        p.titles = [boxTitle()]
        #expect(p.globalCues().isEmpty)
        #expect(TimedText.segments(of: p.globalCues(), total: 3).allSatisfy { $0.text.isEmpty })
    }

    @Test func titlesTakePartInUndo() {
        var p = Project(name: "P")
        let before = EditableContent(of: p)
        p.titles = [boxTitle()]
        #expect(EditableContent(of: p) != before)
        before.apply(to: &p)
        #expect(p.titles.isEmpty)
    }

    @MainActor @Test func anUnchangedTitleAddsNoUndoStep() {
        let ed = Editor()
        ed.project = TestMedia.project(file: "a.mov", duration: 4)
        ed.addTitle()
        ed.updateTitle { $0.anim = $0.anim + 0 }
        let text = ed.project.titles[0].text
        ed.updateTitle { $0.text = text }
        ed.undo()
        #expect(ed.project.titles.isEmpty && !ed.canUndo)
        ed.redo()
        ed.selectedTitle = ed.project.titles.first?.id
        ed.updateTitle { $0.text = "new" }
        ed.undo()
        #expect(ed.project.titles.first?.text == text)
    }

    @Test func titlesDoNotRebuildThePlayer() {
        var p = Project(name: "P")
        let a = p.compositionSignature()
        p.titles = [boxTitle()]
        #expect(p.compositionSignature() == a)
    }

    @Test(arguments: 0..<4)
    func animationStartsAndEndsHidden(kind: Int) {
        let t = boxTitle(start: 0, end: 2, anim: kind)
        let mid = TitleAnimation.look(t, at: 1)
        #expect(mid.alpha == 1 && abs(mid.scale - 1) < 0.001 && mid.dy == 0)
        if kind != 0 {
            #expect(TitleAnimation.look(t, at: 0).alpha < 0.01)
            #expect(TitleAnimation.look(t, at: 2).alpha < 0.01)
        }
    }

    @Test func animationFitsShortTitles() {
        var t = boxTitle(start: 0, end: 0.3, anim: 1)
        t.animDuration = 2
        #expect(TitleAnimation.look(t, at: 0.15).alpha > 0.99)
    }
}

@Suite("Text title drawing", .serialized)
struct TitleDrawingTests {
    private let size = CGSize(width: 320, height: 240)
    private var black: CIImage { CIImage(color: .black).cropped(to: CGRect(origin: .zero, size: size)) }

    @Test func titleIsDrawnWhereItsStyleSays() {
        let out = TitleTrack([boxTitle()]).draw(over: black, at: 1, canvas: size)
        // Middle of the frame: the green box (or white text on it); a corner stays black.
        let c = pixel(out, x: 160, y: 120)
        #expect(c.1 > 0.6)
        let corner = pixel(out, x: 2, y: 2)
        #expect(corner.0 < 0.05 && corner.1 < 0.05)
    }

    @Test func titleIsHiddenOutsideItsTime() {
        let out = TitleTrack([boxTitle(start: 1, end: 2)]).draw(over: black, at: 2.5, canvas: size)
        #expect(pixel(out, x: 160, y: 120).1 < 0.05)
    }

    @Test func movedTitleIsDrawnInTheNewPlace() {
        var t = boxTitle()
        t.style.posPct = 15
        t.style.sizePct = 10
        let out = TitleTrack([t]).draw(over: black, at: 1, canvas: size)
        #expect(pixel(out, x: 160, y: 36).1 > 0.6)
        #expect(pixel(out, x: 160, y: 200).1 < 0.05)
    }

    @Test func fadeIsHalfwayDuringTheAppearance() {
        var t = boxTitle(anim: 1)
        t.animDuration = 1
        let early = TitleTrack([t]).draw(over: black, at: 0.05, canvas: size)
        let late = TitleTrack([t]).draw(over: black, at: 1.5, canvas: size)
        #expect(pixel(early, x: 160, y: 120).1 < pixel(late, x: 160, y: 120).1)
    }

    @Test func picturesAreCachedAndBounded() {
        TitleImages.purge()
        for k in 0..<(TitleImages.capacity + 5) {
            var t = boxTitle()
            t.text = "T\(k)"
            _ = TitleImages.render(t, canvas: size)
        }
        #expect(TitleImages.count <= TitleImages.capacity)
        TitleImages.purge()
    }

    @Test func movingATitleReusesItsPicture() throws {
        // The cache is shared with other suites running in parallel, so this checks the cache key and the
        // returned placement rather than the number of cached pictures.
        var t = boxTitle()
        let before = try #require(TitleImages.key(t, size))
        let a = try #require(TitleImages.render(t, canvas: size))
        t.style.posXPct = 20
        t.style.posPct = 80
        t.style.rotDeg = 15
        #expect(TitleImages.key(t, size) == before)
        let b = try #require(TitleImages.render(t, canvas: size))
        #expect(a.image.width == b.image.width && a.image.height == b.image.height)
        #expect(b.center == CGPoint(x: 64, y: 192))
        #expect(b.rotation == 15)
        t.text = "Other"
        #expect(TitleImages.key(t, size) != before)
    }

    @Test func previewAndExportUseTheSamePicture() throws {
        let t = boxTitle()
        let a = try #require(TitleImages.render(t, canvas: size))
        let b = try #require(SubtitleRenderer.render(t.text, style: t.style, canvas: size, active: -1))
        #expect(a.center == b.center && a.size == b.size && a.image.width == b.image.width)
    }
}

@Suite("Text title export", .serialized)
struct TitleExportTests {
    @Test func titleIsInTheExportedVideo() async throws {
        let video = try await TestMedia.makeVideo(seconds: 2, width: 320, height: 240, in: MediaStore.dir)
        defer { try? FileManager.default.removeItem(at: video) }
        var p = TestMedia.project(file: video.lastPathComponent, duration: 2, width: 320, height: 240)
        p.titles = [boxTitle(start: 0.5, end: 1.5)]
        var options = ExportOptions(quality: 480, fps: 24)
        options.subtitles = .none
        let url = try await Exporter.export(project: p, style: StyleSettings(), options: options) { _ in }
        defer { try? FileManager.default.removeItem(at: url) }
        let gen = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        gen.requestedTimeToleranceBefore = .zero
        gen.requestedTimeToleranceAfter = .zero
        func green(at s: Double) async throws -> Double {
            let img = try await gen.image(at: CMTime(seconds: s, preferredTimescale: 600)).image
            let ci = CIImage(cgImage: img)
            // Left part of the box, away from the letters.
            let r = try #require(TitleImages.render(boxTitle(), canvas: CGSize(width: img.width, height: img.height)))
            return pixel(ci, x: Int(r.center.x - r.size.width / 2 + 4), y: Int(r.center.y)).1
        }
        let inside = try await green(at: 1.0)
        #expect(inside > 0.7)
        // No subtitle track appears because of titles.
        #expect(try await AVURLAsset(url: url).loadTracks(withMediaType: .subtitle).isEmpty)
    }
}
