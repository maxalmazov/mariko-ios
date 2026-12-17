import CoreGraphics
import Foundation
import Testing
import os
@testable import Mariko

/// Frames for the film strip tests: counts calls, can block until a gate opens, can fail on chosen seconds.
final class FakeGenerator: FrameGenerating, Sendable {
    let calls = Counter()
    let gate: Gate?
    let failing: Set<Int>

    init(gate: Gate? = nil, failing: Set<Int> = []) {
        self.gate = gate
        self.failing = failing
    }

    func image(atSeconds seconds: Double) async throws -> CGImage {
        calls.increment()
        if let gate { await gate.wait() }
        if failing.contains(Int(seconds)) { throw CocoaError(.fileReadCorruptFile) }
        return TestMedia.tinyImage()
    }

    func cancelAll() {}
}

@MainActor
@Suite("Film strip")
struct FilmStripTests {
    private let url = URL(fileURLWithPath: "/dev/null")

    @Test func cacheStaysWithinItsLimit() async {
        var limits = FilmStrip.Limits()
        limits.frames = 5
        let gen = FakeGenerator()
        let strip = FilmStrip(limits: limits) { _ in gen }
        for s in 0..<12 {
            _ = strip.frame(file: "a", url: url, seconds: Double(s))
            await strip.waitUntilIdle()
        }
        #expect(strip.cachedFrameCount == 5)
        #expect(gen.calls.count == 12)
    }

    @Test func generatorsAreEvictedLeastRecentlyUsedFirst() async {
        var limits = FilmStrip.Limits()
        limits.generators = 2
        let made = Counter()
        let strip = FilmStrip(limits: limits) { _ in
            made.increment()
            return FakeGenerator()
        }
        for file in ["a", "b", "c"] {
            _ = strip.frame(file: file, url: url, seconds: 1)
            await strip.waitUntilIdle()
        }
        #expect(made.count == 3)
        #expect(strip.generatorCount == 2)
        // "a" was evicted: asking for it again makes a new generator.
        _ = strip.frame(file: "a", url: url, seconds: 2)
        await strip.waitUntilIdle()
        #expect(made.count == 4)
        #expect(strip.generatorCount == 2)
    }

    @Test func theSameFrameIsMadeOnce() async {
        let gate = Gate()
        let gen = FakeGenerator(gate: gate)
        let strip = FilmStrip { _ in gen }
        for _ in 0..<5 { _ = strip.frame(file: "a", url: url, seconds: 3) }
        #expect(strip.queuedCount == 0)
        gate.open()
        await strip.waitUntilIdle()
        #expect(gen.calls.count == 1)
        #expect(strip.frame(file: "a", url: url, seconds: 3) != nil)
    }

    @Test func failedFramesAreNotRetried() async {
        let gen = FakeGenerator(failing: [7])
        let strip = FilmStrip { _ in gen }
        _ = strip.frame(file: "a", url: url, seconds: 7)
        await strip.waitUntilIdle()
        _ = strip.frame(file: "a", url: url, seconds: 7)
        await strip.waitUntilIdle()
        #expect(gen.calls.count == 1)
    }

    @Test func resultsOfAnOldProjectAreDropped() async {
        let gate = Gate()
        let gen = FakeGenerator(gate: gate)
        let strip = FilmStrip { _ in gen }
        _ = strip.frame(file: "old", url: url, seconds: 1)
        _ = strip.frame(file: "old", url: url, seconds: 2)
        strip.beginSession(keeping: ["new"])
        #expect(strip.isIdle)
        gate.open()
        try? await Task.sleep(for: .milliseconds(100))
        #expect(strip.cachedFrameCount == 0)
        #expect(strip.generatorCount == 0)
    }

    @Test func framesOfKeptFilesSurviveAProjectSwitch() async {
        let strip = FilmStrip { _ in FakeGenerator() }
        _ = strip.frame(file: "keep", url: url, seconds: 1)
        _ = strip.frame(file: "drop", url: url, seconds: 1)
        await strip.waitUntilIdle()
        strip.beginSession(keeping: ["keep"])
        #expect(strip.cachedFrameCount == 1)
        #expect(strip.frame(file: "keep", url: url, seconds: 1) != nil)
    }

    @Test func memoryWarningKeepsOnlyRecentFrames() async {
        var limits = FilmStrip.Limits()
        limits.framesUnderPressure = 3
        let strip = FilmStrip(limits: limits) { _ in FakeGenerator() }
        for s in 0..<10 {
            _ = strip.frame(file: "a", url: url, seconds: Double(s))
            await strip.waitUntilIdle()
        }
        strip.trim()
        #expect(strip.cachedFrameCount == 3)
        #expect(strip.generatorCount == 0)
        // The newest frames are the ones kept.
        #expect(strip.frame(file: "a", url: url, seconds: 9) != nil)
    }
}

@Suite("GIF cache", .serialized)
struct GifCacheTests {
    private func makeGif(frames: Int = 20, side: Int = 64) throws -> String {
        let name = "test-\(UUID().uuidString).gif"
        try TestMedia.makeGif(count: frames, side: side, delay: 0.05, at: StickerStore.dir.appendingPathComponent(name))
        return name
    }

    private func remove(_ names: [String]) {
        for n in names { try? FileManager.default.removeItem(at: StickerStore.dir.appendingPathComponent(n)) }
    }

    @Test func concurrentRequestsDecodeOnce() throws {
        let name = try makeGif()
        defer { remove([name]) }
        GifStore.purge()
        let before = GifStore.decodeCount
        let results = OSAllocatedUnfairLock(initialState: 0)
        DispatchQueue.concurrentPerform(iterations: 8) { _ in
            if GifStore.frame(name, t: 0.3, waiting: true) != nil { results.withLock { $0 += 1 } }
        }
        #expect(results.withLock { $0 } == 8)
        #expect(GifStore.decodeCount - before == 1)
    }

    @Test func previewDoesNotWaitForDecoding() async throws {
        let name = try makeGif(frames: 60, side: 200)
        defer { remove([name]) }
        GifStore.purge()
        _ = GifStore.frame(name, t: 0, waiting: false)
        // It appears once the background decode is done.
        let deadline = Date().addingTimeInterval(10)
        while GifStore.frame(name, t: 0, waiting: false) == nil && Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(GifStore.frame(name, t: 0, waiting: false) != nil)
    }

    @Test func atMostTwoGifsStayDecoded() throws {
        let names = try (0..<3).map { _ in try makeGif() }
        defer { remove(names) }
        GifStore.purge()
        for n in names { #expect(GifStore.frame(n, t: 0, waiting: true) != nil) }
        #expect(GifStore.loadedCount == 2)
        #expect(GifStore.loadedBytes <= GifStore.budgetBytes)
    }

    @Test func memoryWarningFreesDecodedGifs() throws {
        let name = try makeGif()
        defer { remove([name]) }
        #expect(GifStore.frame(name, t: 0, waiting: true) != nil)
        GifStore.purge()
        #expect(GifStore.loadedCount == 0)
        // Still usable afterwards.
        #expect(GifStore.frame(name, t: 0, waiting: true) != nil)
    }

    @Test func brokenFileIsRefusedOnce() throws {
        let name = "broken-\(UUID().uuidString).gif"
        try Data("GIF89a nonsense".utf8).write(to: StickerStore.dir.appendingPathComponent(name))
        defer { remove([name]) }
        let before = GifStore.decodeCount
        #expect(GifStore.frame(name, t: 0, waiting: true) == nil)
        #expect(GifStore.frame(name, t: 0, waiting: true) == nil)
        #expect(GifStore.decodeCount - before == 1)
    }

    @Test func hugeFileIsRefusedBeforeDecoding() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("huge-\(UUID().uuidString).gif")
        FileManager.default.createFile(atPath: url.path, contents: Data("GIF89a".utf8))
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(GifStore.maxFileBytes + 1))
        try handle.close()
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(GifStore.decode(url) == nil)
    }
}
