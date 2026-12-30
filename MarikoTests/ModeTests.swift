import CoreGraphics
import Foundation
import SwiftUI
import Testing
import UIKit
@testable import Mariko

/// An editor with one part, a small window, a title, a sticker and a subtitle at the playhead.
@MainActor
private func fullEditor(aspect: Int = 1) -> Editor {
    let ed = Editor()
    var p = TestMedia.project(file: "a.mp4", duration: 8)
    p.aspectIdx = aspect
    p.clips[0].cues = [Cue(start: 0, end: 6, text: "hello there")]
    var o = OverlayItem(file: "w.mov", name: "W", duration: 6, srcDuration: 6, dispW: 90, dispH: 160, hasAudio: false)
    o.cx = 0.8
    o.cy = 0.3
    o.scale = 0.11
    p.overlays = [o]
    p.titles = [TextTitle(text: "Title", start: 0, end: 6)]
    p.stickers = [Sticker(key: "e:heart", start: 0, end: 6)]
    p.audios = [AudioTrack(file: "m.m4a", name: "M", duration: 6)]
    ed.project = p
    ed.pos = 1
    ed.style = StyleSettings()
    return ed
}

@Suite("Modes: what is changed, kept and taken back", .serialized)
@MainActor
struct ModeStateTests {
    private static let adjustTools: [(AdjustTool, (Editor) -> Void)] = [
        (.color(.clip), { ed in ed.updateClip { $0.color.exposure = 0.5 } }),
        (.color(.overlay(0)), { ed in ed.updateOverlay(0) { $0.color.exposure = 0.5 } }),
        (.chroma(0), { ed in ed.pickChroma(0x00AA44, of: 0) }),
        (.backdrop, { ed in ed.setBackdrop(Backdrop(kind: .blur), onlyPart: false) }),
        (.stabilize, { ed in ed.updateClip { $0.stabStrength = 0.3 } }),
        (.reframe, { ed in ed.setReframeOffset(0.2) }),
        (.volume, { ed in ed.setClipVolume(40) }),
        (.speedCurve, { ed in ed.setSpeedCurve([1, 2, 1, 2, 1]) }),
        (.videoProcessing, { ed in ed.setVideoFx(2) }),
        (.videoSound, { ed in
            ed.pushUndo()
            ed.project.videoNoiseReduction = 0.5
        }),
        (.windowLook(0), { ed in ed.updateOverlay(0) { $0.scale = 0.5 } }),
        (.windowMotion(0), { ed in ed.setOverlayKey(0) }),
        (.windowTrim(0), { ed in
            ed.pushUndo()
            ed.trimOverlay(0, srcStart: 1, srcEnd: 4)
        }),
        (.windowFilters(0), { ed in ed.updateOverlay(0) { $0.filter = 3 } }),
        (.windowVolume(0), { ed in ed.updateOverlay(0) { $0.volPct = 30 } }),
        (.trackVolume(0), { ed in ed.updateTrack(0) { $0.volPct = 30 } }),
        (.trackProcessing(0), { ed in ed.updateTrack(0) { $0.fx = 2 } }),
        (.trackFades(0), { ed in ed.updateTrack(0) { $0.fadeIn = 1 } }),
        (.trackPoints(0), { ed in ed.setVolumeKey(track: 0, pct: 20) }),
        (.trackDucking(0), { ed in ed.updateTrack(0) { $0.duck.toggle(); $0.duckLevelPct = 11 } }),
        (.trackPlayback(0), { ed in ed.updateTrack(0) { $0.muteVideo = true } }),
        (.trackSubtitles(0), { ed in ed.updateTrack(0) { $0.cues = [Cue(start: 0, end: 1, text: "a")] } }),
    ]
    private static let focusTools: [(FocusTool, (Editor) -> Void)] = [
        (.chromaColor(0), { ed in ed.pickChroma(0x00AA44, of: 0) }),
        (.mask(.clip), { ed in ed.updateClip { $0.mask.kind = 1 } }),
        (.mask(.overlay(0)), { ed in ed.updateOverlay(0) { $0.mask.kind = 2 } }),
        (.zoom, { ed in ed.updateClip { $0.setZoom(ZoomWindow(zoom: 2, cx: 0.5, cy: 0.5), at: 1) } }),
        (.frame(.clip), { ed in ed.pages.crop = CropFrame(left: 0.1, top: 0.1, right: 0.9, bottom: 0.9) }),
        (.frame(.overlay(0)), { ed in ed.pages.crop = CropFrame(left: 0.1, top: 0, right: 0.9, bottom: 1) }),
    ]

    /// Close and Back restore the project exactly; the check mark is one undo step, or none when nothing changed.
    private func check(_ ed: Editor, _ name: String, open: () -> Void, change: () -> Void, close: (ModeEnd) -> Void) {
        let start = EditableContent(of: ed.project), pos = ed.pos, panel = ed.panel, window = ed.selectedOverlay
        #expect(!ed.canUndo, "\(name)")
        open()
        close(.keep)
        #expect(!ed.canUndo && EditableContent(of: ed.project) == start, "\(name): nothing was changed")

        open()
        change()
        change()
        close(.discard)
        #expect(EditableContent(of: ed.project) == start && !ed.canUndo, "\(name): not everything was taken back")
        #expect(ed.pos == pos && ed.panel == panel && ed.selectedOverlay == window, "\(name): another place")

        open()
        change()
        close(.keep)
        let changed = EditableContent(of: ed.project)
        #expect(changed != start && ed.canUndo, "\(name): the change is lost")
        #expect(ed.panel == panel && ed.selectedOverlay == window, "\(name): another panel")
        ed.undo()
        #expect(EditableContent(of: ed.project) == start && !ed.canUndo, "\(name): more than one step")
        ed.redo()
        #expect(EditableContent(of: ed.project) == changed, "\(name)")
    }

    @Test func everyToolInThePanelIsOneStep() {
        for (tool, change) in Self.adjustTools {
            let ed = fullEditor()
            ed.openLayer(.window(0))
            check(ed, "\(tool)", open: {
                ed.open(tool)
                #expect(ed.adjust == tool && ed.focus == nil)
            }, change: { change(ed) }, close: {
                ed.closeAdjust($0)
                #expect(ed.adjust == nil)
            })
        }
    }

    @Test func everyToolOfATitleAndAStickerIsOneStep() {
        let tools: [(AdjustTool, (Editor) -> LayerRef, (Editor) -> Void)] = [
            (.titleMotion, { .title($0.project.titles[0].id) }, { ed in ed.updateTitle { $0.keys = [MotionKey(t: 0, cx: 0.5, cy: 0.5, scale: 1, rot: 0, alpha: 1)] } }),
            (.titleLook, { .title($0.project.titles[0].id) }, { ed in ed.updateTitle { $0.style.textColor = 0xFF123456 } }),
            (.titleAppear, { .title($0.project.titles[0].id) }, { ed in ed.updateTitle { $0.anim = 2 } }),
            (.stickerLook, { .sticker($0.project.stickers[0].id) }, { ed in ed.updateSticker { $0.scale = 0.7 } }),
            (.stickerMotion, { .sticker($0.project.stickers[0].id) }, { ed in ed.updateSticker { $0.setKey(0.5) } }),
        ]
        for (tool, layer, change) in tools {
            let ed = fullEditor()
            ed.openLayer(layer(ed))
            check(ed, "\(tool)", open: { ed.open(tool) }, change: { change(ed) }, close: { ed.closeAdjust($0) })
        }
    }

    @Test func everyToolOnThePictureIsOneStep() {
        for (tool, change) in Self.focusTools {
            let ed = fullEditor()
            ed.openLayer(.window(0))
            check(ed, "\(tool)", open: {
                ed.open(tool)
                #expect(ed.focus == tool)
            }, change: { change(ed) }, close: {
                ed.closeFocus($0)
                #expect(ed.focus == nil && !ed.viewZoom.isEnlarged)
            })
        }
    }

    @Test func aColorPickedOverAnOpenToolBelongsToIt() {
        let ed = fullEditor(), start = EditableContent(of: ed.project)
        ed.openLayer(.window(0))
        ed.open(.chroma(0))
        ed.open(.chromaColor(0))
        ed.pickChroma(0x123456, of: 0)
        ed.closeFocus(.keep)
        #expect(ed.adjust == .chroma(0) && ed.project.overlays[0].chroma.color == 0x123456)
        ed.open(.chromaColor(0))
        ed.pickChroma(0x654321, of: 0)
        ed.closeFocus(.discard)
        #expect(ed.project.overlays[0].chroma.color == 0x123456, "Close returns the key from before")
        ed.closeAdjust(.discard)
        #expect(EditableContent(of: ed.project) == start && !ed.canUndo)
    }

    @Test func undoInsideAToolCannotBreakItsEnd() {
        let ed = fullEditor()
        ed.updateClip { $0.volPct = 50 }
        ed.panel = .video
        ed.open(.color(.clip))
        ed.updateClip { $0.color.exposure = 1 }
        ed.undo()
        ed.undo()
        #expect(ed.project.clips[0].volPct == 100)
        ed.closeAdjust(.discard)
        #expect(ed.project.clips[0].volPct == 50 && ed.canUndo)
        ed.undo()
        #expect(ed.project.clips[0].volPct == 100 && !ed.canUndo)
    }

    @Test func aTabOrAnotherObjectEndsTheTool() {
        let ed = fullEditor()
        ed.panel = .video
        ed.open(.color(.clip))
        ed.updateClip { $0.color.exposure = 1 }
        let title = LayerRef.title(ed.project.titles[0].id)
        ed.selectOnVideo(title)
        #expect(ed.adjust == nil && ed.isOpen(title) && ed.isPanelFolded && ed.project.clips[0].color.exposure == 1)
    }

    @Test func whenThePanelIsFolded() {
        let ed = fullEditor()
        ed.selectOnVideo(.window(0))
        #expect(ed.isPanelFolded, "Touched on the video: it is going to be moved")
        ed.openLayer(.window(0))
        #expect(!ed.isPanelFolded, "Chosen on the timeline: the panel has its height")
        ed.setPanelFolded(true)
        ed.toggleTool(.layers)
        #expect(ed.isOpen(.window(0)) && !ed.isPanelFolded, "A tab opens a folded panel")
        ed.toggleTool(.layers)
        #expect(ed.panel == nil)
        #expect(ed.openLayer == nil, "The next time the tab shows the list")
        ed.selectOnVideo(.subtitle)
        ed.toggleTool(.video)
        #expect(ed.panel == .video && !ed.isPanelFolded)
        ed.setPanelFolded(true)
        ed.open(.volume)
        #expect(!ed.isPanelFolded, "A tool needs its controls")
    }

    @Test func whenThePanelIsExpanded() {
        let ed = fullEditor()
        ed.setPanelExpanded(true)
        #expect(!ed.isPanelExpanded, "There is no panel")
        ed.panel = .video
        ed.setPanelExpanded(true)
        ed.toggleTool(.filters)
        #expect(ed.isPanelExpanded, "The tabs change its content")
        ed.setPanelFolded(true)
        #expect(ed.isPanelFolded && !ed.isPanelExpanded)
        ed.setPanelExpanded(true)
        #expect(!ed.isPanelFolded && ed.isPanelExpanded)
        ed.open(.volume)
        #expect(!ed.isPanelExpanded, "A tool shows what it does")
        ed.setPanelExpanded(true)
        ed.closeAdjust(.keep)
        #expect(!ed.isPanelExpanded)
        ed.setPanelExpanded(true)
        ed.sheet = ActionSheetContent(title: "", actions: [])
        #expect(!ed.isPanelExpanded, "A small window takes its place")
        ed.sheet = nil
        ed.setPanelExpanded(true)
        ed.open(.arrange)
        ed.closeFocus(.keep)
        #expect(!ed.isPanelExpanded)
        ed.setPanelExpanded(true)
        ed.closePanel()
        ed.panel = .sound
        #expect(!ed.isPanelExpanded, "It opens at its usual height")
    }

    @Test func onlyTheEditedWindowIsDrawn() {
        var p = fullEditor().project
        p.overlays.append(p.overlays[0])
        #expect(FocusTool.mask(.overlay(1)).seen(p).overlays.map(\.alpha) == [0, 1])
        #expect(FocusTool.zoom.seen(p).overlays.map(\.alpha) == [0, 0])
        #expect(FocusTool.arrange.seen(p).overlays.map(\.alpha) == [1, 1])
        // The same player item goes on: a new one would flash.
        for tool in [FocusTool.mask(.clip), .chromaColor(0), .zoom] { #expect(tool.seen(p).compositionSignature() == p.compositionSignature()) }
        var changed = p
        changed.clips[0].color.exposure = 1
        changed.clips[0].mask.kind = 1
        changed.overlays[0].chroma.pick(1)
        #expect(changed.compositionSignature() == p.compositionSignature())
    }

    @Test func comparingTakesOnlyTheEffectAway() throws {
        var p = fullEditor().project
        #expect(AdjustTool.color(.clip).withoutEffect(p, at: 0) == nil, "There is nothing to compare")
        p.clips[0].color.exposure = 1
        let plain = try #require(AdjustTool.color(.clip).withoutEffect(p, at: 0))
        #expect(plain.clips[0].color.isNeutral)
        p.clips[0].color = ColorAdjust()
        #expect(EditableContent(of: plain) == EditableContent(of: p))
    }
}

@Suite("The enlarged view, the loupe and the frame")
struct ViewZoomTests {
    private let picture = CGSize(width: 300, height: 500), area = CGSize(width: 390, height: 500)
    private func close(_ a: CGPoint, _ b: CGPoint, _ d: CGFloat = 0.01) -> Bool { abs(a.x - b.x) < d && abs(a.y - b.y) < d }

    @Test func thePlaceUnderTheFingersStays() {
        let anchor = CGPoint(x: 40, y: -90)
        let before = ViewZoom().place(of: anchor, picture: picture)
        let z = ViewZoom().changed(by: 3, around: anchor, picture: picture, area: area)
        #expect(z.scale == 3 && close(z.place(of: anchor, picture: picture), before))
        #expect(close(z.point(of: before, picture: picture), anchor))
        // Up to eight times, never smaller than the usual size, never past the edge.
        #expect(z.changed(by: 100, around: .zero, picture: picture, area: area).scale == 8)
        let back = z.changed(by: 0.01, around: anchor, picture: picture, area: area)
        #expect(back.scale == 1 && !back.isEnlarged)
        let far = z.changed(by: 1, around: .zero, moved: CGSize(width: 9999, height: -9999), picture: picture, area: area)
        #expect(far.offset.width == (300 * 3 - 390) / 2 && far.offset.height == -(500 * 3 - 500) / 2)
    }

    @Test func aSmallWindowFillsTheView() {
        let part = CGRect(x: 0.7, y: 0.1, width: 0.11, height: 0.12)
        let z = ViewZoom.showing(part, of: picture, in: area)
        #expect(z.scale > 5)
        #expect(close(z.point(of: CGPoint(x: part.midX, y: part.midY), picture: picture), .zero))
    }

    @Test func theLoupeNeverLeavesTheScreen() {
        for size in [CGSize(width: 375, height: 420), CGSize(width: 440, height: 700)] {
            for x in [-0.5, -0.3, 0, 0.3, 0.5] {
                for y in [-0.5, -0.4, 0, 0.5] {
                    let finger = CGPoint(x: size.width * x, y: size.height * y), c = Loupe.center(for: finger, in: size)
                    let r = Loupe.diameter / 2
                    #expect(abs(c.x) + r <= size.width / 2 && abs(c.y) + r <= size.height / 2, "\(finger)")
                    #expect(hypot(c.x - finger.x, c.y - finger.y) > r, "The finger covers the loupe at \(finger)")
                }
            }
        }
    }

    @Test func theMarkerMovesSlowly() {
        let from = CGPoint(x: 0.5, y: 0.5)
        let p = ColorMarker.moved(from: from, by: CGSize(width: 60, height: -100), picture: picture, scale: 2)
        #expect(close(p, CGPoint(x: 0.5 + 0.25 * 60 / 600, y: 0.5 - 0.25 * 100 / 1000), 0.0001))
        #expect(ColorMarker.moved(from: from, by: CGSize(width: 99999, height: 0), picture: picture, scale: 1).x == 1)
    }

    /// The color under a finger is the color of that place in the file, also in an enlarged view.
    @Test func theColorOfAPlaceInAnEnlargedView() throws {
        let w = 400, h = 200
        let ctx = try #require(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                         bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        // Cells of their own colors, 20 pixels wide.
        for x in 0..<20 { for y in 0..<10 {
            ctx.setFillColor(CGColor(srgbRed: Double(x) / 20, green: Double(y) / 10, blue: 0.5, alpha: 1))
            ctx.fill(CGRect(x: x * 20, y: h - (y + 1) * 20, width: 20, height: 20))
        } }
        let image = try #require(ctx.makeImage())
        let pixels = try #require(PixelColors(image))
        let fit = CGSize(width: 390, height: 195), area = CGSize(width: 390, height: 500)
        for z in [ViewZoom(), ViewZoom().changed(by: 6, around: CGPoint(x: -120, y: 40), picture: fit, area: area)] {
            for (x, y) in [(3, 7), (12, 2), (18, 9)] {
                let place = CGPoint(x: (Double(x) + 0.5) / 20, y: (Double(y) + 0.5) / 10)
                let color = pixels.color(at: z.place(of: z.point(of: place, picture: fit), picture: fit))
                #expect(abs(Int(color >> 16) - Int(Double(x) / 20 * 255)) <= 2 && abs(Int(color >> 8 & 255) - Int(Double(y) / 10 * 255)) <= 2, "\(x) \(y)")
            }
        }
    }

    @Test func theFrameStaysInsideAndKeepsItsProportions() {
        let video = CGSize(width: 1920, height: 1080), full = CropFrame.full
        let corner = CropFrame.Sides(right: true, bottom: true)
        let small = full.moved(corner, dx: -2, dy: -2, lock: 0, video: video)
        #expect(small.width == CropFrame.minimumSide && small.height == CropFrame.minimumSide)
        let half = CropFrame(left: 0.2, top: 0.2, right: 0.6, bottom: 0.6)
        let pushed = half.moved(.all, dx: 5, dy: -5, lock: 0, video: video)
        #expect(pushed.right == 1 && pushed.top == 0 && abs(pushed.left - 0.6) < 1e-9 && abs(pushed.bottom - 0.4) < 1e-9)
        for sides in [corner, .init(left: true, top: true), .init(left: true, bottom: true), .init(top: true, right: true)] {
            for d in [-0.7, -0.1, 0.15, 0.9] {
                let f = half.locked(to: 9.0 / 16, video: video).moved(sides, dx: d, dy: -d, lock: 9.0 / 16, video: video)
                #expect(f.left >= -1e-9 && f.top >= -1e-9 && f.right <= 1 + 1e-9 && f.bottom <= 1 + 1e-9, "\(sides) \(d)")
                #expect(abs(f.width * 1920 / (f.height * 1080) - 9.0 / 16) < 0.001, "\(sides) \(d)")
            }
        }
    }

    @Test func handlesOfASmallObjectStandOutsideIt() {
        let small = CGRect(x: 0, y: 0, width: 30, height: 200).outsideHandles
        #expect(small.width >= 70 && small.midX == 15 && small.height == 200)
        #expect(CGRect(x: 0, y: 0, width: 200, height: 200).outsideHandles == CGRect(x: 0, y: 0, width: 200, height: 200))
    }
}

/// The editor on a screen of a given size, to measure what is seen.
@MainActor
private final class EditorScreen {
    let ed: Editor
    let size: CGSize
    private let window: UIWindow

    init(_ ed: Editor, size: CGSize) async throws {
        self.ed = ed
        self.size = size
        ed.prefs.tourSeen = true
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        window = scene.map { UIWindow(windowScene: $0) } ?? UIWindow()
        window.frame = CGRect(origin: .zero, size: size)
        window.rootViewController = UIHostingController(rootView: EditorView(editor: ed))
        window.isHidden = false
        try await settle()
    }

    func close() {
        window.isHidden = true
        window.rootViewController = nil
    }

    func settle() async throws {
        // Until the picture has stood still for a while: how long a change takes depends on the machine.
        try await Task.sleep(for: .milliseconds(400))
        var last = CGRect.null, still = 0
        for _ in 0..<100 where still < 4 {
            window.layoutIfNeeded()
            still = picture == last ? still + 1 : 0
            last = picture
            try await Task.sleep(for: .milliseconds(80))
        }
    }

    var player: UIView? {
        func find(_ v: UIView) -> UIView? { v is PlayerLayerView.Host ? v : v.subviews.lazy.compactMap(find).first }
        return window.rootViewController.flatMap { $0.view }.flatMap(find)
    }

    /// The most a small window takes, without the edges the system keeps for itself.
    var smallWindowHeight: CGFloat { (size.height - window.safeAreaInsets.top - window.safeAreaInsets.bottom) * 0.4 }

    /// The picture on the screen.
    var picture: CGRect { player.map { $0.convert($0.bounds, to: nil) } ?? .zero }

    /// The green part once it is as expected; a slow machine shows a change late. After ten seconds, whatever it is.
    func greenPart(when isExpected: (Double) -> Bool) async throws -> Double {
        for _ in 0..<50 {
            let part = greenPart()
            if isExpected(part) { return part }
            try await Task.sleep(for: .milliseconds(200))
        }
        return greenPart()
    }

    /// The part of the picture that is pure green, as it is seen on the screen now.
    func greenPart() -> Double {
        let part = picture
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: part.size, format: format).image { _ in
            window.drawHierarchy(in: CGRect(x: -part.minX, y: -part.minY, width: size.width, height: size.height), afterScreenUpdates: true)
        }
        guard let cg = image.cgImage, let pixels = PixelColors(cg) else { return 0 }
        var green = 0
        for y in 0..<200 {
            for x in 0..<200 {
                let c = pixels.color(at: CGPoint(x: (Double(x) + 0.5) / 200, y: (Double(y) + 0.5) / 200), radius: 0)
                if (c >> 8) & 0xFF > 200, (c >> 16) & 0xFF < 120, c & 0xFF < 120 { green += 1 }
            }
        }
        return Double(green) / 40_000
    }
}

@Suite("The size of the video in every mode", .serialized)
@MainActor
struct ModeLayoutTests {
    private static let sizes = [CGSize(width: 375, height: 667), CGSize(width: 393, height: 852), CGSize(width: 430, height: 932)]
    /// Every tab, and the page of every kind of layer.
    private static let pages: [(name: String, open: @MainActor (Editor) -> Void)] = [
        ("window", { $0.openLayer(.window(0)) }), ("title", { $0.openLayer(.title($0.project.titles[0].id)) }),
        ("sticker", { $0.openLayer(.sticker($0.project.stickers[0].id)) }), ("layers", { $0.select(nil); $0.panel = .layers }),
        ("video", { $0.panel = .video }), ("captions", { $0.panel = .captions }), ("sound", { $0.panel = .sound }), ("filters", { $0.panel = .filters }),
    ]

    @Test(arguments: [0, 1, 2]) func theVideoIsLargeWhenItIsTouched(_ n: Int) async throws {
        let size = Self.sizes[n]
        // 9:16, 16:9, 1:1.
        for aspect in [1, 2, 3] {
            let ed = fullEditor(aspect: aspect)
            let screen = try await EditorScreen(ed, size: size)
            defer { screen.close() }
            let player = try #require(screen.player)
            for (panel, open) in aspect == 1 ? Self.pages : [Self.pages[0]] {
                open(ed)
                try await screen.settle()
                let before = screen.picture
                #expect(before.height > 60, "\(size) \(panel) \(before)")
                ed.setPanelFolded(true)
                try await screen.settle()
                let folded = screen.picture
                ed.setPanelFolded(false)
                ed.open(.arrange)
                try await screen.settle()
                let arranged = screen.picture
                ed.closeFocus(.keep)
                try await screen.settle()
                #expect(screen.picture == before, "The same size after returning: \(size) \(panel)")
                #expect(screen.player === player, "The player started again")
                if aspect == 1 {
                    let least: CGFloat = n == 0 ? 1.5 : 1.8
                    #expect(arranged.height >= before.height * least, "\(size) \(panel): \(before.height) → \(arranged.height)")
                    #expect(folded.height >= before.height * least, "\(size) \(panel): \(before.height) → folded \(folded.height)")
                    #expect(arranged.height >= size.height * 0.6, "\(size) \(panel): \(arranged.height)")
                } else {
                    // A wide video may have the whole width, without the margins of 10 points, already with the panel open.
                    let isWhole = before.width >= size.width - 21 && abs(folded.width - before.width) < 1
                    #expect(arranged.width >= size.width - 1 && (folded.height > before.height || isWhole), "\(size) \(aspect): \(before) \(folded) \(arranged)")
                }
                #expect(arranged.minY >= 0 && arranged.maxY <= size.height + 1)
            }
        }
    }

    @Test func toolsOnThePictureLeaveItMostOfTheScreen() async throws {
        for size in Self.sizes {
            let ed = fullEditor()
            let screen = try await EditorScreen(ed, size: size)
            defer { screen.close() }
            ed.openLayer(.window(0))
            for tool in [FocusTool.mask(.clip), .mask(.overlay(0)), .zoom, .chromaColor(0), .frame(.clip)] {
                ed.open(tool)
                if case .mask(let target) = tool {
                    var mask = VideoMask()
                    mask.kind = 1
                    ed.setMask(mask, of: target)
                }
                try await screen.settle()
                #expect(screen.picture.height >= size.height * 0.6, "\(size) \(tool): \(screen.picture)")
                ed.closeFocus(.discard)
            }
        }
    }

    @Test func aToolInThePanelLeavesTheVideoTheRest() async throws {
        let ed = fullEditor()
        let screen = try await EditorScreen(ed, size: Self.sizes[1])
        defer { screen.close() }
        ed.panel = .video
        try await screen.settle()
        let open = screen.picture
        for tool in [AdjustTool.color(.clip), .volume, .backdrop, .reframe] {
            ed.open(tool)
            try await screen.settle()
            #expect(screen.picture.height > open.height, "\(tool): \(open.height) → \(screen.picture.height)")
            let before = screen.picture
            // A finger on a slider, or on an object: nothing changes its place.
            ed.held = .object
            try await screen.settle()
            #expect(screen.picture == before)
            ed.held = nil
            ed.closeAdjust(.keep)
        }
        // A short choice does not lie over the video.
        ed.sheet = ActionSheetContent(title: "T", actions: (0..<12).map { SheetAction(icon: "ic_cut", title: "\($0)") {} })
        try await screen.settle()
        #expect(screen.picture.height > open.height && screen.picture.maxY <= Self.sizes[1].height - screen.smallWindowHeight, "\(screen.picture)")
        ed.sheet = nil
    }

    /// A window 11 % wide is moved, resized and turned without hitting it, and nothing jumps while the finger is down.
    @Test func aSmallWindowIsMovedInArrange() async throws {
        let ed = fullEditor()
        let screen = try await EditorScreen(ed, size: Self.sizes[1])
        defer { screen.close() }
        ed.openLayer(.window(0))
        ed.open(.arrange)
        try await screen.settle()
        #expect(ed.arranged == .window(0), "The object of the panel is chosen")
        let start = ed.project.overlays[0], picture = screen.picture, steps = ed.canUndo
        #expect(!steps)
        func send(_ phase: LayerTouch.Phase) { ed.layerTouches.send(LayerTouch(layer: .window(0), phase: phase)) }
        // A finger starts where it is, and two fingers as far apart as they are.
        send(.move(.zero))
        for k in 1...5 { send(.move(CGSize(width: -picture.width * 0.04 * CGFloat(k), height: picture.height * 0.02 * CGFloat(k)))) }
        #expect(ed.held == .object && screen.picture == picture)
        send(.end)
        #expect(ed.held == nil)
        let moved = ed.project.overlays[0]
        #expect(abs(moved.cx - (start.cx - 0.2)) < 0.001 && abs(moved.cy - (start.cy + 0.1)) < 0.001, "\(moved.cx) \(moved.cy)")
        send(.pinch(magnification: 1, degrees: 0))
        send(.pinch(magnification: 2, degrees: 30))
        send(.end)
        let turned = ed.project.overlays[0]
        #expect(abs(turned.scale - 0.22) < 0.001 && turned.rot == 30 && turned.cx == moved.cx)
        // Each gesture is a step of its own; fractions of the picture are the same in the export.
        ed.undo()
        #expect(ed.project.overlays[0] == moved)
        ed.undo()
        #expect(ed.project.overlays[0] == start && !ed.canUndo)
        ed.redo()
        ed.closeFocus(.keep)
        try await screen.settle()
        #expect(ed.isOpen(.window(0)) && ed.project.overlays[0] == moved)
    }

    /// The system can break a gesture off and go on with it: the object keeps the size it has.
    @Test func aBrokenOffPinchDoesNotMakeTheTextJump() async throws {
        let ed = fullEditor()
        let screen = try await EditorScreen(ed, size: Self.sizes[1])
        defer { screen.close() }
        ed.open(.arrange)
        try await screen.settle()
        let layer = LayerRef.title(ed.project.titles[0].id)
        ed.arrange(layer)
        func send(_ phase: LayerTouch.Phase) async throws {
            ed.layerTouches.send(LayerTouch(layer: layer, phase: phase))
            try await screen.settle()
        }
        for m in [1, 1.2, 1.5] { try await send(.pinch(magnification: m, degrees: nil)) }
        try await send(.end)
        #expect(abs(ed.project.titles[0].style.scale - 1.5) < 0.001)
        // The same fingers, still on the screen.
        for m in [1.5, 1.8] { try await send(.pinch(magnification: m, degrees: nil)) }
        try await send(.end)
        #expect(abs(ed.project.titles[0].style.scale - 1.8) < 0.011, "\(ed.project.titles[0].style.scale)")
        ed.undo()
        #expect(abs(ed.project.titles[0].style.scale - 1.5) < 0.001)
    }

    /// The text grows and shrinks on the screen while the slider or the fingers are still held, and is saved once, at the end.
    @Test(arguments: [false, true]) func aTextIsSeenChangingUnderTheFingers(bySlider: Bool) async throws {
        let ed = fullEditor()
        ed.project.burn = false
        ed.project.subtitleTrack = false
        ed.project.overlays = []
        ed.project.stickers = []
        ed.project.titles = [TextTitle(RichText("HHHH").colored(0xFF00FF00), start: 0, end: 6)]
        ed.project.titles[0].style.outline = false
        ed.project.titles[0].style.posPct = 50
        let screen = try await EditorScreen(ed, size: Self.sizes[1])
        defer { screen.close() }
        let id = ed.project.titles[0].id
        ed.openLayer(.title(id))
        if bySlider { ed.open(.titleLook) }
        try await screen.settle()
        let first = try await screen.greenPart { $0 > 0.001 }
        #expect(first > 0.001, "\(first)")
        var before = first
        if !bySlider { ed.layerTouches.send(LayerTouch(layer: .title(id), phase: .pinch(magnification: 1, degrees: 0))) }
        for zoom in [1.4, 2.0, 2.6] {
            ed.layerTouches.send(LayerTouch(layer: .title(id), phase: bySlider ? .zoom(zoom) : .pinch(magnification: zoom, degrees: 0)))
            let now = try await screen.greenPart { $0 > before * 1.2 }
            #expect(now > before * 1.2, "\(zoom): \(before) → \(now)")
            #expect(ed.project.titles[0].style.scale == 1 && !ed.canUndo, "Saved only at the end")
            before = now
        }
        ed.layerTouches.send(LayerTouch(layer: .title(id), phase: bySlider ? .zoom(0.5) : .pinch(magnification: 0.5, degrees: 0)))
        let small = try await screen.greenPart { $0 < first * 0.8 }
        #expect(small < first * 0.8, "\(first) → \(small)")
        ed.layerTouches.send(LayerTouch(layer: .title(id), phase: .end))
        try await screen.settle()
        let last = screen.greenPart()
        #expect(abs(last - small) < first * 0.3, "Nothing jumps at the end: \(small) → \(last)")
        #expect(ed.project.titles[0].style.scale < 0.75 && ed.canUndo && ed.isOpen(.title(id)))
        ed.undo()
        #expect(ed.project.titles[0].style.scale == 1 && !ed.canUndo)
        let undone = try await screen.greenPart { abs($0 - first) < first * 0.3 }
        #expect(abs(undone - first) < first * 0.3, "\(first) → \(undone)")
    }

    @Test func titlesAndSubtitlesMoveInArrangeToo() async throws {
        let ed = fullEditor()
        let screen = try await EditorScreen(ed, size: Self.sizes[1])
        defer { screen.close() }
        ed.open(.arrange)
        try await screen.settle()
        let picture = screen.picture, id = ed.project.titles[0].id
        let layers = ed.placedLayers(on: picture.size, scale: 2).map(\.layer).filter { if case .sticker = $0 { return false } else { return true } }
        #expect(layers == [.window(0), .title(id), .subtitle])
        for layer in [LayerRef.title(id), .subtitle] {
            ed.arrange(layer)
            let before = layer == .subtitle ? ed.style.posPct : ed.project.titles[0].style.posPct
            ed.layerTouches.send(LayerTouch(layer: layer, phase: .move(.zero)))
            ed.layerTouches.send(LayerTouch(layer: layer, phase: .move(CGSize(width: 0, height: -picture.height * 0.1))))
            try await screen.settle()
            ed.layerTouches.send(LayerTouch(layer: layer, phase: .end))
            try await screen.settle()
            let after = layer == .subtitle ? ed.style.posPct : ed.project.titles[0].style.posPct
            #expect(abs(after - (before - 10)) < 0.2, "\(layer): \(before) → \(after)")
        }
    }

    @Test func aSmallObjectIsFoundBesideIt() {
        let small = PlacedLayer(layer: .window(0), center: CGPoint(x: 100, y: 100), size: CGSize(width: 20, height: 30), rotation: 45)
        #expect(small.contains(CGPoint(x: 100, y: 122)) && !small.contains(CGPoint(x: 100, y: 150)))
        let wide = PlacedLayer(layer: .subtitle, center: CGPoint(x: 100, y: 100), size: CGSize(width: 200, height: 20), rotation: 90)
        #expect(wide.contains(CGPoint(x: 100, y: 190)) && !wide.contains(CGPoint(x: 190, y: 100)))
    }
}
