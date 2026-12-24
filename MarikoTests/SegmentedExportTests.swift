import AVFoundation
import Foundation
import Testing
import os
@testable import Mariko

/// What a video file really contains, frame by frame and sample by sample.
private struct Decoded {
    var times: [CMTime] = []
    /// Every frame reduced to a small grey picture.
    var frames: [[UInt8]] = []
    var sound: [Float] = []

    static func read(_ url: URL) async throws -> Decoded {
        var out = Decoded()
        let asset = AVURLAsset(url: url)
        let reader = try AVAssetReader(asset: asset)
        let video = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let vo = AVAssetReaderTrackOutput(track: video, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        reader.add(vo)
        try #require(reader.startReading())
        while let s = vo.copyNextSampleBuffer() {
            guard let px = CMSampleBufferGetImageBuffer(s) else { continue }
            out.times.append(CMSampleBufferGetPresentationTimeStamp(s))
            CVPixelBufferLockBaseAddress(px, .readOnly)
            let base = CVPixelBufferGetBaseAddress(px)!.assumingMemoryBound(to: UInt8.self)
            let row = CVPixelBufferGetBytesPerRow(px), w = CVPixelBufferGetWidth(px), h = CVPixelBufferGetHeight(px)
            var small: [UInt8] = []
            for y in stride(from: 4, to: h, by: 12) { for x in stride(from: 4, to: w, by: 12) {
                let p = base + y * row + x * 4
                small.append(UInt8((Int(p[0]) + Int(p[1]) + Int(p[2])) / 3))
            } }
            CVPixelBufferUnlockBaseAddress(px, .readOnly)
            out.frames.append(small)
        }
        if let audio = try await asset.loadTracks(withMediaType: .audio).first {
            let r = try AVAssetReader(asset: asset)
            let ao = AVAssetReaderTrackOutput(track: audio, outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 32,
                AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
            ])
            r.add(ao)
            try #require(r.startReading())
            while let s = ao.copyNextSampleBuffer() {
                guard let b = CMSampleBufferGetDataBuffer(s) else { continue }
                var part = [Float](repeating: 0, count: CMBlockBufferGetDataLength(b) / 4)
                let bytes = part.count * 4
                part.withUnsafeMutableBytes { _ = CMBlockBufferCopyDataBytes(b, atOffset: 0, dataLength: bytes, destination: $0.baseAddress!) }
                out.sound += part
            }
        }
        return out
    }

    static func difference(_ a: [UInt8], _ b: [UInt8]) -> Double {
        zip(a, b).reduce(0.0) { $0 + abs(Double($1.0) - Double($1.1)) } / Double(max(1, a.count))
    }
}

/// The experiment the feature depends on: segments joined without encoding again must give the same video as
/// an export in one go.
@Suite("Export in segments", .serialized)
struct SegmentedExportTests {
    private let fps = 24

    private struct Made {
        let project: Project
        let files: [URL]
        func remove() { for f in files { try? FileManager.default.removeItem(at: f) } }
    }

    /// Three seconds of moving picture with a tone over it.
    private func makeProject(seconds: Double = 3) async throws -> Made {
        let video = try await TestMedia.makeVideo(seconds: seconds, fps: fps, in: MediaStore.dir)
        let tone = try TestMedia.makeAudio(seconds: seconds, in: MediaStore.dir)
        var p = TestMedia.project(file: video.lastPathComponent, duration: seconds)
        p.audios = [AudioTrack(file: tone.lastPathComponent, name: "T", duration: seconds)]
        // A key word with an emoji, a steadied picture and a zoom: all must come out the same in segments.
        p.clips[0].cues = [Cue(start: 0.2, end: 1.4, text: "first line", marks: [WordMark(word: 0, emoji: "\u{1F525}")]),
                           Cue(start: 1.6, end: 2.8, text: "second line", marks: [WordMark(word: 1)])]
        p.clips[0].cropL = 0.1
        p.clips[0].stabilization = (0...Int(seconds * 10)).map { StabKey(t: Double($0) / 10, dx: 0.01 * sin(Double($0)), dy: 0) }
        // The zoom moves over a joint of the segments and jumps between two others.
        p.clips[0].zoomKeys = [ZoomKey(t: 0.6, zoom: 1), ZoomKey(t: 1.1, zoom: 1.3, cx: 0.4, cy: 0.5), ZoomKey(t: 2, zoom: 1, travel: 0)]
        return Made(project: p, files: [video, tone])
    }

    private func makeStore() -> ExportJobStore {
        ExportJobStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent("job-\(UUID().uuidString)", isDirectory: true))
    }

    private func options(_ codec: ExportOptions.Codec = .h264, _ subtitles: ExportOptions.Subtitles = .burned) -> ExportOptions {
        ExportOptions(quality: 480, fps: fps, codec: codec, subtitles: subtitles)
    }

    private static let codecs: [ExportOptions.Codec] = Exporter.isHEVCSupported ? [.h264, .hevc] : [.h264]

    @Test(arguments: codecs)
    func joinedSegmentsEqualAnExportInOneGo(codec: ExportOptions.Codec) async throws {
        let made = try await makeProject()
        let store = makeStore()
        defer { made.remove(); store.clear() }
        let whole = try await Exporter.export(project: made.project, style: StyleSettings(), options: options(codec)) { _ in }
        // Segments of 20 frames: 72 frames in four pieces, the last one shorter.
        let joined = try await SegmentedExporter.export(project: made.project, style: StyleSettings(), options: options(codec), store: store,
                                                        framesPerSegment: 20) { _ in }
        defer { for u in [whole, joined] { try? FileManager.default.removeItem(at: u) } }
        let a = try await Decoded.read(whole), b = try await Decoded.read(joined)

        // No lost or repeated frame, and every frame at its exact time.
        #expect(a.frames.count == 72)
        #expect(b.frames.count == a.frames.count)
        for (i, t) in b.times.enumerated() { #expect(CMTimeCompare(t, CMTime(value: CMTimeValue(i), timescale: CMTimeScale(fps))) == 0) }
        #expect(zip(a.times, b.times).allSatisfy { CMTimeCompare($0, $1) == 0 })

        // The same picture in every frame: closer to its own frame than to the neighbours, seams included.
        var own: [Double] = []
        for i in b.frames.indices {
            let same = Decoded.difference(b.frames[i], a.frames[i])
            own.append(same)
            if i > 0 { #expect(same < Decoded.difference(b.frames[i], a.frames[i - 1])) }
            if i + 1 < a.frames.count { #expect(same < Decoded.difference(b.frames[i], a.frames[i + 1])) }
        }
        // No visible seam: the frames around the joints are as close as the others.
        let typical = own.sorted()[own.count / 2]
        for seam in [20, 40, 60] { for i in (seam - 1)...(seam + 1) { #expect(own[i] < typical + 4) } }

        // Continuous sound of the same length.
        #expect(abs(a.sound.count - b.sound.count) <= 1024)
        let n = min(a.sound.count, b.sound.count)
        #expect(n > 48000 * 2)
        let error = (0..<n).reduce(0.0) { $0 + pow(Double(a.sound[$1] - b.sound[$1]), 2) }
        #expect((error / Double(n)).squareRoot() < 0.01)
        let seams = [20, 40, 60].flatMap { [own[$0 - 1], own[$0]] }.max() ?? 0
        print("SEGMENTS \(codec.rawValue): \(b.frames.count)/\(a.frames.count) frames, picture difference (of 255) typical \(typical), "
              + "at seams \(seams), sound samples \(b.sound.count)/\(a.sound.count), sound error \((error / Double(n)).squareRoot())")

        // One picture format in the file, so players do not restart the decoder at a joint.
        let track = try #require(try await AVURLAsset(url: joined).loadTracks(withMediaType: .video).first)
        #expect(try await track.load(.formatDescriptions).count == 1)
        #expect(!FileManager.default.fileExists(atPath: store.directory.path))
    }

    @Test(arguments: codecs)
    func aSeparateSubtitleTrackSurvivesTheJoin(codec: ExportOptions.Codec) async throws {
        let made = try await makeProject()
        let store = makeStore()
        defer { made.remove(); store.clear() }
        let url = try await SegmentedExporter.export(project: made.project, style: StyleSettings(), options: options(codec, .track), store: store,
                                                     framesPerSegment: 24) { _ in }
        defer { try? FileManager.default.removeItem(at: url) }
        let asset = AVURLAsset(url: url)
        let track = try #require(try await asset.loadTracks(withMediaType: .subtitle).first)
        let reader = try AVAssetReader(asset: asset)
        let out = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        reader.add(out)
        try #require(reader.startReading())
        var lines: [(String, Double)] = []
        while let s = out.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(s) else { continue }
            var data = Data(count: CMBlockBufferGetDataLength(block))
            let count = data.count
            data.withUnsafeMutableBytes { _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: count, destination: $0.baseAddress!) }
            if let text = TimedText.text(ofPayload: data), !text.isEmpty { lines.append((text, CMSampleBufferGetPresentationTimeStamp(s).seconds)) }
        }
        #expect(lines.map(\.0) == ["first line", "second line"])
        #expect(abs((lines.first?.1 ?? 0) - 0.2) < 0.01 && abs((lines.last?.1 ?? 0) - 1.6) < 0.01)
        #expect(try await Decoded.read(url).frames.count == 72)
    }

    @Test func anInterruptedExportGoesOnFromItsSegments() async throws {
        let made = try await makeProject()
        let store = makeStore()
        defer { made.remove(); store.clear() }
        await #expect(throws: CancellationError.self) {
            _ = try await SegmentedExporter.export(project: made.project, style: StyleSettings(), options: options(), store: store,
                                                   framesPerSegment: 24, afterSegment: { if $0 == 1 { throw CancellationError() } }) { _ in }
        }
        // The app may be closed now: only the files count.
        let job = try #require(ExportJobStore(directory: store.directory).load())
        #expect(Set(job.finished.keys) == [0, 1])
        #expect(abs(job.progress - 2.0 / 3) < 0.001)
        #expect((job.soundBytes ?? 0) > 0)

        let rendered = OSAllocatedUnfairLock(initialState: [Int]())
        let url = try await SegmentedExporter.export(project: made.project, style: StyleSettings(), options: options(), store: store,
                                                     framesPerSegment: 24, afterSegment: { n in rendered.withLock { $0.append(n) } }) { _ in }
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(rendered.withLock { $0 } == [2])
        let d = try await Decoded.read(url)
        #expect(d.frames.count == 72)
        #expect(abs(d.sound.count - 3 * 48000) < 4096)
    }

    @Test func aChangedProjectStartsOver() async throws {
        let made = try await makeProject()
        let store = makeStore()
        defer { made.remove(); store.clear() }
        await #expect(throws: CancellationError.self) {
            _ = try await SegmentedExporter.export(project: made.project, style: StyleSettings(), options: options(), store: store,
                                                   framesPerSegment: 24, afterSegment: { _ in throw CancellationError() }) { _ in }
        }
        var changed = made.project
        changed.clips[0].filter = 4
        let rendered = OSAllocatedUnfairLock(initialState: [Int]())
        let url = try await SegmentedExporter.export(project: changed, style: StyleSettings(), options: options(), store: store,
                                                     framesPerSegment: 24, afterSegment: { n in rendered.withLock { $0.append(n) } }) { _ in }
        try? FileManager.default.removeItem(at: url)
        #expect(rendered.withLock { $0 } == [0, 1, 2])
    }

    @Test func aDamagedSegmentIsRenderedAgain() async throws {
        let made = try await makeProject()
        let store = makeStore()
        defer { made.remove(); store.clear() }
        await #expect(throws: CancellationError.self) {
            _ = try await SegmentedExporter.export(project: made.project, style: StyleSettings(), options: options(), store: store,
                                                   framesPerSegment: 24, afterSegment: { if $0 == 1 { throw CancellationError() } }) { _ in }
        }
        try Data("half".utf8).write(to: store.segmentURL(0))
        #expect(store.load().map { Set($0.finished.keys) } == [1])
        let url = try await SegmentedExporter.export(project: made.project, style: StyleSettings(), options: options(), store: store,
                                                     framesPerSegment: 24) { _ in }
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(try await Decoded.read(url).frames.count == 72)
    }
}

@Suite("Export job")
struct ExportJobTests {
    @Test(arguments: [(3.0, 24, 72), (10.01, 30, 301), (0.01, 60, 1), (20.0, 60, 1200)])
    func segmentsCoverEveryFrameOnce(duration: Double, fps: Int, frames: Int) {
        for size in [1, 7, 24, 5000] {
            let plan = SegmentPlan(duration: duration, fps: fps, framesPerSegment: size)
            #expect(plan.frameCount == frames)
            let all = (0..<plan.segmentCount).flatMap { Array(plan.frames(of: $0)) }
            #expect(all == Array(0..<frames))
        }
    }

    @Test func theFingerprintFollowsContentAndSettings() {
        let p = TestMedia.project(file: "a.mov", duration: 30)
        let o = ExportOptions(quality: 1080, fps: 30)
        func hash(_ p: Project, _ o: ExportOptions, style s: StyleSettings = StyleSettings(), version: String = "1") -> String {
            ExportJob.fingerprint(project: p, style: s, options: o, appVersion: version)
        }
        let base = hash(p, o)
        #expect(hash(p, o) == base)
        var same = p
        same.name = "Renamed"
        same.position = 12
        same.savedAt = Date(timeIntervalSince1970: 5)
        #expect(hash(same, o) == base)
        var edited = p
        edited.clips[0].volPct = 50
        #expect(hash(edited, o) != base)
        var style = StyleSettings()
        style.sizePct += 1
        #expect(hash(p, o, style: style) != base)
        #expect(hash(p, ExportOptions(quality: 720, fps: 30)) != base)
        #expect(hash(p, o, version: "2") != base)
    }

    @Test func theFingerprintSurvivesSavingAndLoading() throws {
        var p = TestMedia.project(file: "a.mov", duration: 30.123456789)
        p.titles = [TextTitle(text: "T", start: 0.1, end: 2.7)]
        p.clips[0].speedCurve = [1.1, 0.7, 1.3]
        let loaded = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(p))
        let o = ExportOptions(quality: 1080, fps: 30)
        #expect(ExportJob.fingerprint(project: p, style: StyleSettings(), options: o) == ExportJob.fingerprint(project: loaded, style: StyleSettings(), options: o))
    }

    @Test func oldLeftoversAreRemoved() throws {
        let store = ExportJobStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent("job-\(UUID().uuidString)", isDirectory: true))
        defer { store.clear() }
        let job = ExportJob(projectID: "p", fingerprint: "f", options: ExportOptions(quality: 720, fps: 30), plan: SegmentPlan(duration: 30, fps: 30))
        try store.begin(job)
        #expect(store.load()?.id == job.id)
        #expect(store.load(now: Date().addingTimeInterval(ExportJobStore.lifetime + 60)) == nil)
        #expect(!FileManager.default.fileExists(atPath: store.directory.path))
        // A cancelled job does not come back when a late save arrives.
        #expect(throws: (any Error).self) { try store.save(job) }
        #expect(store.load() == nil)
    }
}
