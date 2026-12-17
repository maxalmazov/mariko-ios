import AVFoundation
import CoreImage
import CoreImage.CIFilterBuiltins
import Metal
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
        let active = style.hlMode > 0 ? cue.activeWordIndex(at: t) : -1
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

/// How the main clip is drawn during one instruction.
struct MainLayer: @unchecked Sendable {
    let trackID: CMPersistentTrackID
    let orientation: CGImagePropertyOrientation
    /// Crop in fractions of the rotated frame: left, top, right, bottom.
    let crop: [Double]
    let filter: Int
    let filterPct: Double
    /// Clip start on the timeline and its length.
    let clipStart: Double
    let clipDuration: Double
    /// Transition at the start (this clip's) and at the end (the next clip's): mode and full length.
    let inMode: Int
    let inLength: Double
    let outMode: Int
    let outLength: Double

    var hasCrop: Bool { crop[0] > 0.001 || crop[1] > 0.001 || crop[2] < 0.999 || crop[3] < 0.999 }
}

/// A video window drawn over the main clip.
struct OverlayLayer: Sendable {
    let trackID: CMPersistentTrackID
    let orientation: CGImagePropertyOrientation
    /// Window start on the timeline: keyframe times count from it.
    let start: Double
    let motion: [MotionKey]
    let fixed: MotionState
    let shape: Int
    let filter: Int
    let filterPct: Double
    /// Crop in fractions of the rotated frame: left, top, right, bottom.
    let crop: [Double]

    var hasCrop: Bool { crop[0] > 0.001 || crop[1] > 0.001 || crop[2] < 0.999 || crop[3] < 0.999 }

    func state(at time: Double) -> MotionState { Motion.state(of: motion, at: time - start, fallback: fixed) }
}

/// One interval of the timeline with everything the compositor needs to draw it.
final class FrameInstruction: NSObject, AVVideoCompositionInstructionProtocol, @unchecked Sendable {
    let timeRange: CMTimeRange
    let enablePostProcessing = false
    let containsTweening = true
    let requiredSourceTrackIDs: [NSValue]?
    let passthroughTrackID = kCMPersistentTrackID_Invalid
    let main: MainLayer
    let overlays: [OverlayLayer]
    let subtitles: SubtitleTrack?
    let stickers: StickerTrack?

    init(timeRange: CMTimeRange, main: MainLayer, overlays: [OverlayLayer], subtitles: SubtitleTrack?, stickers: StickerTrack?) {
        self.timeRange = timeRange
        self.main = main
        self.overlays = overlays
        self.subtitles = subtitles
        self.stickers = stickers
        self.requiredSourceTrackIDs = ([main.trackID] + overlays.map(\.trackID)).map { NSNumber(value: $0) }
    }
}

/// Filters drawn with Core Image: color matrices and styles. The same code serves the preview and the export.
enum FilterRenderer {
    static func apply(_ id: Int, pct: Double, to img: CIImage) -> CIImage {
        if id == 0 || pct <= 0 { return img }
        let extent = img.extent
        if !Filters.isStyle(id) {
            let m = Filters.mix(Filters.identity, Filters.matrix(id), max(0, min(100, pct)) / 100)
            let f = CIFilter.colorMatrix()
            f.inputImage = img
            f.rVector = CIVector(x: m[0], y: m[1], z: m[2], w: m[3])
            f.gVector = CIVector(x: m[5], y: m[6], z: m[7], w: m[8])
            f.bVector = CIVector(x: m[10], y: m[11], z: m[12], w: m[13])
            f.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)
            f.biasVector = CIVector(x: m[4] / 255, y: m[9] / 255, z: m[14] / 255, w: 0)
            return (f.outputImage ?? img).cropped(to: extent)
        }
        let styled = style(id, img).cropped(to: extent)
        if pct >= 99.5 { return styled }
        let d = CIFilter.dissolveTransition()
        d.inputImage = img
        d.targetImage = styled
        d.time = Float(pct / 100)
        return (d.outputImage ?? styled).cropped(to: extent)
    }

    private static func gray(_ img: CIImage) -> CIImage { img.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0]) }

    private static func edges(_ img: CIImage, _ k: Double) -> CIImage {
        img.applyingFilter("CIEdges", parameters: [kCIInputIntensityKey: k])
    }

    private static func style(_ id: Int, _ img: CIImage) -> CIImage {
        let e = img.extent
        let short = min(e.width, e.height)
        switch id {
        case 100: // anime: flat colors and dark outlines
            let flat = img.applyingFilter("CIMedianFilter").applyingFilter("CIColorPosterize", parameters: ["inputLevels": 7])
                .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1.35, kCIInputContrastKey: 1.08])
            let ink = gray(edges(img.applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: short / 500]).cropped(to: e), 6))
                .applyingFilter("CIColorInvert")
            return flat.applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: ink])
        case 101:
            return img.applyingFilter("CIComicEffect")
        case 105: // sketch: pencil lines on white
            let lines = img.applyingFilter("CILineOverlay", parameters: ["inputNRNoiseLevel": 0.05, "inputEdgeIntensity": 1.2,
                                                                        "inputThreshold": 0.12, "inputContrast": 60])
            return lines.composited(over: CIImage(color: .white).cropped(to: e))
        case 107: // pop art
            return img.applyingFilter("CIColorPosterize", parameters: ["inputLevels": 4])
                .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1.9, kCIInputContrastKey: 1.2])
        case 108: // neon outline
            return edges(img, 8).applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 2.2, kCIInputBrightnessKey: 0.05])
                .composited(over: CIImage(color: .black).cropped(to: e))
        case 109: // watercolor
            return img.applyingFilter("CIMedianFilter").applyingFilter("CIMedianFilter")
                .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: short / 400]).cropped(to: e)
                .applyingFilter("CIColorPosterize", parameters: ["inputLevels": 10])
                .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0.85, kCIInputBrightnessKey: 0.05])
        case 110: // oil
            return img.applyingFilter("CIMorphologyMaximum", parameters: [kCIInputRadiusKey: max(1, short / 500)])
                .applyingFilter("CIMorphologyMinimum", parameters: [kCIInputRadiusKey: max(1, short / 500)])
                .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1.25])
        case 111: // glitch: color channels shifted apart
            let dx = short / 120
            let zero = CIVector(x: 0, y: 0, z: 0, w: 0)
            let r = img.applyingFilter("CIColorMatrix", parameters: ["inputGVector": zero, "inputBVector": zero])
                .transformed(by: CGAffineTransform(translationX: dx, y: 0))
            let gb = img.applyingFilter("CIColorMatrix", parameters: ["inputRVector": zero])
                .transformed(by: CGAffineTransform(translationX: -dx, y: 0))
            return r.applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: gb]).cropped(to: e)
        case 112: // emboss
            let k = CIVector(values: [-2, -1, 0, -1, 1, 1, 0, 1, 2], count: 9)
            return gray(img).applyingFilter("CIConvolution3X3", parameters: [kCIInputWeightsKey: k, kCIInputBiasKey: 0.0]).cropped(to: e)
        case 113: // duotone
            return img.applyingFilter("CIFalseColor", parameters: ["inputColor0": CIColor(red: 0.16, green: 0.08, blue: 0.4),
                                                                   "inputColor1": CIColor(red: 1, green: 0.55, blue: 0.7)])
        case 114: // manga: halftone dots
            return gray(img).applyingFilter("CIColorControls", parameters: [kCIInputContrastKey: 1.3])
                .applyingFilter("CIDotScreen", parameters: [kCIInputWidthKey: max(4, short / 110), kCIInputSharpnessKey: 0.7])
        default:
            return img
        }
    }
}

/// Composes every frame: the clip (crop, filter, transition) fitted into the output frame, windows over it,
/// and subtitles on top.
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
    private let context: CIContext = {
        if let device = MTLCreateSystemDefaultDevice() {
            return CIContext(mtlDevice: device, options: [.cacheIntermediates: false, .priorityRequestLow: false])
        }
        return CIContext(options: [.cacheIntermediates: false])
    }()
    /// Bumped by `cancelAllPendingVideoCompositionRequests`: queued frames of an older generation are dropped.
    private let generationLock = NSLock()
    private var generation = 0

    private var currentGeneration: Int {
        generationLock.lock()
        defer { generationLock.unlock() }
        return generation
    }
    private let colorSpace = CGColorSpaceCreateDeviceRGB()

    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}

    private static func oriented(_ buf: CVPixelBuffer, _ o: CGImagePropertyOrientation) -> CIImage {
        let v = CIImage(cvPixelBuffer: buf).oriented(o)
        return v.transformed(by: CGAffineTransform(translationX: -v.extent.minX, y: -v.extent.minY))
    }

    private static func fade(_ img: CIImage, to cover: CIImage, amount: Double, frame: CGRect) -> CIImage {
        let mask = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: amount)).cropped(to: frame)
        return cover.cropped(to: frame).applyingFilter("CIBlendWithAlphaMask", parameters: [kCIInputMaskImageKey: mask,
                                                                                            kCIInputBackgroundImageKey: img])
    }

    private func drawMain(_ m: MainLayer, _ buf: CVPixelBuffer, size: CGSize, time: Double) -> CIImage {
        var v = Self.oriented(buf, m.orientation)
        if m.hasCrop {
            // Crop fractions are measured from the top-left; Core Image counts from the bottom.
            let w = v.extent.width, h = v.extent.height
            let r = CGRect(x: m.crop[0] * w, y: (1 - m.crop[3]) * h, width: (m.crop[2] - m.crop[0]) * w, height: (m.crop[3] - m.crop[1]) * h)
            v = v.cropped(to: r).transformed(by: CGAffineTransform(translationX: -r.minX, y: -r.minY))
        }
        // Scale to the output first: filters then work on at most the output size, not on a 4K source frame.
        let s = min(size.width / v.extent.width, size.height / v.extent.height)
        v = v.transformed(by: CGAffineTransform(scaleX: s, y: s))
        v = v.transformed(by: CGAffineTransform(translationX: -v.extent.minX, y: -v.extent.minY))
        v = FilterRenderer.apply(m.filter, pct: m.filterPct, to: v)
        v = v.transformed(by: CGAffineTransform(translationX: (size.width - v.extent.width) / 2, y: (size.height - v.extent.height) / 2))
        let frame = CGRect(origin: .zero, size: size)
        let black = CIImage(color: .black).cropped(to: frame)

        // Transition: half at the end of the previous part, half at the start of this one.
        let local = time - m.clipStart
        var mode = 0, k = 0.0, leaving = false
        if m.inMode > 0 {
            let half = min(m.inLength / 2, m.clipDuration / 2)
            if half > 0 && local < half {
                mode = m.inMode
                k = 1 - local / half
            }
        }
        if mode == 0 && m.outMode > 0 {
            let half = min(m.outLength / 2, m.clipDuration / 2)
            let from = m.clipDuration - half
            if half > 0 && local > from {
                mode = m.outMode
                k = min(1, (local - from) / half)
                leaving = true
            }
        }
        let base = v.composited(over: black)
        guard mode > 0, k > 0 else { return base }
        let e = Transitions.ease(k)
        switch mode {
        case 1: return Self.fade(base, to: CIImage(color: .black), amount: e, frame: frame)
        case 2: return Self.fade(base, to: CIImage(color: .white), amount: e, frame: frame)
        case 3: // slide: the old part leaves to the left, the new one comes from the right
            let dx = (leaving ? -1 : 1) * e * size.width
            return v.transformed(by: CGAffineTransform(translationX: dx, y: 0)).composited(over: black).cropped(to: frame)
        default: // zoom in with a fade
            let sc = 1 + 0.5 * e
            let zt = CGAffineTransform(translationX: -size.width / 2, y: -size.height / 2)
                .concatenating(CGAffineTransform(scaleX: sc, y: sc))
                .concatenating(CGAffineTransform(translationX: size.width / 2, y: size.height / 2))
            let z = v.transformed(by: zt).composited(over: black).cropped(to: frame)
            return Self.fade(z, to: CIImage(color: .black), amount: 0.7 * e, frame: frame)
        }
    }

    private func drawOverlay(_ o: OverlayLayer, _ buf: CVPixelBuffer, size: CGSize, time: Double) -> CIImage? {
        var v = Self.oriented(buf, o.orientation)
        let st = o.state(at: time)
        if o.hasCrop {
            let w = v.extent.width, h = v.extent.height
            let r = CGRect(x: o.crop[0] * w, y: (1 - o.crop[3]) * h, width: (o.crop[2] - o.crop[0]) * w, height: (o.crop[3] - o.crop[1]) * h)
            v = v.cropped(to: r).transformed(by: CGAffineTransform(translationX: -r.minX, y: -r.minY))
        }
        if o.shape == 2 {
            // Circle: a centered square.
            let s = min(v.extent.width, v.extent.height)
            let r = CGRect(x: (v.extent.width - s) / 2, y: (v.extent.height - s) / 2, width: s, height: s)
            v = v.cropped(to: r).transformed(by: CGAffineTransform(translationX: -r.minX, y: -r.minY))
        }
        let targetW = max(8, size.width * st.scale)
        let s = targetW / v.extent.width
        v = v.transformed(by: CGAffineTransform(scaleX: s, y: s))
        v = v.transformed(by: CGAffineTransform(translationX: -v.extent.minX, y: -v.extent.minY))
        v = FilterRenderer.apply(o.filter, pct: o.filterPct, to: v)
        let ext = v.extent
        if o.shape > 0 {
            let radius = o.shape == 2 ? min(ext.width, ext.height) / 2 : min(ext.width, ext.height) * 0.12
            let gen = CIFilter.roundedRectangleGenerator()
            gen.extent = ext
            gen.radius = Float(radius)
            gen.color = .white
            if let mask = gen.outputImage {
                v = v.applyingFilter("CIBlendWithMask", parameters: [kCIInputMaskImageKey: mask,
                                                                     kCIInputBackgroundImageKey: CIImage.empty()])
            }
        }
        if st.alpha < 0.999 {
            v = v.applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: CGFloat(max(0, st.alpha)))])
        }
        let cx = CGFloat(st.cx) * size.width, cy = (1 - CGFloat(st.cy)) * size.height
        let angle = CGFloat(-st.rot * Double.pi / 180)
        let t = CGAffineTransform(translationX: -ext.midX, y: -ext.midY)
            .concatenating(CGAffineTransform(rotationAngle: angle))
            .concatenating(CGAffineTransform(translationX: cx, y: cy))
        return v.transformed(by: t)
    }

    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        let started = currentGeneration
        queue.async { [self] in
            // After a seek the player cancels what it asked for before: skip those frames instead of drawing them.
            if started != currentGeneration {
                request.finishCancelledRequest()
                return
            }
            autoreleasepool {
                guard let inst = request.videoCompositionInstruction as? FrameInstruction,
                      let out = request.renderContext.newPixelBuffer() else {
                    request.finish(with: NSError(domain: "Mariko", code: 1))
                    return
                }
                let size = request.renderContext.size
                let frame = CGRect(origin: .zero, size: size)
                let t = request.compositionTime.seconds
                var image: CIImage
                if let src = request.sourceFrame(byTrackID: inst.main.trackID) {
                    image = drawMain(inst.main, src, size: size, time: t)
                } else {
                    image = CIImage(color: .black).cropped(to: frame)
                }
                for o in inst.overlays {
                    if let buf = request.sourceFrame(byTrackID: o.trackID), let ov = drawOverlay(o, buf, size: size, time: t) {
                        image = ov.composited(over: image)
                    }
                }
                if let st = inst.stickers {
                    image = st.draw(over: image, at: t, canvas: size)
                }
                if let subs = inst.subtitles, let sub = subs.image(at: t, canvas: size) {
                    image = sub.composited(over: image)
                }
                context.render(image.cropped(to: frame), to: out, bounds: frame, colorSpace: colorSpace)
                request.finish(withComposedVideoFrame: out)
            }
        }
    }

    func cancelAllPendingVideoCompositionRequests() {
        generationLock.lock()
        generation += 1
        generationLock.unlock()
    }
}

/// Builds the playable/exportable composition from the timeline.
enum CompositionBuilder {
    struct Built {
        let asset: AVMutableComposition
        let video: AVMutableVideoComposition
        let audioMix: AVAudioMix?
        let layout: TrackLayout
    }

    /// Where every clip and window sits in the composition. Visual settings (filters, crop, transitions,
    /// window position) can change without rebuilding the composition: only the instructions are made again.
    struct TrackLayout {
        struct MainSlot {
            let range: CMTimeRange
            let trackID: CMPersistentTrackID
            let orientation: CGImagePropertyOrientation
            let clipIndex: Int
        }

        struct OverlaySlot {
            let range: CMTimeRange
            let trackID: CMPersistentTrackID
            let orientation: CGImagePropertyOrientation
            let overlayIndex: Int
        }

        var mains: [MainSlot] = []
        var overlays: [OverlaySlot] = []
        /// Length of the whole composition: the instructions must reach it, or the player refuses the item.
        var end: CMTime = .zero
    }

    static func orientation(_ t: CGAffineTransform) -> CGImagePropertyOrientation {
        let angle = atan2(t.b, t.a) * 180 / .pi
        switch Int(angle.rounded()) {
        case 90: return .right
        case -90, 270: return .left
        case 180, -180: return .down
        default: return .up
        }
    }

    private static let scale: CMTimeScale = 60000
    private static func cm(_ s: Double) -> CMTime { CMTime(seconds: s, preferredTimescale: scale) }
    private static func ticks(_ t: CMTime) -> Int64 { CMTimeConvertScale(t, timescale: scale, method: .roundHalfAwayFromZero).value }

    static func build(project: Project, renderSize: CGSize, fps: Int, subtitles: SubtitleTrack?,
                      stickers: StickerTrack? = nil) async throws -> Built {
        let clips = project.clips
        let comp = AVMutableComposition()
        guard let vTrack = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw EditorError.exportFailed
        }
        var aTrack: AVMutableCompositionTrack?
        var layout = TrackLayout()
        var cursor = CMTime.zero
        for (i, clip) in clips.enumerated() {
            let asset = AVURLAsset(url: clip.url)
            guard let src = try await asset.loadTracks(withMediaType: .video).first else { throw EditorError.noVideoTrack }
            let transform = try await src.load(.preferredTransform)
            let span = min(clip.srcSpan, max(0.05, clip.srcDuration - clip.srcStart))
            let srcRange = CMTimeRange(start: cm(clip.srcStart), duration: cm(span))
            let target = abs(clip.speed - 1) < 0.001 ? srcRange.duration : cm(clip.duration)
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
            layout.mains.append(.init(range: CMTimeRange(start: cursor, duration: target), trackID: vTrack.trackID,
                                      orientation: orientation(transform), clipIndex: i))
            cursor = cursor + target
        }
        let total = cursor

        // Windows over the video: each on its own track, trimmed to the timeline.
        var overlayAudio: [(item: OverlayItem, audio: AVMutableCompositionTrack)] = []
        for (index, o) in project.overlays.enumerated() {
            let start = max(0, o.start)
            let speed = max(0.25, min(4, o.speed))
            let len = min(o.duration, total.seconds - start, (o.srcDuration - o.srcStart) / speed)
            guard len > 0.05 else { continue }
            let asset = AVURLAsset(url: o.url)
            guard let src = try await asset.loadTracks(withMediaType: .video).first,
                  let t = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else { continue }
            let transform = try await src.load(.preferredTransform)
            let range = CMTimeRange(start: cm(o.srcStart), duration: cm(len * speed))
            let placed = CMTimeRange(start: cm(start), duration: range.duration)
            try t.insertTimeRange(range, of: src, at: cm(start))
            if abs(speed - 1) > 0.001 { t.scaleTimeRange(placed, toDuration: cm(len)) }
            if let a = try await asset.loadTracks(withMediaType: .audio).first,
               let track = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
                try track.insertTimeRange(range, of: a, at: cm(start))
                if abs(speed - 1) > 0.001 { track.scaleTimeRange(placed, toDuration: cm(len)) }
                overlayAudio.append((o, track))
            }
            layout.overlays.append(.init(range: CMTimeRange(start: cm(start), duration: cm(len)), trackID: t.trackID,
                                         orientation: orientation(transform), overlayIndex: index))
        }

        // Sound: the video's own track plus added tracks and windows, never longer than the video.
        var params: [AVMutableAudioMixInputParameters] = []
        if let aTrack {
            let p = AVMutableAudioMixInputParameters(track: aTrack)
            let vol = project.origVolPct / 100
            let base = Float(min(1, vol))
            p.setVolume(base, at: .zero)
            // Mute the video sound while tracks or windows with "mute" play.
            let ducks = project.audios.filter(\.muteVideo).map { ($0.start, min($0.end(total: total.seconds), total.seconds)) }
                + project.overlays.filter(\.muteVideo).map { ($0.start, min($0.end, total.seconds)) }
            var merged: [(Double, Double)] = []
            for r in ducks.filter({ $0.1 > $0.0 }).sorted(by: { $0.0 < $1.0 }) {
                if let l = merged.last, r.0 <= l.1 { merged[merged.count - 1].1 = max(l.1, r.1) } else { merged.append(r) }
            }
            for r in merged {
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
            let from = max(0, min(a.srcStart, fileDur.seconds - 0.05))
            let pass = max(0.05, min(a.duration, fileDur.seconds - from))
            var at = a.start
            while at < end - 0.02 {
                let len = min(pass, end - at)
                if len <= 0.02 { break }
                try t.insertTimeRange(CMTimeRange(start: cm(from), duration: cm(len)), of: src, at: cm(at))
                at += len
                if !a.loop { break }
            }
            let p = AVMutableAudioMixInputParameters(track: t)
            let vol = a.volPct / 100
            p.setVolume(Float(min(1, vol)), at: .zero)
            p.audioTapProcessor = AudioTap.make(kind: a.fx, gain: max(1, vol))
            params.append(p)
        }
        for o in overlayAudio {
            let p = AVMutableAudioMixInputParameters(track: o.audio)
            let vol = o.item.volPct / 100
            p.setVolume(Float(min(1, vol)), at: .zero)
            p.audioTapProcessor = AudioTap.make(kind: 0, gain: max(1, vol))
            params.append(p)
        }
        let mix = AVMutableAudioMix()
        mix.inputParameters = params
        layout.end = comp.duration
        let video = videoComposition(project: project, layout: layout, renderSize: renderSize, fps: fps,
                                     subtitles: subtitles, stickers: stickers)
        return Built(asset: comp, video: video, audioMix: params.isEmpty ? nil : mix, layout: layout)
    }

    /// Instructions for the current visual settings: the timeline is split at every clip and window border,
    /// tiled without gaps up to the end of the composition.
    static func videoComposition(project: Project, layout: TrackLayout, renderSize: CGSize, fps: Int,
                                 subtitles: SubtitleTrack?, stickers: StickerTrack?) -> AVMutableVideoComposition {
        let clips = project.clips
        let overlays: [(range: CMTimeRange, layer: OverlayLayer)] = layout.overlays.compactMap { slot in
            guard project.overlays.indices.contains(slot.overlayIndex) else { return nil }
            let o = project.overlays[slot.overlayIndex]
            return (slot.range, OverlayLayer(trackID: slot.trackID, orientation: slot.orientation, start: slot.range.start.seconds,
                                             motion: o.keys, fixed: MotionState(cx: o.cx, cy: o.cy, scale: o.scale, rot: o.rot, alpha: o.alpha),
                                             shape: o.shape, filter: o.filter, filterPct: o.filterPct,
                                             crop: [o.cropL, o.cropT, o.cropR, o.cropB]))
        }
        let endTicks = ticks(layout.end)
        var instructions: [FrameInstruction] = []
        for (n, slot) in layout.mains.enumerated() where clips.indices.contains(slot.clipIndex) {
            let clip = clips[slot.clipIndex]
            let next = slot.clipIndex + 1 < clips.count ? clips[slot.clipIndex + 1] : nil
            let layer = MainLayer(trackID: slot.trackID, orientation: slot.orientation,
                                  crop: [clip.cropL, clip.cropT, clip.cropR, clip.cropB],
                                  filter: clip.filter, filterPct: clip.filterPct,
                                  clipStart: slot.range.start.seconds, clipDuration: slot.range.duration.seconds,
                                  inMode: clip.trans, inLength: clip.transDur,
                                  outMode: next?.trans ?? 0, outLength: next?.transDur ?? 0)
            let a = ticks(slot.range.start)
            var b = ticks(slot.range.end)
            if n == layout.mains.count - 1 { b = max(b, endTicks) }
            var cuts = Set([a, b])
            for o in overlays {
                for x in [ticks(o.range.start), ticks(o.range.end)] where x > a && x < b { cuts.insert(x) }
            }
            let sorted = cuts.sorted()
            for k in 0..<(sorted.count - 1) {
                let r = CMTimeRange(start: CMTime(value: sorted[k], timescale: scale), end: CMTime(value: sorted[k + 1], timescale: scale))
                if r.duration.value <= 0 { continue }
                let mid = r.start.seconds + r.duration.seconds / 2
                let active = overlays.filter { mid >= $0.range.start.seconds && mid < $0.range.end.seconds }.map(\.layer)
                instructions.append(FrameInstruction(timeRange: r, main: layer, overlays: active, subtitles: subtitles, stickers: stickers))
            }
        }
        let video = AVMutableVideoComposition()
        video.customVideoCompositorClass = MarikoCompositor.self
        // HDR / Dolby Vision sources are tone-mapped to SDR BT.709: the compositor and the export work in SDR.
        video.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
        video.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
        video.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
        video.renderSize = renderSize
        video.frameDuration = CMTime(value: 1, timescale: CMTimeScale(max(1, fps)))
        video.instructions = instructions
        return video
    }
}

/// Renders the final video file with AVAssetWriter, so the bitrate (compression) can be chosen.
enum Exporter {
    /// Compression levels: smaller file, normal, better picture.
    static let compressionNames = ["Smaller file", "Normal", "Better picture"]
    /// H.264 bits per pixel per frame for each level.
    private static let bitsPerPixel: [Double] = [0.05, 0.09, 0.15]

    /// Average video bitrate in bits per second.
    static func bitrate(for size: CGSize, fps: Int, compression: Int) -> Int {
        let bpp = bitsPerPixel[max(0, min(bitsPerPixel.count - 1, compression))]
        return max(500_000, Int(Double(size.width * size.height) * Double(max(1, fps)) * bpp))
    }

    /// Expected file size in bytes (video, 192 kbit/s sound and 5 % for the container).
    static func estimatedBytes(size: CGSize, fps: Int, compression: Int, duration: Double) -> Int64 {
        let bits = Double(bitrate(for: size, fps: fps, compression: compression) + 192_000) * max(0, duration)
        return Int64(bits / 8 * 1.05)
    }

    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        /// Returns true the first time only.
        func setOnce() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if value { return false }
            value = true
            return true
        }
    }

    /// Feeds one reader output into one writer input until the source ends.
    private static func drain(_ output: AVAssetReaderOutput, into input: AVAssetWriterInput, label: String,
                              onTime: @escaping @Sendable (Double) -> Void) async {
        let queue = DispatchQueue(label: "mariko.export." + label)
        let finished = Flag()
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            input.requestMediaDataWhenReady(on: queue) {
                while input.isReadyForMoreMediaData {
                    guard let buf = output.copyNextSampleBuffer(), input.append(buf) else {
                        input.markAsFinished()
                        if finished.setOnce() { cont.resume() }
                        return
                    }
                    onTime(CMSampleBufferGetPresentationTimeStamp(buf).seconds)
                }
            }
        }
    }

    static func export(project: Project, style: StyleSettings, quality: Int, fps: Int, compression: Int = 1,
                       progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        guard let first = project.clips.first else { throw EditorError.exportFailed }
        let size = OutputSpec.size(dispW: first.effW, dispH: first.effH, index: project.aspectIdx, quality: quality)
        try DiskSpace.require(estimatedBytes(size: size, fps: fps, compression: compression, duration: project.total))
        let subs = project.burn ? SubtitleTrack(cues: project.globalCues(), style: style) : nil
        let built = try await CompositionBuilder.build(project: project, renderSize: size, fps: fps, subtitles: subs,
                                                       stickers: project.stickers.isEmpty ? nil : StickerTrack(project.stickers))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Mariko-\(Int(Date().timeIntervalSince1970)).mp4")
        try? FileManager.default.removeItem(at: url)

        let reader = try AVAssetReader(asset: built.asset)
        let videoOut = AVAssetReaderVideoCompositionOutput(videoTracks: built.asset.tracks(withMediaType: .video),
                                                           videoSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        videoOut.videoComposition = built.video
        videoOut.alwaysCopiesSampleData = false
        reader.add(videoOut)
        var audioOut: AVAssetReaderAudioMixOutput?
        let audioTracks = built.asset.tracks(withMediaType: .audio)
        if !audioTracks.isEmpty {
            let out = AVAssetReaderAudioMixOutput(audioTracks: audioTracks, audioSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 2,
                AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false,
            ])
            out.audioMix = built.audioMix
            out.audioTimePitchAlgorithm = .spectral
            out.alwaysCopiesSampleData = false
            reader.add(out)
            audioOut = out
        }

        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true
        let videoIn = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: Int(size.width),
            AVVideoHeightKey: Int(size.height),
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitrate(for: size, fps: fps, compression: compression),
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoExpectedSourceFrameRateKey: fps,
                AVVideoMaxKeyFrameIntervalKey: fps * 2,
            ],
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
        ])
        videoIn.expectsMediaDataInRealTime = false
        writer.add(videoIn)
        var audioIn: AVAssetWriterInput?
        if audioOut != nil {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 192_000,
            ])
            input.expectsMediaDataInRealTime = false
            writer.add(input)
            audioIn = input
        }

        guard reader.startReading() else { throw reader.error ?? EditorError.exportFailed }
        guard writer.startWriting() else { throw writer.error ?? EditorError.exportFailed }
        writer.startSession(atSourceTime: .zero)
        let total = max(0.1, built.asset.duration.seconds)
        let readerRef = reader
        let writerRef = writer
        let audioPair = (audioOut, audioIn)
        await withTaskCancellationHandler {
            await withTaskGroup(of: Void.self) { group in
                group.addTask {
                    await drain(videoOut, into: videoIn, label: "video") { t in progress(min(1, max(0, t / total))) }
                }
                if let out = audioPair.0, let input = audioPair.1 {
                    group.addTask { await drain(out, into: input, label: "audio") { _ in } }
                }
            }
        } onCancel: {
            readerRef.cancelReading()
        }
        if Task.isCancelled || readerRef.status == .cancelled {
            writerRef.cancelWriting()
            try? FileManager.default.removeItem(at: url)
            throw CancellationError()
        }
        if readerRef.status == .failed {
            writerRef.cancelWriting()
            try? FileManager.default.removeItem(at: url)
            throw readerRef.error ?? EditorError.exportFailed
        }
        await writerRef.finishWriting()
        guard writerRef.status == .completed else {
            try? FileManager.default.removeItem(at: url)
            throw writerRef.error ?? EditorError.exportFailed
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
