import AVFoundation
import CoreImage
import Foundation
import Testing
@testable import Mariko

@Suite("Background: settings")
struct BackdropSettingsTests {
    @Test func oldAndNewProjectsAreBlack() throws {
        #expect(Project(name: "").backdrop.kind == .black)
        // A project saved before the feature.
        var o = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(TestMedia.project(file: "a.mp4", duration: 1))) as? [String: Any])
        o["backdrop"] = nil
        let old = try JSONDecoder().decode(Project.self, from: JSONSerialization.data(withJSONObject: o))
        #expect(old.backdrop == Backdrop() && old.backdrop.kind == .black && old.clips[0].backdrop == nil && old.clips[0].stillCrop == nil)
    }

    @Test func survivesSavingAndLoading() throws {
        var p = TestMedia.project(file: "a.mp4", duration: 4)
        p.backdrop = Backdrop(kind: .blur, strength: 0.7)
        p.clips[0].backdrop = Backdrop(kind: .color, color: 0xFF102030)
        p.clips[0].stillCrop = [0.1, 0.2, 0.9, 0.8]
        let q = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(p))
        #expect(q.backdrop == p.backdrop && q.clips == p.clips)
        // Something unknown must not lose the project.
        let odd = try JSONDecoder().decode(Backdrop.self, from: Data(#"{"kind":"stars","strength":7}"#.utf8))
        #expect(odd.kind == .black && odd.strength == 1)
    }

    @Test func aPartKeepsItsOwnWhenItIsCut() {
        var c = TestMedia.project(file: "a.mp4", duration: 4).clips[0]
        c.backdrop = Backdrop(kind: .blur)
        let tail = c.split(at: 1)
        #expect(tail.backdrop == c.backdrop && c.backdrop?.kind == .blur)
    }

    @Test func aPartOverridesTheProject() {
        var p = TestMedia.project(file: "a.mp4", duration: 4)
        p.backdrop = Backdrop(kind: .blur)
        #expect(p.backdrop(of: p.clips[0]).kind == .blur)
        p.clips[0].backdrop = Backdrop(kind: .black)
        #expect(p.backdrop(of: p.clips[0]).kind == .black)
    }

    @Test func anUnfinishedExportWithAnotherBackgroundIsNotContinued() {
        var p = TestMedia.project(file: "a.mp4", duration: 4)
        let options = ExportOptions(quality: 480, fps: 24)
        let before = ExportJob.fingerprint(project: p, style: StyleSettings(), options: options)
        p.backdrop.kind = .blur
        let blurred = ExportJob.fingerprint(project: p, style: StyleSettings(), options: options)
        p.clips[0].backdrop = Backdrop(kind: .color)
        #expect(Set([before, blurred, ExportJob.fingerprint(project: p, style: StyleSettings(), options: options)]).count == 3)
    }

    @Test func roundingIsNotABar() {
        let canvas = CGSize(width: 1080, height: 1920)
        #expect(!Backdrop.isNeeded(for: CGSize(width: 1079.4, height: 1920), in: canvas, isMasked: false))
        #expect(Backdrop.isNeeded(for: CGSize(width: 1080, height: 607), in: canvas, isMasked: false))
        #expect(Backdrop.isNeeded(for: canvas, in: canvas, isMasked: true))
        #expect(Backdrop.smallSize(for: canvas) == CGSize(width: 96, height: 171))
    }

    @MainActor @Test func oneUndoStepForEveryChange() {
        let ed = Editor()
        ed.project = TestMedia.project(file: "a.mov", duration: 4)
        ed.setBackdrop(Backdrop(), onlyPart: false)
        ed.setOwnBackdrop(false)
        #expect(!ed.canUndo)
        ed.setBackdrop(Backdrop(kind: .blur), onlyPart: false)
        #expect(ed.project.backdrop.kind == .blur && ed.project.clips[0].backdrop == nil)
        ed.setOwnBackdrop(true)
        ed.setBackdrop(Backdrop(kind: .color), onlyPart: true)
        #expect(ed.project.backdrop.kind == .blur && ed.currentBackdrop.kind == .color)
        ed.undo()
        #expect(ed.currentBackdrop.kind == .blur && ed.project.clips[0].backdrop != nil)
        ed.undo()
        #expect(ed.project.clips[0].backdrop == nil)
        ed.undo()
        #expect(ed.project.backdrop.kind == .black && !ed.canUndo)
        ed.redo()
        #expect(ed.project.backdrop.kind == .blur)
    }
}

@Suite("Background: picture", .serialized)
struct BackdropRenderTests {
    private let corner = CGPoint(x: 0.5, y: 0.04), middle = CGPoint(x: 0.5, y: 0.5)

    private func withVideo(_ body: (Project) async throws -> Void) async throws {
        let video = try await PlainMedia.video(frames: 12, channel: 2)
        defer { try? FileManager.default.removeItem(at: video) }
        var p = Project(name: "", aspectIdx: 1)
        // Bright enough from the first frame: frames 6...11.
        p.clips = [PlainMedia.clip(video, from: 0.25, seconds: 0.25, of: 0.5)]
        try await body(p)
    }

    private func first(_ p: Project, at places: [CGPoint], size: CGSize = CGSize(width: 270, height: 480)) async throws -> [PlainMedia.RGB] {
        try #require(try await PlainMedia.render(p, size: size, at: places).first)
    }

    @Test func barsAreBlackBlurredOrColored() async throws {
        try await withVideo { p in
            var p = p
            let black = try await first(p, at: [corner, middle])
            #expect(black[0].r < 3 && black[0].g < 3 && black[0].b < 3)
            p.backdrop = Backdrop(kind: .color, color: 0xFF2040C0)
            let color = try await first(p, at: [corner, middle])
            #expect(abs(color[0].r - 0x20) < 5 && abs(color[0].g - 0x40) < 5 && abs(color[0].b - 0xC0) < 5, "\(color[0])")
            #expect(color[1] == black[1])
            p.backdrop = Backdrop(kind: .blur)
            let blur = try await first(p, at: [corner, middle])
            // The picture is one plain color, and so is its blur.
            #expect(abs(blur[0].r - black[1].r) < 6 && abs(blur[0].g - black[1].g) < 6 && abs(blur[0].b - black[1].b) < 6, "\(blur[0]), the picture is \(black[1])")
            #expect(blur[1] == black[1])
        }
    }

    @Test(arguments: OutputSpec.aspectLabels.indices) func everyFormatIsFilled(aspect: Int) async throws {
        try await withVideo { p in
            var p = p
            p.aspectIdx = aspect
            p.backdrop = Backdrop(kind: .blur, strength: 1)
            let size = OutputSpec.size(dispW: 160, dispH: 120, index: aspect, quality: 480)
            let edges = [CGPoint(x: 0.02, y: 0.02), CGPoint(x: 0.98, y: 0.02), CGPoint(x: 0.02, y: 0.98), CGPoint(x: 0.98, y: 0.98), middle]
            let colors = try await first(p, at: edges, size: size)
            for c in colors { #expect(abs(c.r - colors[4].r) < 7, "format \(aspect): \(colors)") }
        }
    }

    @Test func followsColorAndFilterButNotZoomAndMask() async throws {
        let video = try await TestMedia.makeVideo(seconds: 0.25, width: 240, height: 120, in: MediaStore.dir)
        defer { try? FileManager.default.removeItem(at: video) }
        var p = TestMedia.project(file: video.lastPathComponent, duration: 0.25, width: 240, height: 120)
        p.aspectIdx = 1
        p.backdrop = Backdrop(kind: .blur)
        let places = [CGPoint(x: 0.1, y: 0.1), CGPoint(x: 0.9, y: 0.1), CGPoint(x: 0.5, y: 0.95)]
        let plain = try await first(p, at: places)
        // The gradient of the video goes on in its blur.
        #expect(plain[1].b > plain[0].b + 10, "\(plain)")

        var zoomed = p
        zoomed.clips[0].zoomKeys = [ZoomKey(t: 0, zoom: 2, cx: 0.1, cy: 0.1)]
        for (a, b) in zip(try await first(zoomed, at: places), plain) { #expect(abs(a.b - b.b) < 3 && abs(a.g - b.g) < 3, "zoom: \(a) and \(b)") }

        var masked = p
        masked.clips[0].mask.kind = 1
        for (a, b) in zip(try await first(masked, at: places), plain) { #expect(abs(a.b - b.b) < 3, "mask: \(a) and \(b)") }

        var grey = p
        grey.clips[0].color.saturation = -1
        for c in try await first(grey, at: places) { #expect(max(c.r, c.g, c.b) - min(c.r, c.g, c.b) < 4, "\(c)") }

        // The crop does belong to it: only the right, bluer half is left.
        var cropped = p
        cropped.clips[0].cropL = 0.6
        #expect(try await first(cropped, at: places)[0].b > plain[0].b + 15)
    }

    @Test func isSeenBehindAMaskOnlyWhenChosen() async throws {
        try await withVideo { p in
            var p = p
            p.aspectIdx = 0
            p.clips[0].mask.kind = 1
            p.clips[0].mask.w = 0.4
            p.clips[0].mask.h = 0.4
            let size = CGSize(width: 320, height: 240), edge = CGPoint(x: 0.05, y: 0.5)
            #expect(try await first(p, at: [edge], size: size)[0].r < 3, "an old project stays black behind a mask")
            p.backdrop = Backdrop(kind: .color, color: 0xFF00FF00)
            let c = try await first(p, at: [edge, middle], size: size)
            #expect(c[0].g > 245 && c[1].r > 60 && c[1].g < 10, "\(c)")
        }
    }

    @Test func worksForPhotosAndFreezeFrames() async throws {
        let photo = MediaStore.dir.appendingPathComponent("photo-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: photo) }
        // Left half green, right half blue.
        let image = CIImage(color: CIColor(red: 0, green: 0.8, blue: 0)).cropped(to: CGRect(x: 0, y: 0, width: 80, height: 80))
            .composited(over: CIImage(color: CIColor(red: 0, green: 0, blue: 0.8)).cropped(to: CGRect(x: 0, y: 0, width: 160, height: 80)))
        try CIContext().writePNGRepresentation(of: image, to: photo, format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
        var c = PlainMedia.clip(photo, from: 0, seconds: 0.25, of: 0.25, width: 160, height: 80)
        c.isPhoto = true
        c.photoFill = false
        c.keys = PhotoMotion.keys(kind: 1, duration: 0.25)
        var p = Project(name: "", aspectIdx: 1)
        p.clips = [c]
        p.backdrop = Backdrop(kind: .blur, strength: 0.2)
        let ends = [CGPoint(x: 0.05, y: 0.05), CGPoint(x: 0.95, y: 0.05)]
        let colors = try await first(p, at: ends)
        #expect(colors[0].g > 150 && colors[1].b > 150, "\(colors)")
        // The photo covers the frame: its background is not seen.
        p.clips[0].photoFill = true
        p.backdrop = Backdrop(kind: .color, color: 0xFFFF0000)
        #expect(try await first(p, at: ends).allSatisfy { $0.r < 5 })
        // A freeze frame of a zoomed picture shows the crop without the zoom.
        p.clips[0].photoFill = false
        p.clips[0].keys = []
        p.clips[0].cropL = 0.5
        p.backdrop = Backdrop(kind: .blur, strength: 0.2)
        #expect(try await first(p, at: ends)[0].b > 150)
        p.clips[0].stillCrop = [0, 0, 1, 1]
        #expect(try await first(p, at: ends)[0].g > 150)
    }

    @Test func movesWithASlideAndABlackOneIsDrawnAsBefore() async throws {
        try await withVideo { p in
            var p = p
            p.clips[0].trans = 3
            p.clips[0].transDur = 0.25
            // The first frame of a slide is still outside the frame.
            #expect(try await first(p, at: [middle])[0].r < 3)
            p.backdrop = Backdrop(kind: .color, color: 0xFFFFFFFF)
            let c = try await first(p, at: [corner, middle])
            #expect(c[0].r < 3 && c[1].r < 3, "\(c)")
        }
    }

    /// Not a check of speed (the simulator has no real GPU): the numbers go to the log for the report.
    @Test func measureTheCost() async throws {
        let video = try await PlainMedia.video(frames: 24, channel: 2, width: 1920, height: 1080)
        defer { try? FileManager.default.removeItem(at: video) }
        for (name, size) in [("preview", CGSize(width: 540, height: 960)), ("export 1080p", CGSize(width: 1080, height: 1920))] {
            var times: [Backdrop.Kind: [Double]] = [:]
            // The first round warms the shaders up.
            for (round, kind) in (0..<5).flatMap({ r in Backdrop.Kind.allCases.map { (r, $0) } }) {
                var p = Project(name: "", aspectIdx: 1)
                p.clips = [PlainMedia.clip(video, from: 0, seconds: 1, of: 1, width: 1920, height: 1080)]
                p.backdrop = Backdrop(kind: kind)
                let start = Date()
                let count = try await PlainMedia.render(p, size: size).count
                if round > 0 { times[kind, default: []].append(Date().timeIntervalSince(start) * 1000 / Double(max(1, count))) }
                #expect(count == 24)
            }
            let line = Backdrop.Kind.allCases.map { k in String(format: "%@ %.1f ms", k.rawValue, times[k, default: []].min() ?? 0) }.joined(separator: ", ")
            print("BACKDROP \(name): \(line) per frame, best of four")
        }
    }
}
