import AVFoundation
import CoreGraphics
import CoreImage
import Foundation

/// Reads the frame number that `media.py` draws into every frame: a white and a black cell, then ten bits,
/// the highest first. Works on a frame of any size and on a screenshot of the preview.
enum FrameCode {
    /// Middles of the twelve cells, fractions of the picture.
    private static let cells = (0..<12).map { CGPoint(x: (80 + 100 * Double($0)) / 1280, y: 0.5) }

    /// - Parameters:
    ///   - brightness: brightness 0...255 at a place given in fractions of the frame.
    ///   - picture: where the picture lies in the frame, fractions.
    static func read(picture: CGRect, brightness: (CGPoint) -> Double) -> Int? {
        let values = cells.map { brightness(CGPoint(x: picture.minX + $0.x * picture.width, y: picture.minY + $0.y * picture.height)) }
        guard values[0] - values[1] > 70 else { return nil }
        let middle = (values[0] + values[1]) / 2
        return values.dropFirst(2).reduce(0) { $0 * 2 + ($1 > middle ? 1 : 0) }
    }

    static let whole = CGRect(x: 0, y: 0, width: 1, height: 1)

    /// A 16:9 picture in the middle of a 9:16 frame.
    static let inVerticalFrame: CGRect = {
        let h = (9.0 / 16) * (9.0 / 16)
        return CGRect(x: 0, y: (1 - h) / 2, width: 1, height: h)
    }()
}

/// The pixels of one picture.
struct Pixels {
    let width: Int
    let height: Int
    private let bytes: [UInt8]

    init?(_ image: CGImage) {
        width = image.width
        height = image.height
        var data = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let isDrawn = data.withUnsafeMutableBytes { p -> Bool in
            guard let ctx = CGContext(data: p.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return true
        }
        guard isDrawn else { return nil }
        bytes = data
    }

    /// Average color around a place, 0...255 each.
    func color(at p: CGPoint, radius: Int = 2) -> (r: Double, g: Double, b: Double) {
        let x = min(width - 1, max(0, Int(p.x * CGFloat(width)))), y = min(height - 1, max(0, Int(p.y * CGFloat(height))))
        var sum = (0.0, 0.0, 0.0), n = 0.0
        for j in max(0, y - radius)...min(height - 1, y + radius) {
            for i in max(0, x - radius)...min(width - 1, x + radius) {
                let k = (j * width + i) * 4
                sum.0 += Double(bytes[k])
                sum.1 += Double(bytes[k + 1])
                sum.2 += Double(bytes[k + 2])
                n += 1
            }
        }
        return (sum.0 / n, sum.1 / n, sum.2 / n)
    }

    func brightness(at p: CGPoint) -> Double {
        let c = color(at: p)
        return (c.r + c.g + c.b) / 3
    }

    func code(in picture: CGRect = FrameCode.whole) -> Int? { FrameCode.read(picture: picture) { brightness(at: $0) } }
}

/// What a finished file really contains.
struct FinishedVideo {
    var size = CGSize.zero
    var codec = ""
    /// The number in every frame, nil where none can be read.
    var codes: [Int?] = []
    /// The first frame without a readable number, to see what is wrong with it.
    var unreadable: CGImage?
    var times: [Double] = []
    var hasSubtitleTrack = false
    /// Loudest sample of every half second.
    var loudness: [Double] = []
    var duration = 0.0

    static func read(_ url: URL, picture: CGRect = FrameCode.whole) async throws -> FinishedVideo {
        var out = FinishedVideo()
        let asset = AVURLAsset(url: url)
        out.duration = try await asset.load(.duration).seconds
        out.hasSubtitleTrack = !(try await asset.loadTracks(withMediaType: .subtitle)).isEmpty
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { return out }
        out.size = try await track.load(.naturalSize)
        if let format = try await track.load(.formatDescriptions).first {
            let code = CMFormatDescriptionGetMediaSubType(format)
            out.codec = String(bytes: [24, 16, 8, 0].map { UInt8((code >> $0) & 0xFF) }, encoding: .ascii) ?? ""
        }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        reader.add(output)
        reader.startReading()
        while let sample = output.copyNextSampleBuffer() {
            guard let buffer = CMSampleBufferGetImageBuffer(sample) else { continue }
            out.times.append(CMSampleBufferGetPresentationTimeStamp(sample).seconds)
            CVPixelBufferLockBaseAddress(buffer, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
            guard let base = CVPixelBufferGetBaseAddress(buffer)?.assumingMemoryBound(to: UInt8.self) else { continue }
            let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer), row = CVPixelBufferGetBytesPerRow(buffer)
            out.codes.append(FrameCode.read(picture: picture) { p in
                let x = min(w - 1, max(0, Int(p.x * CGFloat(w)))), y = min(h - 1, max(0, Int(p.y * CGFloat(h))))
                let k = y * row + x * 4
                return (Double(base[k]) + Double(base[k + 1]) + Double(base[k + 2])) / 3
            })
            if out.unreadable == nil, out.codes.last == .some(nil) {
                let image = CIImage(cvPixelBuffer: buffer)
                out.unreadable = CIContext().createCGImage(image, from: image.extent)
                print("UITEST unreadable frame \(out.codes.count - 1)")
            }
        }
        if let audio = try await asset.loadTracks(withMediaType: .audio).first {
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(track: audio, outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16000, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
            ])
            reader.add(output)
            reader.startReading()
            var samples: [Int16] = []
            while let sample = output.copyNextSampleBuffer(), let block = CMSampleBufferGetDataBuffer(sample) {
                var part = [Int16](repeating: 0, count: CMBlockBufferGetDataLength(block) / 2)
                let bytes = part.count * 2
                part.withUnsafeMutableBytes { _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: bytes, destination: $0.baseAddress!) }
                samples += part
            }
            out.loudness = stride(from: 0, to: samples.count, by: 8000).map { i in
                Double(samples[i..<min(samples.count, i + 8000)].map { abs(Int($0)) }.max() ?? 0) / 32768
            }
        }
        return out
    }
}
