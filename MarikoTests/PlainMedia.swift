import AVFoundation
import CoreImage
import Foundation
import Testing
@testable import Mariko

/// Plain videos whose brightness tells the frame number, and finished pictures reduced to their colors.
enum PlainMedia {
    static let fps = 24

    /// Level of frame `i` in the channel of the video.
    static func level(_ i: Int) -> UInt8 { UInt8(min(230, 40 + i * 8)) }

    /// `channel`: 0 blue, 1 green, 2 red.
    static func video(frames: Int, channel: Int, width: Int = 160, height: Int = 120, fps: Int = PlainMedia.fps) async throws -> URL {
        let url = MediaStore.dir.appendingPathComponent("plain-\(UUID().uuidString).mp4")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 2_000_000],
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
        ])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)
        for i in 0..<frames {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            var buffer: CVPixelBuffer?
            guard let pool = adaptor.pixelBufferPool else { throw CocoaError(.fileWriteUnknown) }
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
            guard let buffer else { throw CocoaError(.fileWriteUnknown) }
            CVPixelBufferLockBaseAddress(buffer, [])
            let row = CVPixelBufferGetBytesPerRow(buffer)
            if let p = CVPixelBufferGetBaseAddress(buffer)?.assumingMemoryBound(to: UInt8.self) {
                for y in 0..<height { for x in 0..<width {
                    for c in 0..<3 { p[y * row + x * 4 + c] = c == channel ? level(i) : 0 }
                    p[y * row + x * 4 + 3] = 255
                } }
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: CMTimeScale(fps)))
        }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        return url
    }

    /// A video with a tone that is heard only outside `silence`.
    static func video(frames: Int, channel: Int, silence: ClosedRange<Double>) async throws -> URL {
        let picture = try await video(frames: frames, channel: channel)
        let seconds = Double(frames) / Double(fps)
        let tone = FileManager.default.temporaryDirectory.appendingPathComponent("tone-\(UUID().uuidString).caf")
        defer { for u in [picture, tone] { try? FileManager.default.removeItem(at: u) } }
        do {
            let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!
            let file = try AVAudioFile(forWriting: tone, settings: format.settings)
            let count = AVAudioFrameCount(seconds * 48000)
            guard let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count), let d = b.floatChannelData else { throw CocoaError(.fileWriteUnknown) }
            b.frameLength = count
            for i in 0..<Int(count) {
                let t = Double(i) / 48000
                d[0][i] = silence.contains(t) ? 0 : Float(0.5 * sin(t * 2 * .pi * 440))
            }
            try file.write(from: b)
        }
        let comp = AVMutableComposition()
        for (url, type) in [(picture, AVMediaType.video), (tone, .audio)] {
            let asset = AVURLAsset(url: url)
            guard let from = try await asset.loadTracks(withMediaType: type).first,
                  let to = comp.addMutableTrack(withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid) else { throw CocoaError(.fileWriteUnknown) }
            try to.insertTimeRange(CMTimeRange(start: .zero, duration: CMTime(seconds: seconds, preferredTimescale: 48000)), of: from, at: .zero)
        }
        let out = MediaStore.dir.appendingPathComponent("sound-\(UUID().uuidString).mov")
        guard let session = AVAssetExportSession(asset: comp, presetName: AVAssetExportPresetPassthrough) else { throw CocoaError(.fileWriteUnknown) }
        try await session.export(to: out, as: .mov)
        return out
    }

    static func clip(_ url: URL, from start: Double, seconds: Double, of whole: Double, width: Double = 160, height: Double = 120, hasAudio: Bool = false) -> Clip {
        Clip(file: url.lastPathComponent, name: "", duration: seconds, srcStart: start, srcDuration: whole, dispW: width, dispH: height, hasAudio: hasAudio)
    }

    struct RGB: Equatable { var r: Double, g: Double, b: Double }

    /// The composed frames, each as its colors at `places` (fractions from the top-left corner).
    static func render(_ p: Project, size: CGSize = CGSize(width: 320, height: 240), fps: Int = PlainMedia.fps,
                       at places: [CGPoint] = [CGPoint(x: 0.5, y: 0.5)]) async throws -> [[RGB]] {
        let built = try await CompositionBuilder.build(project: p, renderSize: size, fps: fps, subtitles: nil)
        let reader = try AVAssetReader(asset: built.asset)
        let output = Exporter.videoOutput(built)
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadUnknown) }
        var out: [[RGB]] = []
        while let s = output.copyNextSampleBuffer() {
            guard let px = CMSampleBufferGetImageBuffer(s) else { continue }
            out.append(colors(px, at: places))
        }
        if reader.status == .failed { throw reader.error ?? CocoaError(.fileReadUnknown) }
        return out
    }

    /// The frames of a finished file.
    static func read(_ url: URL) async throws -> [RGB] {
        let asset = AVURLAsset(url: url)
        let reader = try AVAssetReader(asset: asset)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        reader.add(output)
        try #require(reader.startReading())
        var out: [RGB] = []
        while let s = output.copyNextSampleBuffer() {
            if let px = CMSampleBufferGetImageBuffer(s) { out += colors(px, at: [CGPoint(x: 0.5, y: 0.5)]) }
        }
        return out
    }

    private static func colors(_ px: CVPixelBuffer, at places: [CGPoint]) -> [RGB] {
        CVPixelBufferLockBaseAddress(px, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(px, .readOnly) }
        let w = CVPixelBufferGetWidth(px), h = CVPixelBufferGetHeight(px), row = CVPixelBufferGetBytesPerRow(px)
        let base = CVPixelBufferGetBaseAddress(px)!.assumingMemoryBound(to: UInt8.self)
        return places.map { place in
            let x0 = min(w - 5, max(4, Int(place.x * Double(w)))), y0 = min(h - 5, max(4, Int(place.y * Double(h))))
            var sum = RGB(r: 0, g: 0, b: 0)
            for y in (y0 - 3)...(y0 + 3) { for x in (x0 - 3)...(x0 + 3) {
                let p = base + y * row + x * 4
                sum.b += Double(p[0]); sum.g += Double(p[1]); sum.r += Double(p[2])
            } }
            return RGB(r: sum.r / 49, g: sum.g / 49, b: sum.b / 49)
        }
    }
}
