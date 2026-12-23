import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Mariko

/// A JPEG of one color with an EXIF orientation.
private func makePhoto(width: Int, height: Int, red: CGFloat = 0, green: CGFloat = 1, blue: CGFloat = 0,
                       orientation: Int = 1, in dir: URL = FileManager.default.temporaryDirectory) throws -> URL {
    let ctx = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    ctx.setFillColor(CGColor(red: red, green: green, blue: blue, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let image = try #require(ctx.makeImage())
    let url = dir.appendingPathComponent("photo-\(UUID().uuidString).jpg")
    let dest = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(dest, image, [kCGImagePropertyOrientation: orientation, kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
    #expect(CGImageDestinationFinalize(dest))
    return url
}

/// Average color of the middle of a frame of the video at `seconds`.
private func centerColor(_ url: URL, at seconds: Double) async throws -> (r: Double, g: Double, b: Double) {
    let gen = AVAssetImageGenerator(asset: AVURLAsset(url: url))
    gen.requestedTimeToleranceBefore = .zero
    gen.requestedTimeToleranceAfter = .zero
    let img = try await gen.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image
    let ctx = try #require(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                     space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    let w = CGFloat(img.width), h = CGFloat(img.height)
    ctx.draw(try #require(img.cropping(to: CGRect(x: w / 2 - 4, y: h / 2 - 4, width: 8, height: 8))), in: CGRect(x: 0, y: 0, width: 1, height: 1))
    let p = try #require(ctx.data).assumingMemoryBound(to: UInt8.self)
    return (Double(p[0]) / 255, Double(p[1]) / 255, Double(p[2]) / 255)
}

@Suite("Photo parts")
struct PhotoModelTests {
    @Test func oldClipsAreVideos() throws {
        let json = #"{"file": "a.mp4", "duration": 2, "srcDuration": 2, "dispW": 160, "dispH": 120}"#
        let c = try JSONDecoder().decode(Clip.self, from: Data(json.utf8))
        #expect(!c.isPhoto)
        #expect(c.keys.isEmpty)
        #expect(c.photoFill)
        #expect(c.photoMotion == 0)
    }

    @Test func photoFieldsSurviveSaving() throws {
        var c = PhotoImporter.makeClip(file: "p.jpg", name: "P", size: CGSize(width: 400, height: 300))
        c.photoFill = false
        c.photoMotionDuration = 2
        let back = try JSONDecoder().decode(Clip.self, from: JSONEncoder().encode(c))
        #expect(back == c)
        #expect(back.isPhoto && !back.hasAudio)
    }

    @Test func photoCanBeTrimmedBothWays() {
        var c = PhotoImporter.makeClip(file: "p.jpg", name: "P", size: CGSize(width: 400, height: 300))
        c.trim(srcStart: c.srcStart - 10, duration: 14)
        #expect(abs(c.duration - 14) < 0.001)
        #expect(c.srcStart > 0)
    }

    @Test func speedDoesNotApplyToPhotos() {
        var c = PhotoImporter.makeClip(file: "p.jpg", name: "P", size: CGSize(width: 400, height: 300))
        c.setSpeed(2)
        #expect(c.speed == 1)
        #expect(c.duration == PhotoImporter.defaultDuration)
    }

    /// Both halves of a split photo must show exactly what the whole photo showed at the same moment.
    @Test(arguments: [1, 2, 3], [0.7, 2.0, 3.6])
    func splittingInsideAMotionContinuesIt(kind: Int, cut: Double) {
        var c = PhotoImporter.makeClip(file: "p.jpg", name: "P", size: CGSize(width: 400, height: 300))
        c.photoMotion = kind
        c.keys = PhotoMotion.keys(kind: kind, duration: 4)
        let whole = c.keys
        let tail = c.split(at: cut)
        #expect(tail.isPhoto)
        for t in stride(from: 0.0, through: 4.0, by: 0.05) {
            let expected = PhotoMotion.state(of: whole, at: t)
            let shown = t <= cut ? PhotoMotion.state(of: c.keys, at: t) : PhotoMotion.state(of: tail.keys, at: t - cut)
            #expect(abs(shown.scale - expected.scale) < 1e-9)
            #expect(abs(shown.cx - expected.cx) < 1e-9)
        }
    }

    @Test func splittingAfterTheMotionKeepsTheReachedView() {
        var c = PhotoImporter.makeClip(file: "p.jpg", name: "P", size: CGSize(width: 400, height: 300))
        c.keys = PhotoMotion.keys(kind: 1, duration: 1.5)
        let tail = c.split(at: 2)
        #expect(abs(PhotoMotion.state(of: tail.keys, at: 0.5).scale - PhotoMotion.maxZoom) < 1e-9)
    }

    @Test func splittingTwiceStillContinuesTheMotion() {
        var c = PhotoImporter.makeClip(file: "p.jpg", name: "P", size: CGSize(width: 400, height: 300))
        let whole = c.keys
        var second = c.split(at: 1)
        let third = second.split(at: 1.5)
        #expect(abs(PhotoMotion.state(of: second.keys, at: 1).scale - PhotoMotion.state(of: whole, at: 2).scale) < 1e-9)
        #expect(abs(PhotoMotion.state(of: third.keys, at: 1).scale - PhotoMotion.state(of: whole, at: 3.5).scale) < 1e-9)
    }

    @MainActor
    @Test func trimmingASplitPhotoDoesNotRestartItsMotion() {
        let ed = Editor()
        var c = PhotoImporter.makeClip(file: "p.jpg", name: "P", size: CGSize(width: 400, height: 300))
        let whole = c.keys
        let tail = c.split(at: 2)
        ed.project.clips = [c, tail]
        ed.trimClip(1, original: tail, srcStart: tail.srcStart + 0.5, duration: 1.5)
        #expect(abs(PhotoMotion.state(of: ed.project.clips[1].keys, at: 0.5).scale - PhotoMotion.state(of: whole, at: 3).scale) < 1e-9)
    }

    @Test(arguments: 0..<4)
    func presetsStartAndEndWithinTheZoomRange(kind: Int) {
        let keys = PhotoMotion.keys(kind: kind, duration: 4)
        for t in stride(from: 0.0, through: 5.0, by: 0.5) {
            let s = PhotoMotion.state(of: keys, at: t)
            #expect(s.scale >= 1 && s.scale <= PhotoMotion.maxZoom + 0.001)
        }
        if kind == 1 {
            #expect(PhotoMotion.state(of: keys, at: 0).scale < PhotoMotion.state(of: keys, at: 4).scale)
        }
        if kind == 2 {
            #expect(PhotoMotion.state(of: keys, at: 0).scale > PhotoMotion.state(of: keys, at: 4).scale)
        }
    }

    @Test func visibleRectStaysInsideThePhoto() {
        let size = CGSize(width: 400, height: 300)
        for cx in [0.0, 0.3, 1.0] {
            for z in [1.0, 1.25, 3] {
                let r = PhotoMotion.visibleRect(imageSize: size, zoom: z, cx: cx, cy: 0.5)
                #expect(r.minX >= -0.001 && r.maxX <= 400.001 && r.minY >= -0.001 && r.maxY <= 300.001)
                #expect(abs(r.width - 400 / z) < 0.01)
            }
        }
        #expect(PhotoMotion.visibleRect(imageSize: size, zoom: 1, cx: 0.5, cy: 0.5) == CGRect(origin: .zero, size: size))
    }

    @Test func fillCoversAndFitShowsAll() {
        let photo = CGSize(width: 400, height: 100)
        let frame = CGSize(width: 100, height: 100)
        #expect(PhotoMotion.scale(source: photo, canvas: frame, fill: true) == 1)
        #expect(PhotoMotion.scale(source: photo, canvas: frame, fill: false) == 0.25)
    }
}

@Suite("Photo files", .serialized)
struct PhotoFileTests {
    @Test func orientationIsApplied() throws {
        let url = try makePhoto(width: 200, height: 100, orientation: 6)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(PhotoCache.orientedSize(of: url) == CGSize(width: 100, height: 200))
        let img = try #require(PhotoCache.decode(url, maxSide: 1000))
        #expect(img.width == 100 && img.height == 200)
    }

    @Test func bigPhotosAreReduced() throws {
        let url = try makePhoto(width: 1600, height: 800)
        defer { try? FileManager.default.removeItem(at: url) }
        let img = try #require(PhotoCache.decode(url, maxSide: 400))
        #expect(max(img.width, img.height) <= 400)
    }

    @Test func cacheIsBounded() throws {
        PhotoCache.purge()
        var urls: [URL] = []
        defer { urls.forEach { try? FileManager.default.removeItem(at: $0) } }
        for _ in 0..<(PhotoCache.capacity + 3) {
            let url = try makePhoto(width: 40, height: 40)
            urls.append(url)
            #expect(PhotoCache.image(url, maxSide: 40) != nil)
        }
        #expect(PhotoCache.count == PhotoCache.capacity)
        PhotoCache.purge()
        #expect(PhotoCache.count == 0)
    }

    @Test func importMovesThePhotoIntoTheMediaFolder() throws {
        let src = try makePhoto(width: 300, height: 200)
        defer { try? FileManager.default.removeItem(at: src) }
        let staged = try ImportStaging.stage(copyOf: src)
        let clip = try PhotoImporter.prepare(staged: staged, name: "P")
        defer { MediaStore.discard([clip.file]) }
        #expect(clip.isPhoto)
        #expect(clip.dispW == 300 && clip.dispH == 200)
        #expect(FileManager.default.fileExists(atPath: clip.url.path))
        #expect(!FileManager.default.fileExists(atPath: staged.path))
    }

    @Test func notAPhotoIsRefusedAndCleanedUp() throws {
        let src = FileManager.default.temporaryDirectory.appendingPathComponent("fake-\(UUID().uuidString).jpg")
        try Data("not an image".utf8).write(to: src)
        defer { try? FileManager.default.removeItem(at: src) }
        let staged = try ImportStaging.stage(copyOf: src)
        let before = TestMedia.mediaFiles()
        #expect(throws: PhotoImporter.ImportError.self) { _ = try PhotoImporter.prepare(staged: staged, name: "P") }
        #expect(TestMedia.mediaFiles() == before)
        #expect(!FileManager.default.fileExists(atPath: staged.path))
    }

    @Test func fileTypeTellsPhotosFromVideos() {
        #expect(PhotoCache.isPhoto("a.jpg"))
        #expect(PhotoCache.isPhoto("a.HEIC"))
        #expect(!PhotoCache.isPhoto("a.mp4"))
    }
}

@Suite("Photo export", .serialized)
struct PhotoExportTests {
    private func photoClip(width: Int, height: Int, red: CGFloat, green: CGFloat, blue: CGFloat, seconds: Double) throws -> Clip {
        let url = try makePhoto(width: width, height: height, red: red, green: green, blue: blue, in: MediaStore.dir)
        var c = PhotoImporter.makeClip(file: url.lastPathComponent, name: "P", size: CGSize(width: width, height: height))
        c.duration = seconds
        c.photoMotion = 0
        c.keys = []
        return c
    }

    @Test func videoThenPhotoExportsBoth() async throws {
        let video = try await TestMedia.makeVideo(seconds: 1, in: MediaStore.dir)
        defer { try? FileManager.default.removeItem(at: video) }
        var p = TestMedia.project(file: video.lastPathComponent, duration: 1)
        let photo = try photoClip(width: 320, height: 240, red: 0, green: 1, blue: 0, seconds: 1.5)
        defer { MediaStore.discard([photo.file]) }
        p.clips.append(photo)
        let url = try await Exporter.export(project: p, style: StyleSettings(), options: ExportOptions(quality: 480, fps: 24)) { _ in }
        defer { try? FileManager.default.removeItem(at: url) }
        let duration = try await AVURLAsset(url: url).load(.duration).seconds
        #expect(abs(duration - 2.5) < 0.15)
        let c = try await centerColor(url, at: 1.8)
        #expect(c.g > 0.7 && c.r < 0.3 && c.b < 0.3)
    }

    @Test func photoOnlyProjectExports() async throws {
        let photo = try photoClip(width: 320, height: 240, red: 1, green: 0, blue: 0, seconds: 2)
        defer { MediaStore.discard([photo.file]) }
        var p = Project(name: "Photos")
        p.clips = [photo]
        let url = try await Exporter.export(project: p, style: StyleSettings(), options: ExportOptions(quality: 480, fps: 24)) { _ in }
        defer { try? FileManager.default.removeItem(at: url) }
        let duration = try await AVURLAsset(url: url).load(.duration).seconds
        #expect(abs(duration - 2) < 0.15)
        let c = try await centerColor(url, at: 1)
        #expect(c.r > 0.7 && c.g < 0.3)
    }

    @Test func fitLeavesBarsAndFillDoesNot() async throws {
        // A wide photo in a 4:3 frame: fitting leaves black above and below, filling covers it.
        for fill in [true, false] {
            var photo = try photoClip(width: 800, height: 200, red: 0, green: 0, blue: 1, seconds: 1)
            defer { MediaStore.discard([photo.file]) }
            photo.photoFill = fill
            let video = try await TestMedia.makeVideo(seconds: 0.5, in: MediaStore.dir)
            defer { try? FileManager.default.removeItem(at: video) }
            var p = TestMedia.project(file: video.lastPathComponent, duration: 0.5)
            p.clips.append(photo)
            let url = try await Exporter.export(project: p, style: StyleSettings(), options: ExportOptions(quality: 480, fps: 24)) { _ in }
            defer { try? FileManager.default.removeItem(at: url) }
            let gen = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            gen.requestedTimeToleranceBefore = .zero
            gen.requestedTimeToleranceAfter = .zero
            let img = try await gen.image(at: CMTime(seconds: 1, preferredTimescale: 600)).image
            let top = try #require(img.cropping(to: CGRect(x: img.width / 2, y: 2, width: 2, height: 2)))
            let ctx = try #require(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            ctx.draw(top, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            let blue = Double(try #require(ctx.data).assumingMemoryBound(to: UInt8.self)[2]) / 255
            if fill { #expect(blue > 0.6) } else { #expect(blue < 0.3) }
        }
    }

    @Test func photosAreNotSentToRecognition() async throws {
        let photo = try photoClip(width: 100, height: 100, red: 1, green: 1, blue: 1, seconds: 1)
        defer { MediaStore.discard([photo.file]) }
        var p = Project(name: "P")
        p.clips = [photo]
        // No speech intervals and no audio for a photo.
        #expect(Ducking.speechIntervals(in: p).isEmpty)
        #expect(!photo.hasAudio)
    }
}
