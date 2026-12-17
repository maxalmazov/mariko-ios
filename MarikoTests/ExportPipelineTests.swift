import AVFoundation
import Foundation
import Testing
import os
@testable import Mariko

/// A source that hands out `count` numbered samples.
final class FakeSource: SampleSource, @unchecked Sendable {
    private let lock = NSLock()
    private var next = 0
    let count: Int
    init(count: Int) { self.count = count }
    func nextSample() -> Int? {
        lock.lock()
        defer { lock.unlock() }
        guard next < count else { return nil }
        next += 1
        return next
    }
    func seconds(of sample: Int) -> Double { Double(sample) }
}

/// A sink that accepts samples until `failAt`, optionally never calling back or reporting a failed writer.
final class FakeSink: SampleSink, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var appended: [Int] = []
    private(set) var finishedMarked = false
    let failAt: Int?
    let callsBack: Bool
    let writerFailed: Bool

    init(failAt: Int? = nil, callsBack: Bool = true, writerFailed: Bool = false) {
        self.failAt = failAt
        self.callsBack = callsBack
        self.writerFailed = writerFailed
    }

    var isReadyForMoreMediaData: Bool { true }
    var hasFailed: Bool { writerFailed }
    func append(_ sample: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if let failAt, sample >= failAt { return false }
        appended.append(sample)
        return true
    }
    func markAsFinished() {
        lock.lock()
        finishedMarked = true
        lock.unlock()
    }
    func whenReady(on queue: DispatchQueue, _ block: @escaping @Sendable () -> Void) {
        if callsBack { queue.async(execute: block) }
    }
}

@Suite("Export: moving samples")
struct DrainTests {
    @Test func endOfStreamFinishesTheInput() async {
        let sink = FakeSink()
        let outcome = await drain(FakeSource(count: 5), into: sink, label: "t", isCancelled: { false }, onTime: { _ in })
        #expect(outcome == .finished)
        #expect(sink.appended == [1, 2, 3, 4, 5])
        #expect(sink.finishedMarked)
    }

    @Test func refusedSampleIsAFailureNotTheEnd() async {
        let sink = FakeSink(failAt: 3)
        let outcome = await drain(FakeSource(count: 10), into: sink, label: "t", isCancelled: { false }, onTime: { _ in })
        #expect(outcome == .appendFailed)
        #expect(sink.appended == [1, 2])
        // A failed input is not marked finished as if the stream had ended.
        #expect(!sink.finishedMarked)
    }

    @Test func cancellationStopsTheStream() async {
        let sink = FakeSink()
        let outcome = await drain(FakeSource(count: 1000), into: sink, label: "t", isCancelled: { true }, onTime: { _ in })
        #expect(outcome == .cancelled)
        #expect(!sink.finishedMarked)
    }

    @Test func failedWriterWithoutCallbacksDoesNotHang() async {
        let sink = FakeSink(callsBack: false, writerFailed: true)
        let outcome = await drain(FakeSource(count: 5), into: sink, label: "t", isCancelled: { false }, onTime: { _ in })
        #expect(outcome == .appendFailed)
    }

    @Test func silentSinkEndsAsStalled() async {
        let sink = FakeSink(callsBack: false)
        let outcome = await drain(FakeSource(count: 5), into: sink, label: "t", stallTimeout: 0.3, isCancelled: { false }, onTime: { _ in })
        #expect(outcome == .stalled)
    }

    @Test func progressFollowsTheSamples() async {
        let last = OSAllocatedUnfairLock(initialState: 0.0)
        _ = await drain(FakeSource(count: 4), into: FakeSink(), label: "t", isCancelled: { false }, onTime: { t in last.withLock { $0 = t } })
        #expect(last.withLock { $0 } == 4)
    }
}

@Suite("Export: files", .serialized)
struct ExportFileTests {
    private func makeProject(seconds: Double = 1) async throws -> (Project, URL) {
        let video = try await TestMedia.makeVideo(seconds: seconds, in: MediaStore.dir)
        return (TestMedia.project(file: video.lastPathComponent, duration: seconds), video)
    }

    @Test func exportProducesAPlayableFile() async throws {
        let (project, video) = try await makeProject()
        defer { try? FileManager.default.removeItem(at: video) }
        let url = try await Exporter.export(project: project, style: StyleSettings(), quality: 480, fps: 24) { _ in }
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(FileManager.default.fileExists(atPath: url.path))
        let duration = try await AVURLAsset(url: url).load(.duration).seconds
        #expect(abs(duration - 1) < 0.2)
        #expect(!(try await AVURLAsset(url: url).loadTracks(withMediaType: .video)).isEmpty)
    }

    @Test func emptyProjectIsRefused() async {
        await #expect(throws: Exporter.ExportError.emptyProject) {
            _ = try await Exporter.export(project: Project(name: "Empty"), style: StyleSettings(), quality: 480, fps: 24) { _ in }
        }
    }

    @Test func concurrentExportsUseTheirOwnFiles() async throws {
        let (project, video) = try await makeProject()
        defer { try? FileManager.default.removeItem(at: video) }
        async let a = Exporter.export(project: project, style: StyleSettings(), quality: 480, fps: 24) { _ in }
        async let b = Exporter.export(project: project, style: StyleSettings(), quality: 480, fps: 24) { _ in }
        let (first, second) = try await (a, b)
        defer {
            try? FileManager.default.removeItem(at: first)
            try? FileManager.default.removeItem(at: second)
        }
        #expect(first != second)
        #expect(FileManager.default.fileExists(atPath: first.path))
        #expect(FileManager.default.fileExists(atPath: second.path))
    }

    @Test func cancelledExportLeavesNoFile() async throws {
        let (project, video) = try await makeProject(seconds: 3)
        defer { try? FileManager.default.removeItem(at: video) }
        let before = TestMedia.exportFiles()
        let task = Task { try await Exporter.export(project: project, style: StyleSettings(), quality: 480, fps: 24) { _ in } }
        task.cancel()
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(TestMedia.exportFiles().subtracting(before).isEmpty)
    }

    @Test func unreadableSourceFailsWithoutLeftovers() async throws {
        let bad = MediaStore.url(for: "broken-\(UUID().uuidString).mp4")
        try Data("not a video".utf8).write(to: bad)
        defer { try? FileManager.default.removeItem(at: bad) }
        let before = TestMedia.exportFiles()
        await #expect(throws: (any Error).self) {
            _ = try await Exporter.export(project: TestMedia.project(file: bad.lastPathComponent, duration: 1),
                                          style: StyleSettings(), quality: 480, fps: 24) { _ in }
        }
        #expect(TestMedia.exportFiles().subtracting(before).isEmpty)
    }
}
