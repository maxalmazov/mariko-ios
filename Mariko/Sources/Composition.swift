import AVFoundation
import CoreImage
import CoreImage.CIFilterBuiltins
import Metal
import os
import Photos
import UIKit

/// Subtitles for one render: global cue times and the style, with a small image cache.
/// `@unchecked Sendable`: `cues` and `style` are immutable; the image cache is only touched under `lock`.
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
            guard let r = SubtitleRenderer.render(cue.text, style: style, canvas: size, active: active, marks: cue.marks) else { return nil }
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
struct MainLayer: Sendable {
    let trackID: CMPersistentTrackID
    let orientation: CGImagePropertyOrientation
    /// The visible part of the frame: crop, shake correction and face following.
    let window: PictureWindow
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
    /// Set for a photo part: drawn from the image instead of a video frame.
    var photo: PhotoSource? = nil
    var color = ColorAdjust()
    var mask = VideoMask()
    var backdrop = Backdrop()
    /// See `Clip.stillCrop`.
    var stillCrop: CGRect? = nil
}

/// The other picture of a dissolve and its place on the timeline.
struct DissolveLayer: Sendable {
    let other: MainLayer
    /// The other picture is the next part (before the cut), not the previous one (after it).
    let isOtherNext: Bool
    let cut: Double
    let half: Double
}

/// A photo part for the compositor.
struct PhotoSource: Sendable {
    let url: URL
    let fill: Bool
    let keys: [MotionKey]
}

/// A video window drawn over the main clip.
struct OverlayLayer: Sendable {
    /// Set for a photo: drawn from the image instead of a video frame.
    var photo: URL? = nil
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
    var color = ColorAdjust()
    var chroma = ChromaKey()
    var mask = VideoMask()

    var hasCrop: Bool { crop[0] > 0.001 || crop[1] > 0.001 || crop[2] < 0.999 || crop[3] < 0.999 }

    func state(at time: Double) -> MotionState { Motion.state(of: motion, at: time - start, fallback: fixed) }
}

/// One interval of the timeline with everything the compositor needs to draw it.
/// `@unchecked Sendable`: an NSObject subclass (required by AVFoundation) with only immutable properties.
final class FrameInstruction: NSObject, AVVideoCompositionInstructionProtocol, @unchecked Sendable {
    let timeRange: CMTimeRange
    let enablePostProcessing = false
    let containsTweening = true
    let requiredSourceTrackIDs: [NSValue]?
    let passthroughTrackID = kCMPersistentTrackID_Invalid
    /// Nil after the end of the video, where only a longer sound plays: the picture is black.
    let main: MainLayer?
    let overlays: [OverlayLayer]
    let subtitles: SubtitleTrack?
    let stickers: StickerTrack?
    let titles: TitleTrack?
    /// Set around a cut with a dissolve.
    let dissolve: DissolveLayer?

    init(timeRange: CMTimeRange, main: MainLayer?, overlays: [OverlayLayer], subtitles: SubtitleTrack?, stickers: StickerTrack?,
         titles: TitleTrack? = nil, dissolve: DissolveLayer? = nil) {
        self.titles = titles
        self.dissolve = dissolve
        self.timeRange = timeRange
        self.main = main
        self.overlays = overlays
        self.subtitles = subtitles
        self.stickers = stickers
        // A photo part has no video frames to wait for.
        let parts: [CMPersistentTrackID] = [main, dissolve?.other].compactMap { $0 }.filter { $0.photo == nil }.map(\.trackID)
        let windows: [CMPersistentTrackID] = overlays.filter { $0.photo == nil }.map(\.trackID)
        self.requiredSourceTrackIDs = (parts + windows).map { NSNumber(value: $0) }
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
/// `@unchecked Sendable`: AVFoundation calls it from its own threads; drawing runs on `queue`,
/// the generation counter is behind `generationLock`, and CIContext is thread-safe.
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

    /// The main picture: a video frame or a photo, cropped, zoomed (photos), scaled and filtered, with transitions.
    private func drawMain(_ m: MainLayer, _ source: CIImage, size: CGSize, time: Double) -> CIImage {
        var v = source
        if !m.window.isWhole {
            // Fractions are measured from the top-left; Core Image counts from the bottom.
            let w = v.extent.width, h = v.extent.height
            let seen = m.window.rect(at: time - m.clipStart, frame: v.extent.size, outputAspect: size.width / max(1, size.height))
            let r = CGRect(x: seen.minX * w, y: (1 - seen.maxY) * h, width: seen.width * w, height: seen.height * h)
            v = v.cropped(to: r).transformed(by: CGAffineTransform(translationX: -r.minX, y: -r.minY))
        }
        if let photo = m.photo {
            // Slow zoom / pan: the part of the photo shown at this moment.
            let st = PhotoMotion.state(of: photo.keys, at: time - m.clipStart)
            let r = PhotoMotion.visibleRect(imageSize: v.extent.size, zoom: st.scale, cx: st.cx, cy: st.cy)
            v = v.cropped(to: r).transformed(by: CGAffineTransform(translationX: -r.minX, y: -r.minY))
        }
        // Scale to the output first: filters then work on at most the output size, not on a 4K source frame.
        let s = PhotoMotion.scale(source: v.extent.size, canvas: size, fill: m.photo?.fill ?? false)
        v = v.transformed(by: CGAffineTransform(scaleX: s, y: s))
        v = v.transformed(by: CGAffineTransform(translationX: -v.extent.minX, y: -v.extent.minY))
        v = m.color.apply(to: v)
        v = FilterRenderer.apply(m.filter, pct: m.filterPct, to: v)
        v = m.mask.apply(to: v)
        v = v.transformed(by: CGAffineTransform(translationX: (size.width - v.extent.width) / 2, y: (size.height - v.extent.height) / 2))
        let frame = CGRect(origin: .zero, size: size)
        // Filling may leave the picture larger than the frame.
        v = v.cropped(to: frame)
        let black = CIImage(color: .black).cropped(to: frame)
        var under: CIImage?
        if m.backdrop.kind != .black, Backdrop.isNeeded(for: v.extent.size, in: size, isMasked: m.mask.isOn) {
            under = m.backdrop.image(from: Self.plainPicture(m, source, size: size, time: time), canvas: size) { small in
                FilterRenderer.apply(m.filter, pct: m.filterPct, to: m.color.apply(to: small))
            }
        }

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
        let base = v.composited(over: under ?? black)
        // The background moves together with the picture.
        if under != nil { v = base.cropped(to: frame) }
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

    /// The picture without zoom, motion and mask: what the blurred background is made from.
    private static func plainPicture(_ m: MainLayer, _ source: CIImage, size: CGSize, time: Double) -> CIImage {
        let w = source.extent.width, h = source.extent.height
        let seen = m.stillCrop ?? m.window.rect(at: time - m.clipStart, frame: source.extent.size,
                                                outputAspect: size.width / max(1, size.height), isZoomed: false)
        let r = CGRect(x: seen.minX * w, y: (1 - seen.maxY) * h, width: seen.width * w, height: seen.height * h)
        return source.cropped(to: r).transformed(by: CGAffineTransform(translationX: -r.minX, y: -r.minY))
    }

    /// The finished picture of one part; nil when its frame did not come.
    private func picture(of m: MainLayer, _ request: AVAsynchronousVideoCompositionRequest, size: CGSize, time: Double) -> CIImage? {
        if let photo = m.photo, let cg = PhotoCache.image(photo.url, maxSide: Int(max(size.width, size.height) * 1.5)) {
            return drawMain(m, CIImage(cgImage: cg), size: size, time: time)
        }
        guard let src = request.sourceFrame(byTrackID: m.trackID) else { return nil }
        return drawMain(m, Self.oriented(src, m.orientation), size: size, time: time)
    }

    /// Both pictures of a dissolve, mixed by the time.
    private static func mix(_ main: CIImage, _ d: DissolveLayer, _ other: CIImage, time: Double, frame: CGRect) -> CIImage {
        let amount = Dissolve.amount(at: time, cut: d.cut, half: d.half)
        let f = CIFilter.dissolveTransition()
        f.inputImage = d.isOtherNext ? main : other
        f.targetImage = d.isOtherNext ? other : main
        f.time = Float(amount)
        return (f.outputImage ?? main).cropped(to: frame)
    }

    /// The picture of a window before anything is done to it; nil when its frame did not come.
    private static func source(of o: OverlayLayer, _ request: AVAsynchronousVideoCompositionRequest, size: CGSize) -> CIImage? {
        if let photo = o.photo { return PhotoCache.image(photo, maxSide: Int(max(size.width, size.height) * 1.5)).map { CIImage(cgImage: $0) } }
        return request.sourceFrame(byTrackID: o.trackID).map { oriented($0, o.orientation) }
    }

    private func drawOverlay(_ o: OverlayLayer, _ source: CIImage, size: CGSize, time: Double) -> CIImage? {
        var v = source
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
        v = o.chroma.apply(to: v)
        v = o.color.apply(to: v)
        v = FilterRenderer.apply(o.filter, pct: o.filterPct, to: v)
        v = o.mask.apply(to: v)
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
                var image = inst.main.flatMap { picture(of: $0, request, size: size, time: t) } ?? CIImage(color: .black).cropped(to: frame)
                if let d = inst.dissolve, let other = picture(of: d.other, request, size: size, time: t) {
                    image = Self.mix(image, d, other, time: t, frame: frame)
                }
                for o in inst.overlays {
                    if let source = Self.source(of: o, request, size: size), let ov = drawOverlay(o, source, size: size, time: t) {
                        image = ov.composited(over: image)
                    }
                }
                if let st = inst.stickers {
                    image = st.draw(over: image, at: t, canvas: size)
                }
                if let titles = inst.titles {
                    image = titles.draw(over: image, at: t, canvas: size)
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

        struct DissolveSlot {
            /// The part that appears.
            let clipIndex: Int
            /// Seconds on each side of the cut.
            let half: Double
            /// The track with the material outside the parts; invalid between two photos.
            let trackID: CMPersistentTrackID
        }

        var mains: [MainSlot] = []
        var dissolves: [DissolveSlot] = []
        var overlays: [OverlaySlot] = []
        /// Length of the whole composition: the instructions must reach it, or the player refuses the item.
        var end: CMTime = .zero
        /// Where the video ends; a longer sound of the preview goes on after it.
        var videoEnd: CMTime = .zero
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

    /// One envelope ramp on a mix input; a ramp of no length sets the volume at that moment.
    private static func apply(_ r: Ducking.Ramp, to p: AVMutableAudioMixInputParameters) {
        if r.end - r.start < 1e-6 {
            p.setVolume(Float(r.from), at: cm(r.start))
        } else {
            p.setVolumeRamp(fromStartVolume: Float(r.from), toEndVolume: Float(r.to), timeRange: CMTimeRange(start: cm(r.start), end: cm(r.end)))
        }
    }

    private static let scale: CMTimeScale = 60000
    private static func cm(_ s: Double) -> CMTime { CMTime(seconds: s, preferredTimescale: scale) }
    private static func ticks(_ t: CMTime) -> Int64 { CMTimeConvertScale(t, timescale: scale, method: .roundHalfAwayFromZero).value }

    /// - Parameter includesWholeSound: For the preview: tracks longer than the video are heard to their end, over a black picture.
    static func build(project: Project, renderSize: CGSize, fps: Int, subtitles: SubtitleTrack?,
                      stickers: StickerTrack? = nil, titles: TitleTrack? = nil, includesWholeSound: Bool = false) async throws -> Built {
        let clips = project.clips
        let comp = AVMutableComposition()
        guard let vTrack = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw EditorError.exportFailed
        }
        var aTrack: AVMutableCompositionTrack?
        var layout = TrackLayout()
        var cursor = CMTime.zero
        for (i, clip) in clips.enumerated() {
            if clip.isPhoto {
                // A photo slot holds a stretched blank video (empty time at the end of a composition does
                // not count); the compositor draws the photo there and never asks for the blank frames.
                let length = cm(max(0.1, clip.duration))
                let blank = AVURLAsset(url: try await BlankVideo.shared.url)
                guard let blankTrack = try await blank.loadTracks(withMediaType: .video).first else { throw EditorError.noVideoTrack }
                let blankRange = CMTimeRange(start: .zero, duration: CMTime(value: 1, timescale: 1))
                try vTrack.insertTimeRange(blankRange, of: blankTrack, at: cursor)
                vTrack.scaleTimeRange(CMTimeRange(start: cursor, duration: blankRange.duration), toDuration: length)
                aTrack?.insertEmptyTimeRange(CMTimeRange(start: cursor, duration: length))
                layout.mains.append(.init(range: CMTimeRange(start: cursor, duration: length), trackID: vTrack.trackID,
                                          orientation: .up, clipIndex: i))
                cursor = cursor + length
                continue
            }
            let asset = AVURLAsset(url: clip.url)
            guard let src = try await asset.loadTracks(withMediaType: .video).first else { throw EditorError.noVideoTrack }
            let transform = try await src.load(.preferredTransform)
            let span = min(clip.srcSpan, max(0.05, clip.srcDuration - clip.srcStart))
            let srcRange = CMTimeRange(start: cm(clip.srcStart), duration: cm(span))
            let audioSource = try await asset.loadTracks(withMediaType: .audio).first
            if clip.speedCurve.count >= 2 {
                // A speed curve: short source pieces, each stretched to its share of the part.
                if audioSource != nil, aTrack == nil {
                    aTrack = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
                }
                let map = clip.timeMap
                let pieces = max(8, min(48, Int((span / 0.2).rounded(.up))))
                for k in 0..<pieces {
                    let u0 = span * Double(k) / Double(pieces), u1 = span * Double(k + 1) / Double(pieces)
                    let a = cursor + cm(map.local(sourceOffset: u0)), b = cursor + cm(map.local(sourceOffset: u1))
                    let piece = CMTimeRange(start: cm(clip.srcStart + u0), duration: cm(u1 - u0))
                    guard (b - a).seconds > 0.0005 else { continue }
                    try vTrack.insertTimeRange(piece, of: src, at: a)
                    vTrack.scaleTimeRange(CMTimeRange(start: a, duration: piece.duration), toDuration: b - a)
                    if let audioSource, let aTrack {
                        try aTrack.insertTimeRange(piece, of: audioSource, at: a)
                        aTrack.scaleTimeRange(CMTimeRange(start: a, duration: piece.duration), toDuration: b - a)
                    }
                }
                let length = cm(clip.duration)
                layout.mains.append(.init(range: CMTimeRange(start: cursor, duration: length), trackID: vTrack.trackID,
                                          orientation: orientation(transform), clipIndex: i))
                cursor = cursor + length
                continue
            }
            let target = abs(clip.speed - 1) < 0.001 ? srcRange.duration : cm(clip.duration)
            try vTrack.insertTimeRange(srcRange, of: src, at: cursor)
            if let audio = audioSource {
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
        layout.videoEnd = total
        layout.dissolves = try await addDissolves(between: clips, mains: layout.mains, to: comp)

        // Windows over the video: each on its own track, trimmed to the timeline.
        var overlayAudio: [(item: OverlayItem, audio: AVMutableCompositionTrack)] = []
        for (index, o) in project.overlays.enumerated() {
            let start = max(0, o.start)
            let speed = SpeedFmt.clamped(o.speed)
            let len = min(o.duration, total.seconds - start, (o.srcDuration - o.srcStart) / speed)
            guard len > 0.05 else { continue }
            if o.isPhoto {
                // The compositor draws it from the image: nothing to put on a track.
                layout.overlays.append(.init(range: CMTimeRange(start: cm(start), duration: cm(len)), trackID: kCMPersistentTrackID_Invalid,
                                             orientation: .up, overlayIndex: index))
                continue
            }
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

        // Sound: the video's own track plus added tracks and windows; in the export never longer than the video.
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
            // Each part's own volume and points, and silence where tracks or windows mute the video.
            let parts = layout.mains.map { m in
                VideoSoundPart(clip: clips[m.clipIndex], start: m.range.start.seconds, end: m.range.end.seconds)
            }
            for r in AudioEnvelope.videoRamps(parts: parts, muted: merged, base: Double(base)) {
                apply(r, to: p)
            }
            let noise = project.videoNoiseReduction > 0.01
                ? try await NoiseFloorStore.shared.starts(for: layout.mains.map { (clips[$0.clipIndex], $0.range.start.seconds) }) : []
            p.audioTapProcessor = AudioTap.make(kind: project.videoFx, gain: max(1, vol), eq: project.videoEq,
                                                noiseReduction: project.videoNoiseReduction, noiseStarts: noise)
            params.append(p)
        }
        // Speech for each ducking sensitivity in use.
        var speechBySensitivity: [Double: [ClosedRange<Double>]] = [:]
        func speech(_ s: Double) -> [ClosedRange<Double>] {
            if let v = speechBySensitivity[s] { return v }
            let v = Ducking.speechIntervals(in: project, bridging: DuckingPreset.bridging(sensitivity: s))
            speechBySensitivity[s] = v
            return v
        }
        for a in project.audios {
            let asset = AVURLAsset(url: a.url)
            guard let src = try await asset.loadTracks(withMediaType: .audio).first,
                  let t = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { continue }
            let fileDur = try await asset.load(.duration)
            let end = min(a.end(total: total.seconds), includesWholeSound ? .infinity : total.seconds), heardEnd = min(end, total.seconds)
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
            // Volume keys, fades and ducking as one envelope; the same ramps go into the preview and the
            // export, which both use this audio mix.
            let duck = a.duck && !a.voice
                ? Ducking.ramps(speech: speech(a.duckSensitivity), base: 1, levelPct: a.duckLevelPct,
                                attack: a.duckAttack, release: a.duckRelease, total: total.seconds)
                : []
            if duck.isEmpty && a.volumeKeys.isEmpty && a.fadeIn < 0.01 && a.fadeOut < 0.01 {
                // Constant volume: nothing more to set.
            } else {
                for r in AudioEnvelope.ramps(of: a, end: heardEnd, duck: duck) { apply(r, to: p) }
                // A fade ends with the video; the rest is heard as it is.
                if end > heardEnd + 0.1 { p.setVolume(Float(min(1, vol)), at: cm(max(a.start, heardEnd) + 0.05)) }
            }
            let noise = a.noiseReduction > 0.01
                ? [NoiseStart(time: 0, level: try await NoiseFloorStore.shared.level(of: SpeechSource(track: a)))] : []
            p.audioTapProcessor = AudioTap.make(kind: a.fx, gain: max(1, vol), eq: a.eq, noiseReduction: a.noiseReduction,
                                                noiseStarts: noise)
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
                                     subtitles: subtitles, stickers: stickers, titles: titles)
        return Built(asset: comp, video: video, audioMix: params.isEmpty ? nil : mix, layout: layout)
    }

    /// Puts the material around the cuts with a dissolve on a second picture track; without such cuts there is no track.
    private static func addDissolves(between clips: [Clip], mains: [TrackLayout.MainSlot],
                                     to comp: AVMutableComposition) async throws -> [TrackLayout.DissolveSlot] {
        var out: [TrackLayout.DissolveSlot] = []
        var track: AVMutableCompositionTrack?
        var filled = CMTime.zero
        for i in mains.indices.dropFirst() {
            let half = Dissolve.half(from: clips[i - 1], to: clips[i])
            guard half > 0 else { continue }
            let cut = mains[i].range.start
            // The next part first: it is seen before the cut.
            for (n, from) in [(i, cut - cm(half)), (i - 1, cut)] where !clips[n].isPhoto {
                let clip = clips[n]
                let asset = AVURLAsset(url: clip.url)
                guard let src = try await asset.loadTracks(withMediaType: .video).first else { throw EditorError.noVideoTrack }
                if track == nil { track = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) }
                guard let track else { throw EditorError.exportFailed }
                let whole = try await src.load(.timeRange)
                let video = whole.start.seconds...max(whole.start.seconds, whole.end.seconds)
                let pieces = n == i ? Dissolve.lead(of: clip, half: half, video: video) : Dissolve.tail(of: clip, half: half, video: video)
                for (k, p) in pieces.enumerated() {
                    // Rounded times must not overlap: inserting inside a filled place would push the rest away.
                    let at = max(filled, from + cm(p.offset))
                    let end = k == pieces.count - 1 ? from + cm(half) : from + cm(p.offset + p.length)
                    guard end > at else { continue }
                    let piece = CMTimeRange(start: cm(p.source), duration: cm(p.sourceLength))
                    try track.insertTimeRange(piece, of: src, at: at)
                    if piece.duration != end - at { track.scaleTimeRange(CMTimeRange(start: at, duration: piece.duration), toDuration: end - at) }
                    filled = end
                }
            }
            out.append(.init(clipIndex: i, half: half, trackID: track?.trackID ?? kCMPersistentTrackID_Invalid))
        }
        return out
    }

    /// Instructions for the current visual settings: the timeline is split at every clip and window border,
    /// tiled without gaps up to the end of the composition.
    static func videoComposition(project: Project, layout: TrackLayout, renderSize: CGSize, fps: Int,
                                 subtitles: SubtitleTrack?, stickers: StickerTrack?, titles: TitleTrack? = nil) -> AVMutableVideoComposition {
        let clips = project.clips
        let overlays: [(range: CMTimeRange, layer: OverlayLayer)] = layout.overlays.compactMap { slot in
            guard project.overlays.indices.contains(slot.overlayIndex) else { return nil }
            let o = project.overlays[slot.overlayIndex]
            return (slot.range, OverlayLayer(photo: o.isPhoto ? o.url : nil, trackID: slot.trackID, orientation: slot.orientation, start: slot.range.start.seconds,
                                             motion: o.keys, fixed: MotionState(cx: o.cx, cy: o.cy, scale: o.scale, rot: o.rot, alpha: o.alpha),
                                             shape: o.shape, filter: o.filter, filterPct: o.filterPct,
                                             crop: [o.cropL, o.cropT, o.cropR, o.cropB],
                                             color: o.color, chroma: o.chroma, mask: o.mask))
        }
        /// A part as the compositor draws it; `trackID`: where its frames come from.
        func layer(_ slot: TrackLayout.MainSlot, trackID: CMPersistentTrackID) -> MainLayer {
            let clip = clips[slot.clipIndex]
            let next = slot.clipIndex + 1 < clips.count ? clips[slot.clipIndex + 1] : nil
            // A dissolve is not drawn inside one part.
            func own(_ mode: Int?) -> Int { mode == Dissolve.mode ? 0 : mode ?? 0 }
            return MainLayer(trackID: trackID, orientation: slot.orientation,
                             window: PictureWindow(of: clip, vertical: Reframe.isVertical(renderSize)),
                             filter: clip.filter, filterPct: clip.filterPct,
                             clipStart: slot.range.start.seconds, clipDuration: slot.range.duration.seconds,
                             inMode: own(clip.trans), inLength: clip.transDur,
                             outMode: own(next?.trans), outLength: next?.transDur ?? 0,
                             photo: clip.isPhoto ? PhotoSource(url: clip.url, fill: clip.photoFill, keys: clip.keys) : nil,
                             color: clip.color, mask: clip.mask, backdrop: project.backdrop(of: clip),
                             stillCrop: clip.stillCrop.flatMap { c in
                                 c.count == 4 ? CGRect(x: c[0], y: c[1], width: max(0.001, c[2] - c[0]), height: max(0.001, c[3] - c[1])) : nil
                             })
        }
        let slots = Dictionary(layout.mains.filter { clips.indices.contains($0.clipIndex) }.map { ($0.clipIndex, $0) }, uniquingKeysWith: { $1 })
        /// The dissolves at the start and at the end of a part, with the stretch where the other part is seen in it.
        func dissolves(in slot: TrackLayout.MainSlot) -> [(range: ClosedRange<Double>, layer: DissolveLayer)] {
            layout.dissolves.compactMap { d in
                let isAtStart = d.clipIndex == slot.clipIndex
                guard isAtStart || d.clipIndex == slot.clipIndex + 1, let other = slots[isAtStart ? d.clipIndex - 1 : d.clipIndex] else { return nil }
                let cut = isAtStart ? slot.range.start.seconds : slot.range.end.seconds
                return (isAtStart ? cut...(cut + d.half) : (cut - d.half)...cut,
                        DissolveLayer(other: layer(other, trackID: d.trackID), isOtherNext: !isAtStart, cut: cut, half: d.half))
            }
        }
        let endTicks = ticks(layout.end), videoEndTicks = ticks(layout.videoEnd)
        // Rounding makes the sound a hair longer than the video; a real rest gets a black picture of its own.
        let hasRest = endTicks - videoEndTicks > Int64(scale) / 10
        var instructions: [FrameInstruction] = []
        for (n, slot) in layout.mains.enumerated() where clips.indices.contains(slot.clipIndex) {
            let main = layer(slot, trackID: slot.trackID)
            let around = dissolves(in: slot)
            let a = ticks(slot.range.start)
            var b = ticks(slot.range.end)
            if n == layout.mains.count - 1 { b = max(b, hasRest ? videoEndTicks : endTicks) }
            var cuts = Set([a, b])
            for o in overlays {
                for x in [ticks(o.range.start), ticks(o.range.end)] where x > a && x < b { cuts.insert(x) }
            }
            for d in around {
                for x in [ticks(cm(d.range.lowerBound)), ticks(cm(d.range.upperBound))] where x > a && x < b { cuts.insert(x) }
            }
            let sorted = cuts.sorted()
            for k in 0..<(sorted.count - 1) {
                let r = CMTimeRange(start: CMTime(value: sorted[k], timescale: scale), end: CMTime(value: sorted[k + 1], timescale: scale))
                if r.duration.value <= 0 { continue }
                let mid = r.start.seconds + r.duration.seconds / 2
                let active = overlays.filter { mid >= $0.range.start.seconds && mid < $0.range.end.seconds }.map(\.layer)
                instructions.append(FrameInstruction(timeRange: r, main: main, overlays: active, subtitles: subtitles, stickers: stickers,
                                                     titles: titles, dissolve: around.first { $0.range.contains(mid) }?.layer))
            }
        }
        if hasRest, let last = instructions.last?.timeRange.end, last.value < endTicks {
            instructions.append(FrameInstruction(timeRange: CMTimeRange(start: last, end: CMTime(value: endTicks, timescale: scale)), main: nil,
                                                 overlays: [], subtitles: nil, stickers: nil))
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

    /// Why an export could not produce a file.
    enum ExportError: LocalizedError, Equatable {
        /// The project has no video parts.
        case emptyProject
        /// The encoder refused a frame or a sound sample.
        case writerFailed(String)
        /// Decoding the source failed.
        case readerFailed(String)
        /// No frame arrived for too long.
        case stalled
        /// The device cannot encode the chosen codec.
        case codecUnsupported
        /// A subtitle track was asked for but the project has no subtitles.
        case noSubtitles
        /// Neither MP4 nor MOV accepted the subtitle track on this system.
        case subtitleTrackUnsupported
        /// Finished segments could not be put together.
        case joinFailed(String)

        var errorDescription: String? {
            switch self {
            case .emptyProject: return localized("Add a video first")
            case .writerFailed, .readerFailed, .joinFailed: return localized("Could not create the video.")
            case .stalled: return localized("Creating the video stopped responding. Try again, or choose a lower quality.")
            case .codecUnsupported: return localized("This iPhone cannot encode HEVC. Choose H.264.")
            case .noSubtitles: return localized("There are no subtitles for a subtitle track. Create subtitles or choose another subtitle option.")
            case .subtitleTrackUnsupported: return localized("A separate subtitle track could not be written on this system. Choose burned-in subtitles.")
            }
        }
    }

    /// Writes `reader`'s outputs into `writer`'s inputs and finalizes the file.
    /// Throws `CancellationError` when the task is cancelled; never reports success if a stream failed.
    /// - Parameters:
    ///   - reader: the reader behind the streams; nil when they bring samples from elsewhere.
    ///   - start: the time of the first sample.
    static func transfer(reader: AVAssetReader?, writer: AVAssetWriter, streams: [(SampleFeed, WriterSink)], start: CMTime = .zero,
                         total: Double, stallTimeout: Double = 120, progress: @escaping @Sendable (Double) -> Void) async throws {
        if let reader, !reader.startReading() { throw ExportError.readerFailed(reader.error?.localizedDescription ?? "start") }
        guard writer.startWriting() else {
            reader?.cancelReading()
            throw ExportError.writerFailed(writer.error?.localizedDescription ?? "start")
        }
        writer.startSession(atSourceTime: start)
        let cancel = CancelFlag()
        let outcomes: [DrainOutcome] = await withTaskCancellationHandler(operation: {
            await runStreams(streams, total: total, stallTimeout: stallTimeout, cancel: cancel, progress: progress)
        }, onCancel: {
            cancel.set()
        })
        if Task.isCancelled || outcomes.contains(.cancelled) && !outcomes.contains(where: { $0 == .appendFailed || $0 == .stalled }) {
            reader?.cancelReading()
            writer.cancelWriting()
            throw CancellationError()
        }
        if outcomes.contains(.appendFailed) {
            let reason = writer.error?.localizedDescription ?? reader?.error?.localizedDescription ?? "append"
            reader?.cancelReading()
            writer.cancelWriting()
            throw ExportError.writerFailed(reason)
        }
        if outcomes.contains(.stalled) {
            reader?.cancelReading()
            writer.cancelWriting()
            throw ExportError.stalled
        }
        if let reader, reader.status == .failed {
            let reason = reader.error?.localizedDescription ?? "read"
            writer.cancelWriting()
            throw ExportError.readerFailed(reason)
        }
        await writer.finishWriting()
        guard writer.status == .completed else {
            throw ExportError.writerFailed(writer.error?.localizedDescription ?? "finish")
        }
    }

    /// Drains every stream at once; the first stream that does not finish normally stops the others.
    private static func runStreams(_ streams: [(SampleFeed, WriterSink)], total: Double, stallTimeout: Double,
                                   cancel: CancelFlag, progress: @escaping @Sendable (Double) -> Void) async -> [DrainOutcome] {
        await withTaskGroup(of: DrainOutcome.self, returning: [DrainOutcome].self) { group in
            for (n, stream) in streams.enumerated() {
                let source: SampleFeed = stream.0
                let sink: WriterSink = stream.1
                let isFirst = n == 0
                let label = "stream\(n)"
                group.addTask {
                    await drain(source, into: sink, label: label, stallTimeout: stallTimeout,
                                isCancelled: { cancel.isSet },
                                onTime: { (t: Double) in if isFirst { progress(min(1, max(0, t / max(0.1, total)))) } })
                }
            }
            var all: [DrainOutcome] = []
            for await outcome in group {
                all.append(outcome)
                if outcome != .finished { cancel.set() }
            }
            return all
        }
    }

    static func export(project: Project, style: StyleSettings, quality: Int, fps: Int, compression: Int = 1,
                       progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        var options = ExportOptions(quality: quality, fps: fps, compression: compression)
        options.subtitles = project.burn ? .burned : .none
        return try await export(project: project, style: style, options: options, progress: progress)
    }

    /// Whether this device can encode HEVC.
    static var isHEVCSupported: Bool { AVAssetExportSession.allExportPresets().contains(AVAssetExportPresetHEVCHighestQuality) }

    /// H.264 settings, or HEVC at a lower bitrate for comparable quality (actual savings depend on the content).
    static func videoSettings(size: CGSize, fps: Int, compression: Int, codec: ExportOptions.Codec) -> [String: Any] {
        let h264Bitrate = bitrate(for: size, fps: fps, compression: compression)
        var compressionProps: [String: Any] = [
            AVVideoExpectedSourceFrameRateKey: fps,
            AVVideoMaxKeyFrameIntervalKey: fps * 2,
        ]
        switch codec {
        case .h264:
            compressionProps[AVVideoAverageBitRateKey] = h264Bitrate
            compressionProps[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel
        case .hevc:
            compressionProps[AVVideoAverageBitRateKey] = max(400_000, Int(Double(h264Bitrate) * 0.65))
        }
        return [
            AVVideoCodecKey: codec == .hevc ? AVVideoCodecType.hevc : AVVideoCodecType.h264,
            AVVideoWidthKey: Int(size.width),
            AVVideoHeightKey: Int(size.height),
            AVVideoCompressionPropertiesKey: compressionProps,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
        ]
    }

    /// Everything an export needs, made once: the composition with the final look and sound, and the subtitles.
    struct Setup {
        let built: CompositionBuilder.Built
        let size: CGSize
        let total: Double
        /// Samples of a separate subtitle track; empty without one.
        let subtitles: [TimedText.Segment]
    }

    static func setUp(project: Project, style: StyleSettings, options: ExportOptions) async throws -> Setup {
        guard let first = project.clips.first, project.total > 0.01 else { throw ExportError.emptyProject }
        try Task.checkCancellation()
        if options.codec == .hevc && !isHEVCSupported { throw ExportError.codecUnsupported }
        let size = OutputSpec.size(dispW: first.effW, dispH: first.effH, index: project.aspectIdx, quality: options.quality)
        let cues = project.globalCues()
        let burned = options.subtitles.burns ? SubtitleTrack(cues: cues, style: style) : nil
        let built = try await CompositionBuilder.build(project: project, renderSize: size, fps: options.fps, subtitles: burned,
                                                       stickers: project.stickers.isEmpty ? nil : StickerTrack(project.stickers),
                                                       titles: project.titles.isEmpty ? nil : TitleTrack(project.titles))
        try Task.checkCancellation()
        let total = built.asset.duration.seconds
        let segments = options.subtitles.addsTrack ? TimedText.segments(of: cues, total: total) : []
        if options.subtitles.addsTrack && !segments.contains(where: { !$0.text.isEmpty }) { throw ExportError.noSubtitles }
        return Setup(built: built, size: size, total: total, subtitles: segments)
    }

    /// The output file of an export and its subtitle input. MP4 is used when AVFoundation accepts the subtitle
    /// track there, otherwise the file is a QuickTime movie (.mov); a failure is reported, never replaced by
    /// burning the subtitles in.
    static func makeOutput(options: ExportOptions) throws -> (writer: AVAssetWriter, subtitles: AVAssetWriterInput?) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Mariko-\(UUID().uuidString).mp4")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true
        guard options.subtitles.addsTrack else { return (writer, nil) }
        let input = try TimedText.writerInput(languageTag: options.subtitleLanguage)
        if writer.canAdd(input) { return (writer, input) }
        let movie = try AVAssetWriter(outputURL: url.deletingPathExtension().appendingPathExtension("mov"), fileType: .mov)
        movie.shouldOptimizeForNetworkUse = true
        guard movie.canAdd(input) else { throw ExportError.subtitleTrackUnsupported }
        return (movie, input)
    }

    /// Adds the subtitle track to the writer and returns its stream.
    static func subtitleStream(_ input: AVAssetWriterInput, _ segments: [TimedText.Segment], writer: AVAssetWriter) throws -> (SampleFeed, WriterSink) {
        writer.add(input)
        // Selectable, off by default: players offer it in their subtitle menu.
        let group = AVAssetWriterInputGroup(inputs: [input], defaultInput: nil)
        if writer.canAdd(group) { writer.add(group) }
        return (SampleFeed(buffers: try segments.map { try TimedText.sampleBuffer(for: $0) }), WriterSink(input: input, writer: writer))
    }

    /// The composed frames of the project, for `reader`.
    static func videoOutput(_ built: CompositionBuilder.Built) -> AVAssetReaderVideoCompositionOutput {
        let out = AVAssetReaderVideoCompositionOutput(videoTracks: built.asset.tracks(withMediaType: .video),
                                                      videoSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        out.videoComposition = built.video
        out.alwaysCopiesSampleData = false
        return out
    }

    /// The mixed sound of the project as 48 kHz stereo PCM, or nil when nothing sounds.
    static func soundOutput(_ built: CompositionBuilder.Built, project: Project) -> AVAssetReaderAudioMixOutput? {
        let tracks = built.asset.tracks(withMediaType: .audio)
        guard !tracks.isEmpty else { return nil }
        let out = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: pcmSettings)
        out.audioMix = built.audioMix
        out.audioTimePitchAlgorithm = project.pitchAlgorithm
        out.alwaysCopiesSampleData = false
        return out
    }

    static let pcmSettings: [String: Any] = [
        AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 2,
        AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false,
    ]

    /// AAC sound of the final file.
    static func soundInput() -> AVAssetWriterInput {
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 192_000,
        ])
        input.expectsMediaDataInRealTime = false
        return input
    }

    /// Renders the project in one go. Burned subtitles are drawn into the picture; a subtitle track is written
    /// as selectable 3GPP timed text (tx3g). Long videos are rendered by `SegmentedExporter`, with the same parts.
    static func export(project: Project, style: StyleSettings, options: ExportOptions,
                       progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        if let first = project.clips.first {
            let size = OutputSpec.size(dispW: first.effW, dispH: first.effH, index: project.aspectIdx, quality: options.quality)
            try DiskSpace.require(estimatedBytes(size: size, fps: options.fps, compression: options.compression, duration: project.total))
        }
        let setup = try await setUp(project: project, style: style, options: options)
        let (writer, subtitleInput) = try makeOutput(options: options)
        do {
            let reader = try AVAssetReader(asset: setup.built.asset)
            let videoOut = videoOutput(setup.built)
            reader.add(videoOut)
            let settings = videoSettings(size: setup.size, fps: options.fps, compression: options.compression, codec: options.codec)
            guard writer.canApply(outputSettings: settings, forMediaType: .video) else { throw ExportError.codecUnsupported }
            let videoIn = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
            videoIn.expectsMediaDataInRealTime = false
            writer.add(videoIn)
            var streams: [(SampleFeed, WriterSink)] = [(SampleFeed(readerOutput: videoOut), WriterSink(input: videoIn, writer: writer))]
            if let audioOut = soundOutput(setup.built, project: project) {
                reader.add(audioOut)
                let audioIn = soundInput()
                writer.add(audioIn)
                streams.append((SampleFeed(readerOutput: audioOut), WriterSink(input: audioIn, writer: writer)))
            }
            if let subtitleInput { streams.append(try subtitleStream(subtitleInput, setup.subtitles, writer: writer)) }
            try await transfer(reader: reader, writer: writer, streams: streams, total: setup.total, progress: progress)
            return writer.outputURL
        } catch {
            // Failed or cancelled: never leave a half-written file behind.
            try? FileManager.default.removeItem(at: writer.outputURL)
            throw error
        }
    }

    static func saveToPhotos(_ url: URL) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { throw EditorError.photosDenied }
        try await PHPhotoLibrary.shared().performChanges {
            _ = PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
        }
    }
}

// MARK: - Moving samples from a reader to a writer

/// How one stream of an export ended.
enum DrainOutcome: Equatable, Sendable {
    /// The source ran out of samples: the end of the stream.
    case finished
    /// The sink refused a sample (or its writer failed).
    case appendFailed
    /// The export was cancelled.
    case cancelled
    /// Nothing moved for longer than the stall timeout.
    case stalled
}

/// Where samples come from (an AVAssetReaderOutput in the app, a fake in tests).
protocol SampleSource: AnyObject {
    associatedtype Sample
    /// The next sample, or nil at the end of the stream.
    func nextSample() -> Sample?
    /// Presentation time in seconds, for progress.
    func seconds(of sample: Sample) -> Double
}

/// Where samples go (an AVAssetWriterInput in the app, a fake in tests).
protocol SampleSink: AnyObject {
    associatedtype Sample
    var isReadyForMoreMediaData: Bool { get }
    /// True once the writer behind this sink has failed: no more callbacks can be expected.
    var hasFailed: Bool { get }
    func append(_ sample: Sample) -> Bool
    func markAsFinished()
    /// Calls `block` on `queue` whenever the sink can take more samples.
    func whenReady(on queue: DispatchQueue, _ block: @escaping @Sendable () -> Void)
}

/// Set once; read from any thread.
final class CancelFlag: Sendable {
    private let state = OSAllocatedUnfairLock(initialState: false)
    var isSet: Bool { state.withLock { $0 } }
    func set() { state.withLock { $0 = true } }
}

/// The continuation of one drain, resumed exactly once whoever gets there first
/// (the sink callback, the watchdog or cancellation).
private final class DrainCompletion: Sendable {
    private let state = OSAllocatedUnfairLock<CheckedContinuation<DrainOutcome, Never>?>(initialState: nil)
    private let done = OSAllocatedUnfairLock(initialState: false)
    private let lastProgress = OSAllocatedUnfairLock(initialState: Date())

    func attach(_ c: CheckedContinuation<DrainOutcome, Never>) { state.withLock { $0 = c } }

    var isDone: Bool { done.withLock { $0 } }
    func touch() { lastProgress.withLock { $0 = Date() } }
    var idleSeconds: Double { lastProgress.withLock { Date().timeIntervalSince($0) } }

    func finish(_ outcome: DrainOutcome) {
        let first = done.withLock { (d: inout Bool) -> Bool in
            if d { return false }
            d = true
            return true
        }
        guard first else { return }
        let c = state.withLock { (c: inout CheckedContinuation<DrainOutcome, Never>?) -> CheckedContinuation<DrainOutcome, Never>? in
            let current = c
            c = nil
            return current
        }
        c?.resume(returning: outcome)
    }
}

/// Moves every sample of `source` into `sink`. End of stream marks the sink finished;
/// a refused sample, a failed writer, cancellation or a stall end it with that outcome.
func drain<Source: SampleSource, Sink: SampleSink>(
    _ source: Source, into sink: Sink, label: String, stallTimeout: Double = 120,
    isCancelled: @escaping @Sendable () -> Bool, onTime: @escaping @Sendable (Double) -> Void
) async -> DrainOutcome where Source.Sample == Sink.Sample {
    let completion = DrainCompletion()
    let queue = DispatchQueue(label: "mariko.export." + label)
    let box = UncheckedPair(source: source, sink: sink)
    // The watchdog ends the wait if the sink stops calling back (writer failed, cancelled, stalled).
    let watchdog = Task.detached {
        while !completion.isDone {
            try? await Task.sleep(for: .milliseconds(200))
            if isCancelled() { completion.finish(.cancelled) }
            else if box.sink.hasFailed { completion.finish(.appendFailed) }
            else if completion.idleSeconds > stallTimeout { completion.finish(.stalled) }
        }
    }
    let outcome = await withCheckedContinuation { (c: CheckedContinuation<DrainOutcome, Never>) in
        completion.attach(c)
        box.sink.whenReady(on: queue) {
            while !completion.isDone && box.sink.isReadyForMoreMediaData {
                if isCancelled() {
                    completion.finish(.cancelled)
                    return
                }
                guard let sample = box.source.nextSample() else {
                    // End of the stream: the only case where the input is marked finished.
                    box.sink.markAsFinished()
                    completion.finish(.finished)
                    return
                }
                guard box.sink.append(sample) else {
                    completion.finish(.appendFailed)
                    return
                }
                completion.touch()
                onTime(box.source.seconds(of: sample))
            }
        }
    }
    watchdog.cancel()
    return outcome
}

/// AVFoundation reader/writer objects are not Sendable but are used from one serial queue only.
private final class UncheckedPair<Source, Sink>: @unchecked Sendable {
    let source: Source
    let sink: Sink
    init(source: Source, sink: Sink) {
        self.source = source
        self.sink = sink
    }
}

/// Samples for one writer input: from an AVAssetReaderOutput, or from a prepared list (subtitles).
/// `@unchecked Sendable`: only touched from its drain's serial queue.
final class SampleFeed: SampleSource, @unchecked Sendable {
    private let next: () -> CMSampleBuffer?

    init(readerOutput: AVAssetReaderOutput) {
        next = { readerOutput.copyNextSampleBuffer() }
    }

    init(next: @escaping () -> CMSampleBuffer?) {
        self.next = next
    }

    init(buffers: [CMSampleBuffer]) {
        var iterator = buffers.makeIterator()
        next = { iterator.next() }
    }

    func nextSample() -> CMSampleBuffer? { next() }
    func seconds(of sample: CMSampleBuffer) -> Double { CMSampleBufferGetPresentationTimeStamp(sample).seconds }
}

/// `@unchecked Sendable`: the input is only fed from its drain's serial queue; `writer.status` is thread-safe to read.
final class WriterSink: SampleSink, @unchecked Sendable {
    let input: AVAssetWriterInput
    let writer: AVAssetWriter
    init(input: AVAssetWriterInput, writer: AVAssetWriter) {
        self.input = input
        self.writer = writer
    }
    var isReadyForMoreMediaData: Bool { input.isReadyForMoreMediaData }
    var hasFailed: Bool { writer.status == .failed || writer.status == .cancelled }
    func append(_ sample: CMSampleBuffer) -> Bool { input.append(sample) }
    func markAsFinished() { input.markAsFinished() }
    func whenReady(on queue: DispatchQueue, _ block: @escaping @Sendable () -> Void) {
        input.requestMediaDataWhenReady(on: queue, using: block)
    }
}

// MARK: - Export settings and subtitle tracks

struct ExportOptions: Codable, Equatable, Sendable {
    enum Codec: String, Codable, CaseIterable, Sendable {
        case h264, hevc
    }

    /// How subtitles get into the file.
    enum Subtitles: Int, Codable, CaseIterable, Sendable {
        case none, burned, track, both

        var burns: Bool { self == .burned || self == .both }
        var addsTrack: Bool { self == .track || self == .both }
    }

    var quality: Int
    var fps: Int
    var compression = 1
    var codec = Codec.h264
    var subtitles = Subtitles.burned
    /// BCP-47 tag of the subtitle track language, e.g. "ru-RU".
    var subtitleLanguage = "ru-RU"
}

/// 3GPP timed text (tx3g) for a separate subtitle track.
enum TimedText {
    struct Segment: Equatable {
        var start: Double
        var end: Double
        /// Empty in pauses: the track covers the whole video without gaps.
        var text: String
    }

    /// Back-to-back samples from 0 to `total`: overlapping lines are shown together, one per row.
    static func segments(of cues: [Cue], total: Double) -> [Segment] {
        guard total > 0 else { return [] }
        let visible = cues.filter { $0.end > $0.start && $0.start < total && !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
        var bounds = Set([0.0, total])
        for c in visible {
            bounds.insert(max(0, c.start))
            bounds.insert(min(total, c.end))
        }
        let times = bounds.sorted()
        var out: [Segment] = []
        for i in 0..<(times.count - 1) {
            let a = times[i], b = times[i + 1]
            guard b - a > 0.0005 else { continue }
            let mid = (a + b) / 2
            let text = visible.filter { mid >= $0.start && mid < $0.end }.sorted { $0.start < $1.start }.map(\.text).joined(separator: "\n")
            if let last = out.last, last.text == text {
                out[out.count - 1].end = b
            } else {
                out.append(Segment(start: a, end: b, text: text))
            }
        }
        return out
    }

    /// Sample payload: 16-bit big-endian byte count, then the UTF-8 text.
    static func payload(_ text: String) -> Data {
        var utf8 = Array(text.utf8)
        if utf8.count > Int(UInt16.max) { utf8 = Array(utf8.prefix(Int(UInt16.max))) }
        var data = Data([UInt8(utf8.count >> 8), UInt8(utf8.count & 0xFF)])
        data.append(contentsOf: utf8)
        return data
    }

    /// The text of a sample payload (for reading tracks back).
    static func text(ofPayload data: Data) -> String? {
        guard data.count >= 2 else { return nil }
        let length = Int(data[data.startIndex]) << 8 | Int(data[data.startIndex + 1])
        guard data.count >= 2 + length else { return nil }
        return String(data: data.subdata(in: (data.startIndex + 2)..<(data.startIndex + 2 + length)), encoding: .utf8)
    }

    static func formatDescription() throws -> CMFormatDescription {
        let white: [String: Any] = [
            kCMTextFormatDescriptionColor_Red as String: 255, kCMTextFormatDescriptionColor_Green as String: 255,
            kCMTextFormatDescriptionColor_Blue as String: 255, kCMTextFormatDescriptionColor_Alpha as String: 255,
        ]
        let clear: [String: Any] = [
            kCMTextFormatDescriptionColor_Red as String: 0, kCMTextFormatDescriptionColor_Green as String: 0,
            kCMTextFormatDescriptionColor_Blue as String: 0, kCMTextFormatDescriptionColor_Alpha as String: 0,
        ]
        let extensions: [String: Any] = [
            kCMTextFormatDescriptionExtension_DisplayFlags as String: 0,
            kCMTextFormatDescriptionExtension_BackgroundColor as String: clear,
            kCMTextFormatDescriptionExtension_DefaultTextBox as String: [
                kCMTextFormatDescriptionRect_Top as String: 0, kCMTextFormatDescriptionRect_Left as String: 0,
                kCMTextFormatDescriptionRect_Bottom as String: 0, kCMTextFormatDescriptionRect_Right as String: 0,
            ],
            kCMTextFormatDescriptionExtension_DefaultStyle as String: [
                kCMTextFormatDescriptionStyle_StartChar as String: 0, kCMTextFormatDescriptionStyle_EndChar as String: 0,
                kCMTextFormatDescriptionStyle_Font as String: 1, kCMTextFormatDescriptionStyle_FontFace as String: 0,
                kCMTextFormatDescriptionStyle_ForegroundColor as String: white, kCMTextFormatDescriptionStyle_FontSize as String: 18,
            ],
            kCMTextFormatDescriptionExtension_HorizontalJustification as String: 1,
            kCMTextFormatDescriptionExtension_VerticalJustification as String: -1,
            kCMTextFormatDescriptionExtension_FontTable as String: ["1": "Sans-Serif"],
        ]
        var desc: CMFormatDescription?
        let status = CMFormatDescriptionCreate(allocator: nil, mediaType: kCMMediaType_Subtitle,
                                               mediaSubType: FourCharCode(kCMTextFormatType_3GText),
                                               extensions: extensions as CFDictionary, formatDescriptionOut: &desc)
        guard status == noErr, let desc else { throw Exporter.ExportError.subtitleTrackUnsupported }
        return desc
    }

    static func sampleBuffer(for segment: Segment) throws -> CMSampleBuffer {
        let data = payload(segment.text)
        var block: CMBlockBuffer?
        var status = CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: data.count, blockAllocator: nil,
                                                        customBlockSource: nil, offsetToData: 0, dataLength: data.count, flags: 0,
                                                        blockBufferOut: &block)
        guard status == kCMBlockBufferNoErr, let block else { throw Exporter.ExportError.subtitleTrackUnsupported }
        status = data.withUnsafeBytes { raw in
            CMBlockBufferReplaceDataBytes(with: raw.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: data.count)
        }
        guard status == kCMBlockBufferNoErr else { throw Exporter.ExportError.subtitleTrackUnsupported }
        var timing = CMSampleTimingInfo(duration: CMTime(seconds: segment.end - segment.start, preferredTimescale: 600),
                                        presentationTimeStamp: CMTime(seconds: segment.start, preferredTimescale: 600),
                                        decodeTimeStamp: .invalid)
        var size = data.count
        var sample: CMSampleBuffer?
        status = CMSampleBufferCreate(allocator: nil, dataBuffer: block, dataReady: true, makeDataReadyCallback: nil, refcon: nil,
                                      formatDescription: try formatDescription(), sampleCount: 1, sampleTimingEntryCount: 1,
                                      sampleTimingArray: &timing, sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample)
        guard status == noErr, let sample else { throw Exporter.ExportError.subtitleTrackUnsupported }
        return sample
    }

    /// A writer input for a subtitle track in `languageTag` (BCP-47).
    static func writerInput(languageTag: String) throws -> AVAssetWriterInput {
        let input = AVAssetWriterInput(mediaType: .subtitle, outputSettings: nil, sourceFormatHint: try formatDescription())
        input.expectsMediaDataInRealTime = false
        input.extendedLanguageTag = languageTag
        if let code = Locale(identifier: languageTag).language.languageCode?.identifier(.alpha3) { input.languageCode = code }
        return input
    }
}
