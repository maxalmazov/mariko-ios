import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Mariko

@Suite("Export settings")
struct ExportSettingsTests {
    private let size = CGSize(width: 1920, height: 1080)

    @Test func betterPictureMeansMoreBits() {
        let rates = (0..<3).map { Exporter.bitrate(for: size, fps: 30, compression: $0) }
        #expect(rates == rates.sorted())
        #expect(rates[0] < rates[2])
        let double = Exporter.bitrate(for: size, fps: 60, compression: 1) - 2 * Exporter.bitrate(for: size, fps: 30, compression: 1)
        #expect(abs(double) <= 2)
    }

    @Test func compressionLevelIsClamped() {
        #expect(Exporter.bitrate(for: size, fps: 30, compression: 99) == Exporter.bitrate(for: size, fps: 30, compression: 2))
        #expect(Exporter.bitrate(for: CGSize(width: 2, height: 2), fps: 1, compression: 0) == 500_000)
    }

    @Test func fileSizeEstimate() {
        let bytes = Exporter.estimatedBytes(size: size, fps: 30, compression: 1, duration: 60)
        // 1080p30 normal is about 5.6 Mbit/s: around 40-45 MB per minute.
        #expect(bytes > 35_000_000 && bytes < 50_000_000)
        #expect(Exporter.estimatedBytes(size: size, fps: 30, compression: 1, duration: 0) == 0)
    }

    @Test func everyCompressionLevelHasATranslation() {
        for name in Exporter.compressionNames { #expect(localized(name) != name) }
    }
}

@Suite("Disk space and cleaning")
struct StorageTests {
    @Test func spaceCheckKeepsAReserve() throws {
        try DiskSpace.require(100, available: 1_000_000_000)
        #expect(throws: DiskSpace.NotEnoughSpace.self) { try DiskSpace.require(900_000_000, available: 1_000_000_000) }
        #expect(throws: DiskSpace.NotEnoughSpace.self) { try DiskSpace.require(0, available: 100_000_000) }
    }

    @Test func spaceErrorExplainsTheNumbers() {
        let error = DiskSpace.NotEnoughSpace(needed: 3_000_000_000, available: 1_000_000_000)
        #expect(error.errorDescription?.isEmpty == false)
    }

    @Test func phoneReportsFreeSpace() {
        #expect(DiskSpace.available > 0)
    }

    @Test func onlyOldFilesAreRemoved() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("hk-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let old = dir.appendingPathComponent("old.log"), fresh = dir.appendingPathComponent("fresh.log"), other = dir.appendingPathComponent("keep.txt")
        for url in [old, fresh, other] { try Data("x".utf8).write(to: url) }
        let twoDaysAgo = Date().addingTimeInterval(-2 * 24 * 3600)
        try FileManager.default.setAttributes([.modificationDate: twoDaysAgo], ofItemAtPath: old.path)
        try FileManager.default.setAttributes([.modificationDate: twoDaysAgo], ofItemAtPath: other.path)
        let removed = Housekeeping.removeFiles(in: dir, olderThan: Housekeeping.maximumLogAge) { $0.pathExtension == "log" }
        #expect(removed == 1)
        #expect(!FileManager.default.fileExists(atPath: old.path))
        #expect(FileManager.default.fileExists(atPath: fresh.path))
        #expect(FileManager.default.fileExists(atPath: other.path))
    }

    @Test func ffmpegLogsHaveTheirOwnFolder() {
        #expect(FileManager.default.fileExists(atPath: FFmpegRunner.logDirectory.path))
    }
}

@Suite("GIF memory")
struct GifTests {
    @Test func framesAreThinnedToTheLimit() {
        #expect(GifStore.keptIndices(count: 30, limit: 90) == Array(0..<30))
        let kept = GifStore.keptIndices(count: 300, limit: 90)
        #expect(kept.count <= 90)
        #expect(kept.first == 0)
        #expect(GifStore.keptIndices(count: 0, limit: 90).isEmpty)
    }

    /// A GIF with `count` frames of `side` px, each shown for `delay` seconds.
    private func makeGif(count: Int, side: Int, delay: Double) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("test-\(UUID().uuidString).gif")
        let dest = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, count, nil))
        let ctx = try #require(CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        for i in 0..<count {
            ctx.setFillColor(CGColor(red: Double(i % 7) / 7, green: 0.5, blue: 0.2, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
            let props = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delay]] as CFDictionary
            CGImageDestinationAddImage(dest, try #require(ctx.makeImage()), props)
        }
        #expect(CGImageDestinationFinalize(dest))
        return url
    }

    @Test func longGifStaysSmallAndKeepsItsTiming() throws {
        let url = try makeGif(count: 200, side: 800, delay: 0.05)
        defer { try? FileManager.default.removeItem(at: url) }
        let gif = try #require(GifStore.decode(url))
        #expect(gif.frames.count <= GifStore.maxFrames)
        #expect(gif.frames.allSatisfy { max($0.width, $0.height) <= GifStore.maxSide })
        #expect(abs(gif.total - 10) < 0.2)
        #expect(gif.bytes < 40 * 1024 * 1024)
    }
}

@Suite("Own fonts")
struct FontStoreTests {
    @Test func notAFontIsRejected() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("fake-\(UUID().uuidString).ttf")
        try Data("not a font".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(throws: FontStore.InstallError.self) { try FontStore.install(from: url) }
    }

    @Test func bundledFontCanBeInstalledAndRemoved() throws {
        let source = try #require(Bundle.main.url(forResource: "Onest-Regular", withExtension: "ttf"))
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent("MyFont-\(UUID().uuidString.prefix(6)).ttf")
        try FileManager.default.copyItem(at: source, to: copy)
        defer { try? FileManager.default.removeItem(at: copy) }
        let font = try FontStore.install(from: copy)
        #expect(font.family.hasPrefix("asset:"))
        #expect(FontStore.installed().contains(font))
        FontStore.remove(font)
        #expect(!FontStore.installed().contains(font))
    }
}
