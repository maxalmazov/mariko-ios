import AVFoundation
import Foundation
import Testing
@testable import Mariko

// MARK: - Waveforms

@Suite("Waveform data")
struct WaveformDataTests {
    @Test func levelsHalveUntilSmall() {
        let d = WaveformData(base: [UInt8](repeating: 10, count: 1000))
        #expect(d.levels[0].count == 1000)
        #expect(d.levels[1].count == 500)
        #expect(d.levels.last!.count <= 64)
        #expect(abs(d.duration - 5) < 1e-9)
    }

    @Test func coarserLevelsKeepThePeaks() {
        var base = [UInt8](repeating: 0, count: 800)
        base[333] = 200
        let d = WaveformData(base: base)
        for level in d.levels { #expect(level.max() == 200) }
    }

    @Test func peaksAreTheLoudestOfEachBucket() {
        var base = [UInt8](repeating: 0, count: 400) // 2 s
        base[50] = 255 // 0.25 s
        base[300] = 128 // 1.5 s
        let d = WaveformData(base: base)
        let p = d.peaks(from: 0, to: 2, count: 4)
        #expect(p.count == 4)
        #expect(p[0] == 1)
        #expect(p[1] == 0)
        #expect(abs(p[3] - 128 / 255) < 0.001)
    }

    @Test func zoomedOutViewsReadFewValues() {
        // An hour at 200 values a second; a 300-pixel view still finds the single loud moment.
        var base = [UInt8](repeating: 3, count: 720_000)
        base[400_000] = 250
        let d = WaveformData(base: base)
        let p = d.peaks(from: 0, to: 3600, count: 300)
        #expect(p.count == 300)
        #expect(p.max()! > 0.95)
    }

    @Test func emptyAndOutOfRangeAreSafe() {
        let d = WaveformData(base: [])
        #expect(d.peaks(from: 0, to: 1, count: 10).allSatisfy { $0 == 0 })
        let e = WaveformData(base: [100, 100])
        #expect(e.peaks(from: 5, to: 6, count: 3) == [0, 0, 0])
        #expect(e.peaks(from: 1, to: 0, count: 3).isEmpty)
    }

    @Test func soundFileGivesAWaveform() async throws {
        let url = try TestMedia.makeAudio(seconds: 2)
        defer { try? FileManager.default.removeItem(at: url) }
        let d = try await WaveformBuilder.build(url: url)
        #expect(abs(d.duration - 2) < 0.05)
        #expect((d.levels[0].max() ?? 0) > 50)
    }

    @Test func videoWithoutSoundGivesAnEmptyWaveform() async throws {
        let url = try await TestMedia.makeVideo(seconds: 1)
        defer { try? FileManager.default.removeItem(at: url) }
        let d = try await WaveformBuilder.build(url: url)
        #expect(d.levels[0].isEmpty)
    }
}

/// Counts builds, for the store tests.
private final class BuildCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func add() { lock.withLock { n += 1 } }
    var count: Int { lock.withLock { n } }
}

@MainActor
@Suite("Waveform store", .serialized)
struct WaveformStoreTests {
    private func tempDir() -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("waves-\(UUID().uuidString)", isDirectory: true)
        return d
    }

    @Test func buildsOnceAndKeepsOnDisk() async throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let counter = BuildCounter()
        let build: @Sendable (URL) async throws -> WaveformData = { _ in
            counter.add()
            return WaveformData(base: [UInt8](repeating: 77, count: 400))
        }
        let store = WaveformStore(directory: dir, build: build)
        let url = URL(fileURLWithPath: "/dev/null")
        #expect(store.data(file: "a.mp4", url: url) == nil)
        #expect(store.data(file: "a.mp4", url: url) == nil) // asked twice while queued: one job
        await store.waitUntilIdle()
        #expect(store.data(file: "a.mp4", url: url)?.levels[0].count == 400)
        #expect(counter.count == 1)
        // A new store (app restart) reads the disk copy instead of decoding again.
        let again = WaveformStore(directory: dir, build: build)
        _ = again.data(file: "a.mp4", url: url)
        await again.waitUntilIdle()
        #expect(again.data(file: "a.mp4", url: url)?.levels[0].first == 77)
        #expect(counter.count == 1)
    }

    @Test func memoryStaysWithinBudget() async throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = WaveformStore(memoryBudget: 5000, directory: dir) { _ in WaveformData(base: [UInt8](repeating: 1, count: 2000)) }
        for k in 0..<6 {
            _ = store.data(file: "f\(k)", url: URL(fileURLWithPath: "/dev/null"))
            await store.waitUntilIdle()
        }
        #expect(store.cachedBytes <= 5000)
        store.purge()
        #expect(store.cachedBytes == 0)
    }

    @Test func failuresAreNotRetriedAgainAndAgain() async throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let counter = BuildCounter()
        let store = WaveformStore(directory: dir) { _ in
            counter.add()
            throw CocoaError(.fileReadCorruptFile)
        }
        for _ in 0..<3 {
            _ = store.data(file: "bad", url: URL(fileURLWithPath: "/dev/null"))
            await store.waitUntilIdle()
        }
        #expect(counter.count == 1)
    }

    @Test func cancelAllStopsPendingWork() async throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let counter = BuildCounter()
        let store = WaveformStore(directory: dir) { _ in
            try await Task.sleep(for: .seconds(5))
            counter.add()
            return WaveformData(base: [1])
        }
        for k in 0..<4 { _ = store.data(file: "s\(k)", url: URL(fileURLWithPath: "/dev/null")) }
        store.cancelAll()
        #expect(store.isIdle)
        try await Task.sleep(for: .milliseconds(100))
        #expect(counter.count == 0)
    }

    @Test func unusedDiskCopiesAreRemoved() async throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = WaveformStore(directory: dir) { _ in WaveformData(base: [5, 5]) }
        for f in ["keep.mp4", "drop.mp4"] {
            _ = store.data(file: f, url: URL(fileURLWithPath: "/dev/null"))
            await store.waitUntilIdle()
        }
        store.removeDiskCopies(except: ["keep.mp4"])
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(names.count == 1)
        #expect(names.first?.hasPrefix("keep.mp4") == true)
    }
}

// MARK: - Speech marks

@Suite("Speech marks")
struct SpeechMarksTests {
    private func project() -> Project {
        var p = TestMedia.project(file: "x.mp4", duration: 10)
        p.clips[0].cues = [
            Cue(start: 0.5, end: 2.0, text: "hello there", wordStarts: [0.5, 1.0]),
            Cue(start: 4.0, end: 5.0, text: "umm right", wordStarts: [4.0, 4.5]),
        ]
        return p
    }

    @Test func speechPausesAndFillersComeFromWordTimings() {
        let m = SpeechMarks.make(for: project(), pauseThreshold: 1)
        #expect(m.speech.count >= 2)
        #expect(m.pauses.count == 1)
        #expect(m.pauses[0].lowerBound < 2 && m.pauses[0].upperBound == 4)
        #expect(m.fillers.count == 1)
        #expect(m.fillers[0].time.lowerBound == 4)
    }

    @Test func shortGapsAreNotPauses() {
        #expect(SpeechMarks.make(for: project(), pauseThreshold: 3).pauses.isEmpty)
    }

    @Test func secondPartIsOffsetOnTheTimeline() {
        var p = project()
        var second = p.clips[0]
        second.id = UUID()
        second.cues = [Cue(start: 1, end: 2, text: "umm", wordStarts: [1])]
        p.clips.append(second)
        let m = SpeechMarks.make(for: p, pauseThreshold: 1)
        #expect(m.fillers.contains { abs($0.time.lowerBound - 11) < 1e-9 })
    }

    @Test func noSubtitlesNoMarks() {
        let m = SpeechMarks.make(for: TestMedia.project(file: "x.mp4", duration: 5), pauseThreshold: 1)
        #expect(m == SpeechMarks())
    }
}

// MARK: - Snapping

@Suite("Snapping")
struct SnapperTests {
    @Test func snapsToTheNearestTargetWithinTolerance() {
        let s = Snapper([0, 2, 5, 5.0001, 9])
        #expect(s.targets == [0, 2, 5, 9])
        #expect(s.snap(2.08, tolerance: 0.1) == 2)
        #expect(s.snap(2.2, tolerance: 0.1) == nil)
        #expect(s.snap(4.95, tolerance: 0.1) == 5)
        #expect(s.snap(-0.05, tolerance: 0.1) == 0)
        #expect(Snapper([]).snap(1, tolerance: 1) == nil)
    }

    @Test func movedItemSticksByTheCloserEdge() {
        let s = Snapper([0, 10])
        // Start is 0.3 from 0, end is 0.05 from 10: the end wins.
        let r = s.snapMove(start: 0.3, length: 9.65, tolerance: 0.5)
        #expect(abs(r.start - 0.35) < 1e-9)
        #expect(r.guide == 10)
        let none = s.snapMove(start: 3, length: 2, tolerance: 0.5)
        #expect(none.start == 3 && none.guide == nil)
    }

    @Test func movedItemDoesNotSnapToItself() {
        var p = TestMedia.project(file: "x.mp4", duration: 10)
        p.titles = [TextTitle(text: "a", start: 3, end: 4)]
        let targets = Snapper.targets(of: p, excluding: .title(0), playhead: nil)
        #expect(!targets.targets.contains(3))
        let withTitle = Snapper.targets(of: p, excluding: .none, playhead: 7)
        #expect(withTitle.targets.contains(3) && withTitle.targets.contains(4) && withTitle.targets.contains(7))
    }
}

// MARK: - Context actions and settings

@Suite("Context actions")
struct ContextActionTests {
    @Test func audioTrackSplitKeepsTimesAndSubtitles() {
        var a = AudioTrack(file: "m.m4a", name: "M", duration: 10)
        a.start = 2
        a.loop = true
        a.cues = [Cue(start: 1, end: 3, text: "a"), Cue(start: 4, end: 6, text: "b"), Cue(start: 7, end: 8, text: "c")]
        let tail = a.split(at: 5)
        #expect(a.duration == 5 && !a.loop)
        #expect(tail.start == 7 && tail.srcStart == 5 && tail.duration == 5)
        #expect(a.cues.map(\.text) == ["a", "b"])
        #expect(a.cues[1].end == 5)
        #expect(tail.cues.map(\.text) == ["b", "c"])
        #expect(tail.cues[0].start == 0)
        #expect(tail.id != a.id)
    }

    @Test func joiningSubtitlesKeepsWordTimings() {
        let a = Cue(start: 1, end: 2, text: "one two", wordStarts: [1, 1.5])
        let b = Cue(start: 2.2, end: 3, text: "three", wordStarts: [2.2])
        let m = a.merged(with: b)
        #expect(m.text == "one two three")
        #expect(m.start == 1 && m.end == 3)
        #expect(m.wordStarts == [1, 1.5, 2.2])
        #expect(m.id == a.id)
        let noTimes = a.merged(with: Cue(start: 2.2, end: 3, text: "x"))
        #expect(noTimes.wordStarts == nil)
    }

    @Test func oldSettingsGetTheNewDefaults() throws {
        let p = try JSONDecoder().decode(AppPrefs.self, from: Data(#"{"quality": 720}"#.utf8))
        #expect(p.quality == 720)
        #expect(p.workspace == .normal)
        #expect(p.layers == TimelineLayers())
        #expect(p.collapsedLanes.isEmpty)
        #expect(p.snapping)
        let partial = try JSONDecoder().decode(TimelineLayers.self, from: Data(#"{"fillers": true}"#.utf8))
        #expect(partial.fillers && partial.waveforms && partial.pauseThreshold == 0.8)
    }

    @Test func settingsSurviveSaving() throws {
        var p = AppPrefs()
        p.workspace = .expanded
        p.collapsedLanes = [.audio, .titles]
        p.layers.pauses = false
        p.snapping = false
        let back = try JSONDecoder().decode(AppPrefs.self, from: JSONEncoder().encode(p))
        #expect(back == p)
    }
}
