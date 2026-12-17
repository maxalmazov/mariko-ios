import AVFoundation
import Foundation
import Testing
import os
@testable import Mariko

@Suite("Import transactions", .serialized)
struct ImportTransactionTests {
    @Test func successfulImportMovesTheFileAndCleansUp() async throws {
        let video = try await TestMedia.makeVideo()
        defer { try? FileManager.default.removeItem(at: video) }
        let staged = try ImportStaging.stage(copyOf: video)
        let clip = try await VideoImporter.prepare(staged: staged, name: "Video") { _, _ in }
        defer { try? FileManager.default.removeItem(at: MediaStore.url(for: clip.file)) }
        #expect(FileManager.default.fileExists(atPath: MediaStore.url(for: clip.file).path))
        #expect(!FileManager.default.fileExists(atPath: staged.deletingLastPathComponent().path))
        #expect(abs(clip.duration - 1) < 0.2)
        #expect(clip.dispW == 160 && clip.dispH == 120)
    }

    @Test func invalidMediaLeavesNothingBehind() async throws {
        let source = FileManager.default.temporaryDirectory.appendingPathComponent("bad-\(UUID().uuidString).mov")
        try Data(repeating: 7, count: 4096).write(to: source)
        defer { try? FileManager.default.removeItem(at: source) }
        let media = TestMedia.mediaFiles()
        let staged = try ImportStaging.stage(copyOf: source)
        await #expect(throws: ImportFailure.self) {
            _ = try await VideoImporter.prepare(staged: staged, name: "bad") { _, _ in }
        }
        #expect(!FileManager.default.fileExists(atPath: staged.deletingLastPathComponent().path))
        #expect(TestMedia.mediaFiles() == media)
    }

    @Test func failedConversionLeavesNothingBehind() async throws {
        let source = FileManager.default.temporaryDirectory.appendingPathComponent("bad-\(UUID().uuidString).avi")
        try Data("RIFF....AVI garbage".utf8).write(to: source)
        defer { try? FileManager.default.removeItem(at: source) }
        let media = TestMedia.mediaFiles()
        let staged = try ImportStaging.stage(copyOf: source)
        let failure = await #expect(throws: ImportFailure.self) {
            _ = try await VideoImporter.prepare(staged: staged, name: "bad.avi") { _, _ in }
        }
        #expect(failure?.log.contains("ffmpeg") == true)
        #expect(!FileManager.default.fileExists(atPath: staged.deletingLastPathComponent().path))
        #expect(TestMedia.mediaFiles() == media)
    }

    @Test func cancelledImportLeavesNothingBehind() async throws {
        let video = try await TestMedia.makeVideo()
        defer { try? FileManager.default.removeItem(at: video) }
        let media = TestMedia.mediaFiles()
        let staged = try ImportStaging.stage(copyOf: video)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await VideoImporter.prepare(staged: staged, name: "Video") { _, _ in }
        }
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(!FileManager.default.fileExists(atPath: staged.deletingLastPathComponent().path))
        #expect(TestMedia.mediaFiles() == media)
    }

    @Test func discardOnlyTouchesStagingFolders() throws {
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent("keep-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let file = outside.appendingPathComponent("x.mov")
        try Data("x".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: outside) }
        ImportStaging.discard(file)
        #expect(FileManager.default.fileExists(atPath: file.path))
    }
}

@Suite("Project persistence")
struct PersistenceTests {
    private func makeSaver() throws -> (ProjectSaver, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("projects-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return (ProjectSaver(directory: dir), dir)
    }

    private func project(named name: String, id: String = "p1") -> Project {
        var p = TestMedia.project(file: "a.mov", duration: 2)
        p.id = id
        p.name = name
        return p
    }

    private func savedName(_ dir: URL, id: String = "p1") throws -> String {
        let data = try Data(contentsOf: dir.appendingPathComponent(id).appendingPathComponent("project.json"))
        return try JSONDecoder().decode(Project.self, from: data).name
    }

    @Test func repeatedSavesKeepTheLatest() async throws {
        let (saver, dir) = try makeSaver()
        defer { try? FileManager.default.removeItem(at: dir) }
        for i in 1...5 { try await saver.save(project(named: "rev \(i)"), revision: i) }
        #expect(try savedName(dir) == "rev 5")
    }

    @Test func olderRevisionNeverOverwritesANewerOne() async throws {
        let (saver, dir) = try makeSaver()
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(try await saver.save(project(named: "new"), revision: 2) == .written)
        #expect(try await saver.save(project(named: "old"), revision: 1) == .stale)
        #expect(try savedName(dir) == "new")
    }

    @Test func concurrentSavesEndWithTheNewestRevision() async throws {
        let (saver, dir) = try makeSaver()
        defer { try? FileManager.default.removeItem(at: dir) }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for i in (1...30).shuffled() {
                let p = project(named: "rev \(i)")
                group.addTask { try await saver.save(p, revision: i) }
            }
            try await group.waitForAll()
        }
        #expect(try savedName(dir) == "rev 30")
        #expect(await saver.lastWrittenRevision(of: "p1") == 30)
    }

    @Test func aFailedWriteCanBeRetried() async throws {
        let (saver, dir) = try makeSaver()
        defer { try? FileManager.default.removeItem(at: dir) }
        // A file where the project folder should be makes the write fail.
        let blocker = dir.appendingPathComponent("p1")
        try Data("x".utf8).write(to: blocker)
        await #expect(throws: (any Error).self) { try await saver.save(project(named: "first"), revision: 1) }
        try FileManager.default.removeItem(at: blocker)
        #expect(try await saver.save(project(named: "second"), revision: 2) == .written)
        #expect(try savedName(dir) == "second")
    }

    @Test func projectsWithoutVideoAreNotSaved() async throws {
        let (saver, dir) = try makeSaver()
        defer { try? FileManager.default.removeItem(at: dir) }
        var p = Project(name: "Empty")
        p.id = "p1"
        #expect(try await saver.save(p, revision: 1) == .empty)
    }

    @Test func mediaInUseIncludesSoundAndWindows() {
        var p = TestMedia.project(file: "video.mov", duration: 2)
        p.audios = [AudioTrack(file: "music.m4a", name: "M", duration: 3)]
        p.overlays = [OverlayItem(file: "window.mov", name: "W", duration: 1, srcDuration: 1, dispW: 10, dispH: 10, hasAudio: false)]
        #expect(p.mediaFiles == ["video.mov", "music.m4a", "window.mov"])
        #expect(ProjectStore.usedMedia(extra: p).isSuperset(of: ["video.mov", "music.m4a", "window.mov"]))
    }
}

@Suite("Model download")
struct DownloadTests {
    private func file(bytes: Int) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("dl-\(UUID().uuidString)")
        try Data(repeating: 1, count: bytes).write(to: url)
        return url
    }

    @Test func incompleteDownloadIsRejected() throws {
        let url = try file(bytes: 100)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(throws: ModelStore.ModelError.self) { try ModelStore.validate(downloaded: url, expected: 200, minimum: 10) }
        #expect(throws: ModelStore.ModelError.self) { try ModelStore.validate(downloaded: url, expected: -1, minimum: 1000) }
        try ModelStore.validate(downloaded: url, expected: 100, minimum: 10)
        try ModelStore.validate(downloaded: url, expected: -1, minimum: 10)
    }

    @Test func installReplacesAtomically() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("models-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let dest = dir.appendingPathComponent("model.onnx")
        try ModelStore.install(try file(bytes: 10), as: dest)
        try ModelStore.install(try file(bytes: 20), as: dest)
        #expect((try FileManager.default.attributesOfItem(atPath: dest.path)[.size] as? Int) == 20)
        #expect(!FileManager.default.fileExists(atPath: dest.appendingPathExtension("partial").path))
    }

    @Test func simultaneousDownloadsShareOneRun() async throws {
        let flight = SingleFlight()
        let runs = Counter()
        let gate = Gate()
        async let first: Void = flight.run {
            runs.increment()
            await gate.wait()
        }
        try await Task.sleep(for: .milliseconds(50))
        async let second: Void = flight.run { runs.increment() }
        try await Task.sleep(for: .milliseconds(50))
        gate.open()
        _ = try await (first, second)
        #expect(runs.count == 1)
    }
}

@Suite("Audio processing")
struct AudioFxTests {
    @Test func moreChannelsThanPreparedDoNotCrashOrAllocate() {
        let fx = FxProcessor(kind: 3, gain: 1.5)
        fx.prepare(sampleRate: 48000, channels: 1)
        let frames = 256, channels = 4
        let data = UnsafeMutablePointer<Float>.allocate(capacity: frames * channels)
        defer { data.deallocate() }
        for i in 0..<(frames * channels) { data[i] = 0.25 }
        let abl = AudioBufferList.allocate(maximumBuffers: 1)
        defer { free(abl.unsafeMutablePointer) }
        abl[0] = AudioBuffer(mNumberChannels: UInt32(channels), mDataByteSize: UInt32(frames * channels * 4), mData: data)
        fx.process(abl, frames: frames, interleaved: true, channels: channels)
        // The prepared channel is processed, the others pass through untouched.
        #expect(data[0] != 0.25)
        #expect(data[channels - 1] == 0.25)
        #expect((0..<(frames * channels)).allSatisfy { data[$0].isFinite && abs(data[$0]) <= 1 })
    }

    @Test func neutralSettingsLeaveTheSoundAlone() {
        let fx = FxProcessor(kind: 0, gain: 1)
        fx.prepare(sampleRate: 44100, channels: 2)
        let data = UnsafeMutablePointer<Float>.allocate(capacity: 8)
        defer { data.deallocate() }
        for i in 0..<8 { data[i] = 0.5 }
        let abl = AudioBufferList.allocate(maximumBuffers: 1)
        defer { free(abl.unsafeMutablePointer) }
        abl[0] = AudioBuffer(mNumberChannels: 2, mDataByteSize: 32, mData: data)
        fx.process(abl, frames: 4, interleaved: true, channels: 2)
        #expect((0..<8).allSatisfy { data[$0] == 0.5 })
    }
}
