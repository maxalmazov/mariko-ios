import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Mariko

@Suite("Photos over the video", .serialized)
@MainActor
struct PhotoLayerTests {
    /// A picture in the media folder: a red left half, and a right half that is transparent or blue.
    private func picture(width: Int = 80, height: Int = 60, isClear: Bool = false) throws -> Clip {
        let ctx = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
        if !isClear {
            ctx.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
            ctx.fill(CGRect(x: width / 2, y: 0, width: width - width / 2, height: height))
        }
        let image = try #require(ctx.makeImage()), file = "layer-\(UUID().uuidString).png"
        let dest = try #require(CGImageDestinationCreateWithURL(MediaStore.url(for: file) as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, image, nil)
        try #require(CGImageDestinationFinalize(dest))
        return PhotoImporter.makeClip(file: file, name: "P", size: CGSize(width: width, height: height))
    }

    private func editor() -> Editor {
        let ed = Editor()
        ed.project = TestMedia.project(file: "a.mp4", duration: 10)
        ed.pos = 2
        return ed
    }

    @Test func aNewPhotoIsSelectedAndIsOneStep() throws {
        let ed = editor(), a = try picture(), b = try picture()
        defer { MediaStore.discard([a.file, b.file]) }
        ed.panel = .layers
        ed.insertPhotoOverlays([a, b])
        #expect(ed.project.overlays.count == 2 && ed.isOpen(.window(1)))
        let o = ed.project.overlays[1]
        #expect(o.isPhoto && !o.hasAudio && o.start == 2 && o.duration == PhotoImporter.defaultDuration && o.shape == 0)
        #expect(ed.layers.map(\.layer) == [.window(0), .window(1)] && ed.windowName(1) == localized("Photo %d", 2))
        ed.undo()
        #expect(ed.project.overlays.isEmpty && ed.openLayer == nil && !ed.canUndo)
    }

    @Test func itFitsTheFrame() throws {
        for (w, h, canvas) in [(4000.0, 3000.0, 16.0 / 9), (3000, 4000, 16.0 / 9), (4000, 1000, 9.0 / 16), (1000, 4000, 9.0 / 16)] {
            let c = PhotoImporter.makeClip(file: "p.jpg", name: "", size: CGSize(width: w, height: h))
            let o = OverlayItem(photo: c, at: 0, total: 20, canvasAspect: canvas)
            #expect(o.scale <= 0.6 + 1e-9 && o.scale * canvas * h / w <= 0.6 + 1e-9 && o.scale > 0.05, "\(w)×\(h)")
        }
    }

    @Test func itsLengthIsFreeInBothDirections() {
        let c = PhotoImporter.makeClip(file: "p.jpg", name: "", size: CGSize(width: 4, height: 3))
        var o = OverlayItem(photo: c, at: 5, total: 60, canvasAspect: 1)
        o.trimEnd(by: 30, timelineLength: 60)
        #expect(o.duration == 34)
        o.trimStart(by: -4)
        #expect(o.start == 1 && o.duration == 38)
        #expect(OverlayItem(photo: c, at: 9.9, total: 10, canvasAspect: 1).end <= 10 + 1e-9, "It ends with the video")
    }

    @Test func oldProjectsHaveOnlyVideosInWindows() throws {
        let json = #"{"file": "w.mov", "duration": 2, "srcDuration": 2, "dispW": 160, "dispH": 120}"#
        #expect(try !JSONDecoder().decode(OverlayItem.self, from: Data(json.utf8)).isPhoto)
        var o = OverlayItem(file: "p.png", name: "", duration: 2, srcDuration: 2, dispW: 4, dispH: 3, hasAudio: false)
        o.isPhoto = true
        #expect(try JSONDecoder().decode(OverlayItem.self, from: JSONEncoder().encode(o)) == o)
    }

    /// What is exported: the photo where it was put, only for its time, and the video through its transparent half.
    @Test func itIsDrawnOverTheVideo() async throws {
        let green = try await PlainMedia.video(frames: 48, channel: 1), photo = try picture(isClear: true)
        defer { try? FileManager.default.removeItem(at: green); MediaStore.discard([photo.file]) }
        var p = Project(name: "")
        p.clips = [PlainMedia.clip(green, from: 0, seconds: 2, of: 2)]
        var o = OverlayItem(photo: photo, at: 0.5, total: 2, canvasAspect: 4.0 / 3)
        o.duration = 1
        o.cx = 0.5
        o.cy = 0.5
        o.scale = 0.5
        p.overlays = [o]
        let red = CGPoint(x: 0.35, y: 0.5), clear = CGPoint(x: 0.65, y: 0.5), beside = CGPoint(x: 0.1, y: 0.1)
        let frames = try await PlainMedia.render(p, at: [red, clear, beside])
        try #require(frames.count >= 47)
        let before = frames[4], during = frames[24], after = frames[44]
        // The colors of a compressed green are not pure.
        func isGreen(_ c: PlainMedia.RGB) -> Bool { c.g > c.r + 50 && c.g > c.b + 50 }
        #expect(isGreen(before[0]) && isGreen(after[0]), "Only for its time: \(before) \(after)")
        #expect(during[0].r > 200 && during[0].g < 60, "\(during)")
        #expect(isGreen(during[1]) && isGreen(during[2]), "\(during)")
    }

    @Test func effectsOfAWindowWorkOnAPhoto() async throws {
        let green = try await PlainMedia.video(frames: 24, channel: 1), photo = try picture()
        defer { try? FileManager.default.removeItem(at: green); MediaStore.discard([photo.file]) }
        var p = Project(name: "")
        p.clips = [PlainMedia.clip(green, from: 0, seconds: 1, of: 1)]
        var o = OverlayItem(photo: photo, at: 0, total: 1, canvasAspect: 4.0 / 3)
        o.duration = 1
        o.cy = 0.5
        o.scale = 0.8
        // The left half is cut off: only blue is left, and the key takes it away.
        o.cropL = 0.5
        p.overlays = [o]
        let middle = CGPoint(x: 0.5, y: 0.5)
        let cropped = try await PlainMedia.render(p, at: [middle])
        #expect(cropped[12][0].b > 200 && cropped[12][0].r < 60, "\(cropped[12])")
        p.overlays[0].chroma.pick(0x0000FF)
        p.overlays[0].chroma.on = true
        let keyed = try await PlainMedia.render(p, at: [middle])
        #expect(keyed[12][0].b < 90 && keyed[12][0].g > 40, "\(keyed[12])")
    }

    @Test func aFrameForTheLoupeIsTheCutPhoto() async throws {
        let photo = try picture()
        defer { MediaStore.discard([photo.file]) }
        var o = OverlayItem(photo: photo, at: 0, total: 4, canvasAspect: 1)
        o.cropL = 0.5
        let frame = try await o.plainFrame(at: 1)
        #expect(frame.width == 40 && frame.height == 60)
        let color = try #require(PixelColors(frame)).color(at: CGPoint(x: 0.5, y: 0.5))
        #expect(color & 0xFF > 200 && (color >> 16) & 0xFF < 60, "\(String(color, radix: 16))")
    }
}

@Suite("The page of layers")
@MainActor
struct LayerPageTests {
    private func editor() -> Editor {
        let ed = Editor()
        var p = TestMedia.project(file: "a.mp4", duration: 20)
        var w = OverlayItem(file: "w.mov", name: "green", duration: 4, srcDuration: 4, dispW: 9, dispH: 16, hasAudio: false)
        w.start = 6
        p.overlays = [w]
        p.titles = [TextTitle(text: "Hi\nthere", start: 2, end: 5)]
        p.stickers = [Sticker(key: "v:x", start: 6, end: 9)]
        ed.project = p
        ed.pos = 0
        return ed
    }

    @Test func theListIsSortedByTime() {
        let ed = editor()
        #expect(ed.layers.map(\.layer) == [.title(ed.project.titles[0].id), .window(0), .sticker(ed.project.stickers[0].id)])
        #expect(ed.layers[0].name == "«Hi there»" && ed.layers[1].name == localized("Video %d", 1) + " · green")
    }

    @Test func aTapSelectsTheLayerAndMovesThePlayheadIntoIt() {
        let ed = editor()
        ed.panel = .layers
        for layer in ed.layers {
            ed.show(layer)
            #expect(ed.isOpen(layer.layer) && ed.pos >= layer.start && ed.pos < layer.end)
        }
        let pos = 7.5
        ed.pos = pos
        ed.show(ed.layers[1])
        #expect(ed.pos == pos, "Already inside")
    }

    @Test func onlyOneLayerIsSelected() {
        let ed = editor(), title = ed.project.titles[0].id, sticker = ed.project.stickers[0].id
        ed.selectedOverlay = 0
        ed.selectedTitle = title
        #expect(ed.selectedOverlay == nil && ed.selectedTitle == title)
        ed.selectedSticker = sticker
        ed.selectedOverlay = nil
        #expect(ed.selectedSticker == sticker, "Nothing of another kind was selected")
        ed.selectedSticker = nil
        #expect(ed.selectedLayer == nil)
    }

    @Test func afterDeletingTheListIsShown() {
        let ed = editor()
        ed.openLayer(.window(0))
        ed.deleteOverlay(0)
        #expect(ed.panel == .layers && ed.openLayer == nil)
        ed.openLayer(.title(ed.project.titles[0].id))
        ed.deleteTitle()
        #expect(ed.panel == .layers && ed.openLayer == nil)
        ed.openLayer(.sticker(ed.project.stickers[0].id))
        ed.deleteSticker()
        #expect(ed.panel == .layers && ed.openLayer == nil && ed.layers.isEmpty)
    }

    @Test func onlyPacksOfCaptionsAreWide() {
        let count = StickerStore.packNames.count
        #expect((0..<count).contains { StickerStore.isWide(pack: $0) } && !StickerStore.isWide(pack: 0))
        #expect(!StickerStore.isWide(pack: count), "The own pictures")
    }

    @Test func aNewLayerIsSelectedAtOnce() {
        let ed = editor()
        ed.panel = .layers
        ed.isStickerLibraryOpen = true
        ed.addSticker("v:x")
        #expect(!ed.isStickerLibraryOpen && ed.isOpen(.sticker(ed.project.stickers[1].id)))
        ed.select(nil)
        ed.addTitle()
        #expect(ed.isOpen(.title(ed.project.titles[1].id)))
    }

    /// The page and the timeline change with the selection, so it waits until the finger is lifted.
    @Test func aDragSelectsWhenItEnds() {
        let ed = editor(), title = LayerRef.title(ed.project.titles[0].id)
        ed.openLayer(.window(0))
        ed.setMoving(true, title)
        #expect(ed.isOpen(.window(0)) && ed.held == .object)
        ed.setMoving(false)
        #expect(ed.isOpen(title) && ed.held == nil)
        ed.panel = .video
        ed.setMoving(true, .window(0))
        #expect(ed.selectedLayer == .window(0) && ed.panel == .video)
        ed.setMoving(false)
    }
}
