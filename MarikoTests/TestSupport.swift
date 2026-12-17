import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import os
@testable import Mariko

/// Small media files and fakes shared by the tests.
enum TestMedia {
    /// Writes a short H.264 video (a moving gradient) and returns its URL.
    static func makeVideo(seconds: Double = 1, width: Int = 160, height: Int = 120, fps: Int = 24,
                          in dir: URL = FileManager.default.temporaryDirectory) async throws -> URL {
        let url = dir.appendingPathComponent("test-\(UUID().uuidString).mp4")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
        ])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)
        let frames = Int(seconds * Double(fps))
        for i in 0..<frames {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            guard let pool = adaptor.pixelBufferPool else { throw CocoaError(.fileWriteUnknown) }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
            guard let buffer else { throw CocoaError(.fileWriteUnknown) }
            CVPixelBufferLockBaseAddress(buffer, [])
            if let base = CVPixelBufferGetBaseAddress(buffer) {
                let bytes = base.assumingMemoryBound(to: UInt8.self)
                let row = CVPixelBufferGetBytesPerRow(buffer)
                for y in 0..<height {
                    for x in 0..<width {
                        let p = bytes + y * row + x * 4
                        p[0] = UInt8((x + i * 4) % 256); p[1] = UInt8(y % 256); p[2] = UInt8((i * 10) % 256); p[3] = 255
                    }
                }
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: CMTimeScale(fps)))
        }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        return url
    }

    /// Writes a mono 44.1 kHz sine tone as a CAF file and returns its URL.
    static func makeAudio(seconds: Double = 3, in dir: URL = FileManager.default.temporaryDirectory) throws -> URL {
        let url = dir.appendingPathComponent("tone-\(UUID().uuidString).caf")
        let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1)!
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let frames = AVAudioFrameCount(seconds * 44100)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames), let data = buffer.floatChannelData else {
            throw CocoaError(.fileWriteUnknown)
        }
        buffer.frameLength = frames
        for i in 0..<Int(frames) { data[0][i] = 0.3 * sin(Float(i) * 2 * .pi * 440 / 44100) }
        try file.write(from: buffer)
        return url
    }

    /// A GIF with `count` frames of `side` px, each shown for `delay` seconds.
    static func makeGif(count: Int, side: Int, delay: Double, at url: URL) throws {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, count, nil),
              let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw CocoaError(.fileWriteUnknown)
        }
        for i in 0..<count {
            ctx.setFillColor(CGColor(red: Double(i % 7) / 7, green: 0.5, blue: 0.2, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
            guard let image = ctx.makeImage() else { throw CocoaError(.fileWriteUnknown) }
            let props = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delay]] as CFDictionary
            CGImageDestinationAddImage(dest, image, props)
        }
        guard CGImageDestinationFinalize(dest) else { throw CocoaError(.fileWriteUnknown) }
    }

    static func tinyImage() -> CGImage {
        let ctx = CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        return ctx.makeImage()!
    }

    /// A project with one part made of `file` (a file in the media folder).
    static func project(file: String, duration: Double, width: Double = 160, height: Double = 120) -> Project {
        var p = Project(name: "Test")
        p.clips = [Clip(file: file, name: "A", duration: duration, srcStart: 0, srcDuration: duration,
                        dispW: width, dispH: height, hasAudio: false)]
        return p
    }

    /// Temporary export files that exist now.
    static func exportFiles() -> Set<String> {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)) ?? []
        return Set(names.filter { $0.hasPrefix("Mariko-") && $0.hasSuffix(".mp4") })
    }

    static func mediaFiles() -> Set<String> {
        Set((try? FileManager.default.contentsOfDirectory(atPath: MediaStore.dir.path)) ?? [])
    }
}

/// A one-shot latch: `wait()` returns once `open()` was called (before or after).
final class Gate: Sendable {
    private let state = OSAllocatedUnfairLock<(open: Bool, waiters: [CheckedContinuation<Void, Never>])>(initialState: (false, []))

    func wait() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            let resumeNow = state.withLock { s -> Bool in
                if s.open { return true }
                s.waiters.append(c)
                return false
            }
            if resumeNow { c.resume() }
        }
    }

    func open() {
        let waiters = state.withLock { s -> [CheckedContinuation<Void, Never>] in
            s.open = true
            let w = s.waiters
            s.waiters = []
            return w
        }
        for w in waiters { w.resume() }
    }
}

/// Waits (yielding, with a time limit) until `condition` holds on the main actor.
@MainActor
func eventually(timeout: Double = 5, _ condition: @MainActor () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() {
        if Date() > deadline { return false }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return true
}

/// A counter that can be bumped from any thread.
final class Counter: Sendable {
    private let value = OSAllocatedUnfairLock(initialState: 0)
    func increment() { value.withLock { $0 += 1 } }
    var count: Int { value.withLock { $0 } }
}
