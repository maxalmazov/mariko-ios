import AVFoundation
import CoreImage
import Foundation
import Testing
@testable import Mariko

@Suite("Dissolve: timing")
struct DissolveTimingTests {
    private struct Cases: Decodable {
        struct Part: Decodable { let start: Double, span: Double, speed: Double?, curve: [Double]?, video: [Double] }
        struct Piece: Decodable {
            let offset: Double, length: Double, source: Double, sourceLength: Double, isStill: Bool
            init(from decoder: Decoder) throws {
                var c = try decoder.unkeyedContainer()
                offset = try c.decode(Double.self); length = try c.decode(Double.self); source = try c.decode(Double.self)
                sourceLength = try c.decode(Double.self); isStill = try c.decode(Bool.self)
            }
        }
        struct Case: Decodable { let name: String, length: Double, previous: Part, next: Part, half: Double, lead: [Piece], tail: [Piece] }
        let cases: [Case]
        let amount: [[Double]]
    }

    private final class Anchor {}

    private func cases() throws -> Cases {
        let url = try #require(Bundle(for: Anchor.self).url(forResource: "dissolve", withExtension: "json"))
        return try JSONDecoder().decode(Cases.self, from: Data(contentsOf: url))
    }

    private func clip(_ p: Cases.Part) -> Clip {
        var c = Clip(file: "a", name: "", duration: p.span, srcStart: p.start, srcDuration: 10, dispW: 160, dispH: 120, hasAudio: false)
        if let curve = p.curve { c.setSpeedCurve(curve, base: p.speed ?? 1) } else { c.setSpeed(p.speed ?? 1) }
        return c
    }

    private func check(_ got: [Dissolve.Piece], _ want: [Cases.Piece], _ name: String) {
        #expect(got.count == want.count, "\(name): \(got)")
        for (a, b) in zip(got, want) {
            #expect(abs(a.offset - b.offset) < 1e-3 && abs(a.length - b.length) < 1e-3 && a.isStill == b.isStill, "\(name): \(a)")
            #expect(abs(a.source - b.source) < (b.isStill ? 0.01 : 1e-3) && abs(a.sourceLength - b.sourceLength) < 1e-3, "\(name): \(a)")
        }
    }

    @Test func sharedCases() throws {
        for c in try cases().cases {
            let previous = clip(c.previous)
            var next = clip(c.next)
            next.trans = Dissolve.mode
            next.transDur = c.length
            let half = Dissolve.half(from: previous, to: next)
            #expect(abs(half - c.half) < 1e-3, "\(c.name)")
            check(Dissolve.lead(of: next, half: half, video: c.next.video[0]...c.next.video[1]), c.lead, c.name)
            check(Dissolve.tail(of: previous, half: half, video: c.previous.video[0]...c.previous.video[1]), c.tail, c.name)
        }
    }

    @Test func thePictureChangesSmoothly() throws {
        // Times in lengths of the transition, from the cut.
        for a in try cases().amount { #expect(abs(Dissolve.amount(at: 10 + a[0], cut: 10, half: 0.5) - a[1]) < 1e-9, "\(a)") }
    }

    @Test func stillsStayInsideTheFile() {
        for (start, span) in [(0.0, 5.0), (4.999, 0.05), (0, 0.05)] {
            let c = Clip(file: "a", name: "", duration: span, srcStart: start, srcDuration: 5, dispW: 1, dispH: 1, hasAudio: false)
            for p in Dissolve.lead(of: c, half: 0.02, video: 0...5) + Dissolve.tail(of: c, half: 0.02, video: 0...5) {
                #expect(p.source >= 0 && p.source + p.sourceLength <= 5.0001, "\(p)")
            }
        }
    }

    @Test func otherTransitionsHaveNoSecondPicture() {
        let a = Clip(file: "a", name: "", duration: 3, srcStart: 0, srcDuration: 5, dispW: 1, dispH: 1, hasAudio: false)
        for mode in Transitions.names.indices where mode != Dissolve.mode {
            var b = a
            b.trans = mode
            #expect(Dissolve.half(from: a, to: b) == 0)
        }
        #expect(Transitions.names[Dissolve.mode] == "Dissolve")
    }
}

@Suite("Dissolve: picture and sound", .serialized)
struct DissolveRenderTests {
    private struct Made {
        let red: URL, blue: URL
        func remove() { for u in [red, blue] { try? FileManager.default.removeItem(at: u) } }
    }

    private func make() async throws -> Made { Made(red: try await PlainMedia.video(frames: 24, channel: 2), blue: try await PlainMedia.video(frames: 24, channel: 0)) }

    /// The color of every frame of a file after the whole pipeline, to compare with.
    private func table(_ url: URL) async throws -> [PlainMedia.RGB] {
        var p = Project(name: "")
        p.clips = [PlainMedia.clip(url, from: 0, seconds: 1, of: 1)]
        return try await PlainMedia.render(p).map { $0[0] }
    }

    private static func linear(_ v: Double) -> Double { let c = v / 255; return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
    private static func encoded(_ v: Double) -> Double { 255 * (v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055) }

    /// Compares every frame with the mix worked out from the frames of the files.
    private func check(_ frames: [PlainMedia.RGB], red: [PlainMedia.RGB], blue: [PlainMedia.RGB], cut: Double, half: Double,
                       redFrame: (Double) -> Int, blueFrame: (Double) -> Int, tolerance: Double = 9) {
        var worst = 0.0
        for (i, got) in frames.enumerated() {
            let t = Double(i) / Double(PlainMedia.fps)
            let k = Dissolve.amount(at: t, cut: cut, half: half)
            if k < 1 {
                let want = Self.encoded((1 - k) * Self.linear(red[redFrame(t)].r))
                worst = max(worst, abs(got.r - want))
                #expect(abs(got.r - want) < tolerance, "frame \(i): red \(got.r), expected \(want)")
            } else {
                // A blue frame of a video file is not free of red: it must be as in the blue file alone.
                #expect(abs(got.r - blue[blueFrame(t)].r) < 4, "frame \(i): red \(got.r) after the end")
            }
            if k > 0 {
                let want = Self.encoded(k * Self.linear(blue[blueFrame(t)].b))
                worst = max(worst, abs(got.b - want))
                #expect(abs(got.b - want) < tolerance, "frame \(i): blue \(got.b), expected \(want)")
            } else {
                #expect(abs(got.b - red[redFrame(t)].b) < 4, "frame \(i): blue \(got.b) before the start")
            }
        }
        print("DISSOLVE largest difference from the expected mix: \(worst) of 255")
    }

    private func project(_ made: Made, redFrom: Double, redSeconds: Double, blueFrom: Double, blueSeconds: Double, length: Double) -> Project {
        var p = Project(name: "")
        p.clips = [PlainMedia.clip(made.red, from: redFrom, seconds: redSeconds, of: 1), PlainMedia.clip(made.blue, from: blueFrom, seconds: blueSeconds, of: 1)]
        p.clips[1].trans = Dissolve.mode
        p.clips[1].transDur = length
        return p
    }

    @Test func hiddenMaterialOfBothFilesIsShown() async throws {
        let made = try await make()
        defer { made.remove() }
        let red = try await table(made.red), blue = try await table(made.blue)
        let p = project(made, redFrom: 0, redSeconds: 0.5, blueFrom: 0.5, blueSeconds: 0.5, length: 0.5)
        let frames = try await PlainMedia.render(p).map { $0[0] }
        #expect(frames.count == 24)
        // Both files go on without a stop: frame i of the timeline is frame i of each file.
        check(frames, red: red, blue: blue, cut: 0.5, half: 0.25, redFrame: { Int(($0 * 24).rounded()) }, blueFrame: { Int(($0 * 24).rounded()) })
    }

    @Test func withoutHiddenMaterialTheEdgeFramesStand() async throws {
        let made = try await make()
        defer { made.remove() }
        let red = try await table(made.red), blue = try await table(made.blue)
        // The red file ends at the cut, and the blue one begins there.
        let p = project(made, redFrom: 0.5, redSeconds: 0.5, blueFrom: 0, blueSeconds: 0.5, length: 0.5)
        let frames = try await PlainMedia.render(p).map { $0[0] }
        #expect(frames.count == 24)
        check(frames, red: red, blue: blue, cut: 0.5, half: 0.25,
              redFrame: { min(23, 12 + Int(($0 * 24).rounded())) }, blueFrame: { max(0, Int(($0 * 24).rounded()) - 12) })
    }

    @Test func aPartWithItsOwnSpeedGoesOnAtThatSpeed() async throws {
        let made = try await make()
        defer { made.remove() }
        let red = try await table(made.red), blue = try await table(made.blue)
        var p = project(made, redFrom: 0, redSeconds: 0.5, blueFrom: 0.5, blueSeconds: 0.25, length: 0.5)
        // Blue at half speed: 0.25 s of the file take 0.5 s.
        p.clips[1].setSpeed(0.5)
        let frames = try await PlainMedia.render(p).map { $0[0] }
        #expect(frames.count == 24)
        check(frames, red: red, blue: blue, cut: 0.5, half: 0.25, redFrame: { Int(($0 * 24).rounded()) },
              blueFrame: { Int((12 + ($0 - 0.5) * 12 + 1e-6).rounded(.down)) }, tolerance: 12)
    }

    @Test func photosAndVideosDissolve() async throws {
        let made = try await make()
        let photo = MediaStore.dir.appendingPathComponent("green-\(UUID().uuidString).png")
        defer { made.remove(); try? FileManager.default.removeItem(at: photo) }
        let green = CIImage(color: CIColor(red: 0, green: 0.8, blue: 0)).cropped(to: CGRect(x: 0, y: 0, width: 160, height: 120))
        try CIContext().writePNGRepresentation(of: green, to: photo, format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
        var still = PlainMedia.clip(photo, from: 0, seconds: 0.5, of: 0.5)
        still.isPhoto = true
        still.trans = Dissolve.mode
        still.transDur = 0.5
        var p = Project(name: "")
        p.clips = [PlainMedia.clip(made.red, from: 0, seconds: 0.5, of: 1), still, PlainMedia.clip(made.blue, from: 0.5, seconds: 0.5, of: 1), still]
        p.clips[2].trans = Dissolve.mode
        p.clips[2].transDur = 0.5
        p.clips[3].id = UUID()
        let frames = try await PlainMedia.render(p).map { $0[0] }
        #expect(frames.count == 48)
        let cuts: [(Int, KeyPath<PlainMedia.RGB, Double>)] = [(12, \.r), (24, \.b), (36, \.b)]
        for (cut, video) in cuts {
            let f = frames[cut]
            #expect(f.g > 60 && f.g < 190 && f[keyPath: video] > 60, "cut at frame \(cut): \(f)")
        }
        #expect(frames[18].g > 190 && frames[18].r < 12 && frames[18].b < 12)
        // Two photos next to each other need no picture track at all.
        var photos = Project(name: "")
        photos.clips = [still, still]
        photos.clips[1].id = UUID()
        #expect(try await PlainMedia.render(photos).count == 24)
    }

    @Test func aVeryShortPartBetweenTwoDissolves() async throws {
        let made = try await make()
        defer { made.remove() }
        var p = Project(name: "")
        p.clips = [PlainMedia.clip(made.red, from: 0, seconds: 0.5, of: 1), PlainMedia.clip(made.blue, from: 0.5, seconds: 0.25, of: 1),
                   PlainMedia.clip(made.red, from: 0.5, seconds: 0.5, of: 1)]
        for i in 1...2 { p.clips[i].trans = Dissolve.mode; p.clips[i].transDur = 1.2 }
        let frames = try await PlainMedia.render(p).map { $0[0] }
        #expect(frames.count == 30)
        // In the middle of the short part only it is seen.
        #expect(frames[15].b > 100 && frames[15].r < 40, "\(frames[15])")
        #expect(frames[5].b < 12 && frames[25].b < 12)
    }

    @Test func theLengthAndTheSoundStayTheSame() async throws {
        // A tone everywhere outside the part itself: any hidden sound would be heard.
        let first = try await PlainMedia.video(frames: 48, channel: 2, silence: 0.45...1.05)
        let second = try await PlainMedia.video(frames: 48, channel: 0, silence: 0.95...1.55)
        defer { for u in [first, second] { try? FileManager.default.removeItem(at: u) } }
        var p = Project(name: "")
        p.clips = [PlainMedia.clip(first, from: 0.5, seconds: 0.5, of: 2, hasAudio: true), PlainMedia.clip(second, from: 1, seconds: 0.5, of: 2, hasAudio: true)]
        let plain = try await CompositionBuilder.build(project: p, renderSize: CGSize(width: 320, height: 240), fps: 24, subtitles: nil)
        p.clips[1].trans = Dissolve.mode
        p.clips[1].transDur = 0.8
        let built = try await CompositionBuilder.build(project: p, renderSize: CGSize(width: 320, height: 240), fps: 24, subtitles: nil)
        #expect(built.asset.duration == plain.asset.duration)
        #expect(plain.asset.tracks(withMediaType: .video).count == 1 && built.asset.tracks(withMediaType: .video).count == 2)
        #expect(built.asset.tracks(withMediaType: .audio).count == 1)
        #expect(p.total == 1)

        let reader = try AVAssetReader(asset: built.asset)
        let sound = try #require(Exporter.soundOutput(built, project: p))
        reader.add(sound)
        try #require(reader.startReading())
        var peak = 0, count = 0
        while let s = sound.copyNextSampleBuffer() {
            guard let b = CMSampleBufferGetDataBuffer(s) else { continue }
            var part = [Int16](repeating: 0, count: CMBlockBufferGetDataLength(b) / 2)
            let bytes = part.count * 2
            part.withUnsafeMutableBytes { _ = CMBlockBufferCopyDataBytes(b, atOffset: 0, dataLength: bytes, destination: $0.baseAddress!) }
            peak = max(peak, part.map { abs(Int($0)) }.max() ?? 0)
            count += part.count
        }
        #expect(count > 48000, "no sound was read")
        #expect(peak < 200, "hidden sound is heard: \(peak) of 32767")
    }

    @Test func aProjectWithoutItIsBuiltAsBefore() async throws {
        let made = try await make()
        defer { made.remove() }
        var p = project(made, redFrom: 0, redSeconds: 0.5, blueFrom: 0.5, blueSeconds: 0.5, length: 0.5)
        for mode in Transitions.names.indices where mode != Dissolve.mode {
            p.clips[1].trans = mode
            // At the very beginning there is nothing to dissolve from.
            p.clips[0].trans = Dissolve.mode
            let built = try await CompositionBuilder.build(project: p, renderSize: CGSize(width: 320, height: 240), fps: 24, subtitles: nil)
            #expect(built.asset.tracks(withMediaType: .video).count == 1)
            let instructions = built.video.instructions.compactMap { $0 as? FrameInstruction }
            #expect(instructions.count == 2 && instructions.allSatisfy { $0.dissolve == nil && $0.requiredSourceTrackIDs?.count == 1 })
            #expect(instructions[0].main?.inMode == 0 && instructions[0].main?.outMode == mode && instructions[1].main?.inMode == mode)
        }
    }

    @Test func onlyADissolveNeedsANewComposition() throws {
        var p = Project(name: "")
        p.clips = [PlainMedia.clip(URL(filePath: "/a.mp4"), from: 0, seconds: 1, of: 2), PlainMedia.clip(URL(filePath: "/b.mp4"), from: 0, seconds: 1, of: 2)]
        let plain = p.compositionSignature()
        p.clips[1].trans = 1
        p.backdrop = Backdrop(kind: .blur)
        #expect(p.compositionSignature() == plain)
        p.clips[1].trans = Dissolve.mode
        let short = p.compositionSignature()
        #expect(short != plain)
        p.clips[1].transDur = 1.2
        #expect(p.compositionSignature() != short)
    }

    @Test func segmentsThatEndInsideTheDissolveEqualAnExportInOneGo() async throws {
        let made = try await make()
        let store = ExportJobStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent("job-\(UUID().uuidString)", isDirectory: true))
        defer { made.remove(); store.clear() }
        var p = project(made, redFrom: 0, redSeconds: 0.5, blueFrom: 0.5, blueSeconds: 0.5, length: 0.5)
        p.aspectIdx = 1
        p.backdrop = Backdrop(kind: .blur)
        var options = ExportOptions(quality: 480, fps: 24)
        options.subtitles = .none
        let whole = try await Exporter.export(project: p, style: StyleSettings(), options: options) { _ in }
        // Joints at frames 7 and 14: the transition goes from frame 6 to 18.
        let joined = try await SegmentedExporter.export(project: p, style: StyleSettings(), options: options, store: store, framesPerSegment: 7) { _ in }
        defer { for u in [whole, joined] { try? FileManager.default.removeItem(at: u) } }
        let a = try await PlainMedia.read(whole), b = try await PlainMedia.read(joined)
        #expect(a.count == 24 && b.count == 24)
        for (i, (x, y)) in zip(a, b).enumerated() {
            #expect(abs(x.r - y.r) < 6 && abs(x.b - y.b) < 6, "frame \(i): \(x) and \(y)")
        }
    }

    @MainActor @Test func oneUndoStepAndNoneForTheSameChoice() {
        let ed = Editor()
        ed.project = Project(name: "")
        ed.project.clips = [PlainMedia.clip(URL(filePath: "/a.mp4"), from: 0, seconds: 1, of: 2), PlainMedia.clip(URL(filePath: "/b.mp4"), from: 0, seconds: 1, of: 2)]
        ed.pos = 1.5
        ed.setTransition(Dissolve.mode, length: 0.8)
        ed.setTransition(Dissolve.mode, length: 0.8)
        #expect(ed.project.clips[1].trans == Dissolve.mode && ed.project.total == 2)
        ed.undo()
        #expect(ed.project.clips[1].trans == 0 && !ed.canUndo)
        ed.redo()
        #expect(ed.project.clips[1].trans == Dissolve.mode)
    }
}
