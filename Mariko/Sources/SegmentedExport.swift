import AVFoundation
import Foundation
import UIKit
import os

/// Renders a long video in segments, so that an interruption costs seconds instead of the whole export.
///
/// The sound is rendered once for the whole video. Every segment is a small movie with whole frames only and
/// no frame reordering; at the end the compressed frames are copied into the final file (nothing is encoded
/// twice) with times counted from the first frame of the video.
enum SegmentedExporter {
    /// Shorter videos are exported in one go: there is little to lose.
    static let minimumDuration = 20.0

    static func isUseful(for project: Project) -> Bool { project.total >= minimumDuration }

    /// Renders what `store` does not have yet and joins it. When it stops early (cancelled or failed), the
    /// finished parts stay in `store`, and the next call with the same project and settings goes on.
    /// - Parameter afterSegment: called after each finished segment (tests stop the export there).
    static func export(project: Project, style: StyleSettings, options: ExportOptions, store: ExportJobStore = .shared,
                       framesPerSegment: Int? = nil, afterSegment: @Sendable (Int) throws -> Void = { _ in },
                       progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let fingerprint = ExportJob.fingerprint(project: project, style: style, options: options)
        let setup = try await Exporter.setUp(project: project, style: style, options: options)
        let plan = SegmentPlan(duration: setup.total, fps: options.fps, framesPerSegment: framesPerSegment)
        var job: ExportJob
        if let old = store.load(), old.fingerprint == fingerprint, old.plan == plan {
            job = old
        } else {
            job = ExportJob(projectID: project.id, fingerprint: fingerprint, options: options, plan: plan)
            try store.begin(job)
        }
        // The parts and the final file exist side by side for a moment, plus uncompressed sound.
        let video = Exporter.estimatedBytes(size: setup.size, fps: options.fps, compression: options.compression, duration: setup.total)
        let sound = Int64(setup.total * 48000 * 4)
        try DiskSpace.require(max(video, 2 * video + sound - store.storedBytes(job)))

        if job.soundBytes == nil {
            job.soundBytes = try await renderSound(setup, project: project, to: store.soundURL)
            try store.save(job)
        }
        let frames = Double(plan.frameCount)
        for n in 0..<plan.segmentCount where job.finished[n] == nil {
            let range = plan.frames(of: n)
            let bytes = try await render(range, of: setup, options: options, to: store.segmentURL(n)) { f in
                progress(0.97 * (Double(range.lowerBound) + f * Double(range.count)) / frames)
            }
            job.finished[n] = bytes
            try store.save(job)
            try afterSegment(n)
        }
        let url: URL
        do {
            url = try await join(job, setup, options: options, store: store) { progress(0.97 + 0.03 * $0) }
        } catch let error as CancellationError {
            throw error
        } catch {
            // The parts are there but do not fit together on this system: they are of no use.
            store.clear()
            throw Exporter.ExportError.joinFailed(error.localizedDescription)
        }
        store.clear()
        return url
    }

    /// Mixes the sound of the whole video into one uncompressed file. Returns its size; 0 without sound.
    private static func renderSound(_ setup: Exporter.Setup, project: Project, to url: URL) async throws -> Int64 {
        guard let output = Exporter.soundOutput(setup.built, project: project) else { return 0 }
        let temporary = url.deletingLastPathComponent().appendingPathComponent("sound.partial.caf")
        try? FileManager.default.removeItem(at: temporary)
        let reader = try AVAssetReader(asset: setup.built.asset)
        reader.add(output)
        let writer = try AVAssetWriter(outputURL: temporary, fileType: .caf)
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: Exporter.pcmSettings)
        input.expectsMediaDataInRealTime = false
        writer.add(input)
        try await Exporter.transfer(reader: reader, writer: writer,
                                    streams: [(SampleFeed(readerOutput: output), WriterSink(input: input, writer: writer))],
                                    total: setup.total) { _ in }
        return try finish(temporary, as: url)
    }

    /// Renders `frames` into a movie of their own. Returns its size.
    private static func render(_ frames: Range<Int>, of setup: Exporter.Setup, options: ExportOptions, to url: URL,
                               progress: @escaping @Sendable (Double) -> Void) async throws -> Int64 {
        let fps = CMTimeScale(options.fps)
        let start = CMTime(value: CMTimeValue(frames.lowerBound), timescale: fps)
        let temporary = url.deletingLastPathComponent().appendingPathComponent("segment.partial.mov")
        try? FileManager.default.removeItem(at: temporary)
        let reader = try AVAssetReader(asset: setup.built.asset)
        let output = Exporter.videoOutput(setup.built)
        reader.add(output)
        let end = CMTimeMinimum(CMTime(value: CMTimeValue(frames.upperBound), timescale: fps), setup.built.asset.duration)
        reader.timeRange = CMTimeRange(start: start, end: end)
        let writer = try AVAssetWriter(outputURL: temporary, fileType: .mov)
        var settings = Exporter.videoSettings(size: setup.size, fps: options.fps, compression: options.compression, codec: options.codec)
        if var props = settings[AVVideoCompressionPropertiesKey] as? [String: Any] {
            // Frames in the order they are shown: then segments can follow each other without gaps.
            props[AVVideoAllowFrameReorderingKey] = false
            settings[AVVideoCompressionPropertiesKey] = props
        }
        guard writer.canApply(outputSettings: settings, forMediaType: .video) else { throw Exporter.ExportError.codecUnsupported }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = false
        writer.add(input)
        // Only the frames of this segment, each once.
        let count = OSAllocatedUnfairLock(initialState: 0)
        let feed = SampleFeed {
            while let sample = output.copyNextSampleBuffer() {
                let frame = Int((CMSampleBufferGetPresentationTimeStamp(sample).seconds * Double(options.fps)).rounded())
                let wanted = frames.lowerBound + count.withLock { $0 }
                if frame != wanted || !frames.contains(frame) { continue }
                count.withLock { $0 += 1 }
                return sample
            }
            return nil
        }
        let from = start.seconds, length = Double(frames.count) / Double(options.fps)
        try await Exporter.transfer(reader: reader, writer: writer, streams: [(feed, WriterSink(input: input, writer: writer))],
                                    start: start, total: from + length) { f in
            progress(min(1, max(0, (f * (from + length) - from) / length)))
        }
        guard count.withLock({ $0 }) == frames.count else {
            throw Exporter.ExportError.readerFailed("\(count.withLock { $0 }) of \(frames.count) frames")
        }
        try Task.checkCancellation()
        // The GPU is taken away in the background and frames may come out empty: such a segment is not kept.
        if await MainActor.run(body: { UIApplication.shared.applicationState == .background }) { throw CancellationError() }
        return try finish(temporary, as: url)
    }

    /// Gives a complete file its final name.
    private static func finish(_ temporary: URL, as url: URL) throws -> Int64 {
        try? FileManager.default.removeItem(at: url)
        try FileManager.default.moveItem(at: temporary, to: url)
        return ExportJobStore.size(url)
    }

    /// Copies the compressed frames of all segments, the sound and the subtitles into the final file.
    private static func join(_ job: ExportJob, _ setup: Exporter.Setup, options: ExportOptions, store: ExportJobStore,
                             progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let (writer, subtitleInput) = try Exporter.makeOutput(options: options)
        do {
            let frames = SegmentFrames(files: (0..<job.plan.segmentCount).map(store.segmentURL), fps: options.fps)
            guard let format = try await frames.format() else { throw Exporter.ExportError.joinFailed("no format") }
            let videoIn = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: format)
            videoIn.expectsMediaDataInRealTime = false
            guard writer.canAdd(videoIn) else { throw Exporter.ExportError.joinFailed("video") }
            writer.add(videoIn)
            var streams: [(SampleFeed, WriterSink)] = [(SampleFeed { frames.next() }, WriterSink(input: videoIn, writer: writer))]
            var reader: AVAssetReader?
            if let bytes = job.soundBytes, bytes > 0 {
                let asset = AVURLAsset(url: store.soundURL)
                guard let track = try await asset.loadTracks(withMediaType: .audio).first else { throw Exporter.ExportError.joinFailed("sound") }
                let r = try AVAssetReader(asset: asset)
                let out = AVAssetReaderTrackOutput(track: track, outputSettings: Exporter.pcmSettings)
                out.alwaysCopiesSampleData = false
                r.add(out)
                let audioIn = Exporter.soundInput()
                writer.add(audioIn)
                streams.append((SampleFeed(readerOutput: out), WriterSink(input: audioIn, writer: writer)))
                reader = r
            }
            if let subtitleInput { streams.append(try Exporter.subtitleStream(subtitleInput, setup.subtitles, writer: writer)) }
            try await Exporter.transfer(reader: reader, writer: writer, streams: streams, total: setup.total, progress: progress)
            guard frames.count == job.plan.frameCount else {
                throw Exporter.ExportError.joinFailed("\(frames.count) of \(job.plan.frameCount) frames")
            }
            return writer.outputURL
        } catch {
            try? FileManager.default.removeItem(at: writer.outputURL)
            throw error
        }
    }
}

/// The compressed frames of several movies as one stream, with times counted in frames from the start.
/// `@unchecked Sendable`: only used from the serial queue of its stream; `count` is read after that ended.
final class SegmentFrames: @unchecked Sendable {
    private let files: [URL]
    private let fps: CMTimeScale
    private var file = 0
    private var reader: AVAssetReader?
    private var output: AVAssetReaderTrackOutput?
    private(set) var count = 0

    init(files: [URL], fps: Int) {
        self.files = files
        self.fps = CMTimeScale(fps)
    }

    /// The format of the first segment.
    func format() async throws -> CMFormatDescription? {
        guard let first = files.first, let track = try await AVURLAsset(url: first).loadTracks(withMediaType: .video).first else { return nil }
        return try await track.load(.formatDescriptions).first
    }

    /// The next frame, or nil at the end; an unreadable segment also ends the stream, and the missing frames
    /// show in `count`.
    func next() -> CMSampleBuffer? {
        while true {
            if output == nil {
                guard file < files.count, open(files[file]) else { return nil }
                file += 1
            }
            guard let sample = output?.copyNextSampleBuffer() else {
                let complete = reader?.status == .completed
                reader = nil
                output = nil
                if complete { continue }
                return nil
            }
            let n = CMSampleBufferGetNumSamples(sample)
            // Markers without a frame carry nothing.
            if n == 0 { continue }
            return retimed(sample, frames: n)
        }
    }

    private func open(_ url: URL) -> Bool {
        let asset = AVURLAsset(url: url)
        guard let track = asset.tracks(withMediaType: .video).first, let r = try? AVAssetReader(asset: asset) else { return false }
        let out = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        out.alwaysCopiesSampleData = false
        guard r.canAdd(out) else { return false }
        r.add(out)
        guard r.startReading() else { return false }
        reader = r
        output = out
        return true
    }

    private func retimed(_ sample: CMSampleBuffer, frames n: Int) -> CMSampleBuffer? {
        var timing = (0..<n).map { k in
            CMSampleTimingInfo(duration: CMTime(value: 1, timescale: fps),
                               presentationTimeStamp: CMTime(value: CMTimeValue(count + k), timescale: fps), decodeTimeStamp: .invalid)
        }
        var out: CMSampleBuffer?
        guard CMSampleBufferCreateCopyWithNewTiming(allocator: nil, sampleBuffer: sample, sampleTimingEntryCount: n, sampleTimingArray: &timing,
                                                    sampleBufferOut: &out) == noErr else { return nil }
        count += n
        return out
    }
}
