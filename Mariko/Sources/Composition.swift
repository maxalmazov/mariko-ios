import AVFoundation
import CoreImage
import Photos
import UIKit

/// Subtitles for one render: global cue times and the style, with a small image cache.
final class SubtitleTrack: @unchecked Sendable {
    let cues: [Cue]
    let style: StyleSettings
    private let lock = NSLock()
    private var cache: [Int: (CIImage, SubtitleRenderer.Result)] = [:]
    private var cacheSize: CGSize = .zero

    init(cues: [Cue], style: StyleSettings) {
        self.cues = cues.sorted { $0.start < $1.start }
        self.style = style
    }

    /// The subtitle image for global time `t` placed on a canvas of `size`, already positioned.
    func image(at t: Double, canvas size: CGSize) -> CIImage? {
        guard let idx = cues.firstIndex(where: { t >= $0.start && t < $0.end }) else { return nil }
        let cue = cues[idx]
        let active = style.hlMode > 0 ? cue.activeWord(at: t) : -1
        let key = idx * 1000 + max(0, active + 1)
        lock.lock()
        if cacheSize != size {
            cache.removeAll()
            cacheSize = size
        }
        let hit = cache[key]
        lock.unlock()
        let entry: (CIImage, SubtitleRenderer.Result)
        if let hit {
            entry = hit
        } else {
            guard let r = SubtitleRenderer.render(cue.text, style: style, canvas: size, active: active) else { return nil }
            entry = (CIImage(cgImage: r.image), r)
            lock.lock()
            if cache.count > 120 { cache.removeAll() }
            cache[key] = entry
            lock.unlock()
        }
        let (img, r) = entry
        // Core Image origin is bottom-left; rotation is clockwise on screen.
        let cyCI = size.height - r.center.y
        let t = CGAffineTransform(translationX: -r.size.width / 2, y: -r.size.height / 2)
            .concatenating(CGAffineTransform(rotationAngle: -r.rotation * .pi / 180))
            .concatenating(CGAffineTransform(translationX: r.center.x, y: cyCI))
        return img.transformed(by: t)
    }
}

/// One clip segment on the composition's video track.
final class ClipInstruction: NSObject, AVVideoCompositionInstructionProtocol, @unchecked Sendable {
    let timeRange: CMTimeRange
    let enablePostProcessing = false
    let containsTweening = true
    let requiredSourceTrackIDs: [NSValue]?
    let passthroughTrackID = kCMPersistentTrackID_Invalid
    let trackID: CMPersistentTrackID
    let orientation: CGImagePropertyOrientation
    let subtitles: SubtitleTrack?

    init(timeRange: CMTimeRange, trackID: CMPersistentTrackID, orientation: CGImagePropertyOrientation, subtitles: SubtitleTrack?) {
        self.timeRange = timeRange
        self.trackID = trackID
        self.orientation = orientation
        self.subtitles = subtitles
        self.requiredSourceTrackIDs = [NSNumber(value: trackID)]
    }
}

/// Composes every frame: fits the clip into the output frame (black bars) and draws subtitles on top.
final class MarikoCompositor: NSObject, AVVideoCompositing, @unchecked Sendable {
    let sourcePixelBufferAttributes: [String: any Sendable]? = [
        kCVPixelBufferPixelFormatTypeKey as String: [kCVPixelFormatType_32BGRA],
        kCVPixelBufferIOSurfacePropertiesKey as String: [String: String](),
    ]
    let requiredPixelBufferAttributesForRenderContext: [String: any Sendable] = [
        kCVPixelBufferPixelFormatTypeKey as String: [kCVPixelFormatType_32BGRA],
        kCVPixelBufferIOSurfacePropertiesKey as String: [String: String](),
    ]
    private let queue = DispatchQueue(label: "mariko.compositor")
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let colorSpace = CGColorSpaceCreateDeviceRGB()

    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}

    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        queue.async { [self] in
            autoreleasepool {
                guard let inst = request.videoCompositionInstruction as? ClipInstruction,
                      let out = request.renderContext.newPixelBuffer() else {
                    request.finish(with: NSError(domain: "Mariko", code: 1))
                    return
                }
                let size = request.renderContext.size
                let frame = CGRect(origin: .zero, size: size)
                var image = CIImage(color: .black).cropped(to: frame)
                if let src = request.sourceFrame(byTrackID: inst.trackID) {
                    var v = CIImage(cvPixelBuffer: src).oriented(inst.orientation)
                    v = v.transformed(by: CGAffineTransform(translationX: -v.extent.minX, y: -v.extent.minY))
                    let s = min(size.width / v.extent.width, size.height / v.extent.height)
                    v = v.transformed(by: CGAffineTransform(scaleX: s, y: s))
                    v = v.transformed(by: CGAffineTransform(translationX: (size.width - v.extent.width) / 2,
                                                            y: (size.height - v.extent.height) / 2))
                    image = v.composited(over: image)
                }
                if let subs = inst.subtitles,
                   let sub = subs.image(at: request.compositionTime.seconds, canvas: size) {
                    image = sub.composited(over: image)
                }
                context.render(image.cropped(to: frame), to: out, bounds: frame, colorSpace: colorSpace)
                request.finish(withComposedVideoFrame: out)
            }
        }
    }

    func cancelAllPendingVideoCompositionRequests() {}
}

/// Builds the playable/exportable composition from the timeline.
enum CompositionBuilder {
    struct Built {
        let asset: AVMutableComposition
        let video: AVMutableVideoComposition
        let audioMix: AVAudioMix?
    }

    private static func orientation(_ t: CGAffineTransform) -> CGImagePropertyOrientation {
        let angle = atan2(t.b, t.a) * 180 / .pi
        switch Int(angle.rounded()) {
        case 90: return .right
        case -90, 270: return .left
        case 180, -180: return .down
        default: return .up
        }
    }

    static func build(project: Project, renderSize: CGSize, fps: Int, subtitles: SubtitleTrack?) async throws -> Built {
        let clips = project.clips
        let comp = AVMutableComposition()
        guard let vTrack = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw EditorError.exportFailed
        }
        var aTrack: AVMutableCompositionTrack?
        var instructions: [ClipInstruction] = []
        var cursor = CMTime.zero
        for clip in clips {
            let asset = AVURLAsset(url: clip.url)
            guard let src = try await asset.loadTracks(withMediaType: .video).first else { throw EditorError.noVideoTrack }
            let transform = try await src.load(.preferredTransform)
            let srcRange = CMTimeRange(start: CMTime(seconds: clip.srcStart, preferredTimescale: 60000),
                                       duration: CMTime(seconds: clip.srcSpan, preferredTimescale: 60000))
            let target = abs(clip.speed - 1) < 0.001 ? srcRange.duration : CMTime(seconds: clip.duration, preferredTimescale: 60000)
            try vTrack.insertTimeRange(srcRange, of: src, at: cursor)
            if let audio = try await asset.loadTracks(withMediaType: .audio).first {
                if aTrack == nil {
                    aTrack = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
                }
                try aTrack?.insertTimeRange(srcRange, of: audio, at: cursor)
                if target != srcRange.duration {
                    aTrack?.scaleTimeRange(CMTimeRange(start: cursor, duration: srcRange.duration), toDuration: target)
                }
            }
            if target != srcRange.duration {
                vTrack.scaleTimeRange(CMTimeRange(start: cursor, duration: srcRange.duration), toDuration: target)
            }
            instructions.append(ClipInstruction(timeRange: CMTimeRange(start: cursor, duration: target),
                                                trackID: vTrack.trackID,
                                                orientation: orientation(transform),
                                                subtitles: subtitles))
            cursor = cursor + target
        }
        let video = AVMutableVideoComposition()
        video.customVideoCompositorClass = MarikoCompositor.self
        video.renderSize = renderSize
        video.frameDuration = CMTime(value: 1, timescale: CMTimeScale(max(1, fps)))
        video.instructions = instructions

        // Sound: the video's own track plus added tracks, never longer than the video.
        let total = cursor
        var params: [AVMutableAudioMixInputParameters] = []
        if let aTrack {
            let p = AVMutableAudioMixInputParameters(track: aTrack)
            let vol = project.origVolPct / 100
            let base = Float(min(1, vol))
            p.setVolume(base, at: .zero)
            // Mute the video sound while tracks with "mute video" play.
            var ranges: [(Double, Double)] = project.audios.filter(\.muteVideo)
                .map { ($0.start, min($0.end(total: total.seconds), total.seconds)) }
                .filter { $0.1 > $0.0 }
                .sorted { $0.0 < $1.0 }
            var merged: [(Double, Double)] = []
            for r in ranges {
                if let l = merged.last, r.0 <= l.1 { merged[merged.count - 1].1 = max(l.1, r.1) } else { merged.append(r) }
            }
            ranges = merged
            for r in ranges {
                p.setVolume(0, at: CMTime(seconds: r.0, preferredTimescale: 600))
                p.setVolume(base, at: CMTime(seconds: r.1, preferredTimescale: 600))
            }
            p.audioTapProcessor = AudioTap.make(kind: project.videoFx, gain: max(1, vol))
            params.append(p)
        }
        for a in project.audios {
            let asset = AVURLAsset(url: a.url)
            guard let src = try await asset.loadTracks(withMediaType: .audio).first,
                  let t = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { continue }
            let fileDur = try await asset.load(.duration)
            let end = min(a.end(total: total.seconds), total.seconds)
            var at = a.start
            while at < end - 0.02 {
                let len = min(fileDur.seconds, end - at)
                if len <= 0.02 { break }
                try t.insertTimeRange(CMTimeRange(start: .zero, duration: CMTime(seconds: len, preferredTimescale: 60000)),
                                      of: src, at: CMTime(seconds: at, preferredTimescale: 60000))
                at += len
                if !a.loop { break }
            }
            let p = AVMutableAudioMixInputParameters(track: t)
            let vol = a.volPct / 100
            p.setVolume(Float(min(1, vol)), at: .zero)
            p.audioTapProcessor = AudioTap.make(kind: a.fx, gain: max(1, vol))
            params.append(p)
        }
        let mix = AVMutableAudioMix()
        mix.inputParameters = params
        return Built(asset: comp, video: video, audioMix: params.isEmpty ? nil : mix)
    }
}

/// Renders the final video file.
enum Exporter {
    static func export(project: Project, style: StyleSettings, quality: Int, fps: Int,
                       progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        guard let first = project.clips.first else { throw EditorError.exportFailed }
        let size = OutputSpec.size(dispW: first.dispW, dispH: first.dispH, index: project.aspectIdx, quality: quality)
        let subs = project.burn ? SubtitleTrack(cues: project.globalCues(), style: style) : nil
        let built = try await CompositionBuilder.build(project: project, renderSize: size, fps: fps, subtitles: subs)
        guard let session = AVAssetExportSession(asset: built.asset, presetName: AVAssetExportPresetHighestQuality) else {
            throw EditorError.exportFailed
        }
        session.videoComposition = built.video
        session.audioMix = built.audioMix
        session.audioTimePitchAlgorithm = .spectral
        session.shouldOptimizeForNetworkUse = true
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Mariko-\(Int(Date().timeIntervalSince1970)).mp4")
        try? FileManager.default.removeItem(at: url)
        let watcher = Task {
            for await state in session.states(updateInterval: 0.25) {
                if case .exporting(let p) = state { progress(p.fractionCompleted) }
            }
        }
        defer { watcher.cancel() }
        try await withTaskCancellationHandler {
            try await session.export(to: url, as: .mp4)
        } onCancel: {
            session.cancelExport()
        }
        return url
    }

    static func saveToPhotos(_ url: URL) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { throw EditorError.photosDenied }
        try await PHPhotoLibrary.shared().performChanges {
            _ = PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
        }
    }
}
