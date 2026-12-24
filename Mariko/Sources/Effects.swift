import AVFoundation
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import Vision
import os

// MARK: - Color correction

/// Basic color correction. Every value is 0 when untouched; ranges are chosen so the extremes stay usable.
struct ColorAdjust: Codable, Equatable, Sendable {
    /// -2...2 stops.
    var exposure = 0.0
    /// -1...1 for the rest.
    var contrast = 0.0
    var saturation = 0.0
    var temperature = 0.0
    var tint = 0.0
    var highlights = 0.0
    var shadows = 0.0

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        exposure = try c.decodeIfPresent(Double.self, forKey: .exposure) ?? 0
        contrast = try c.decodeIfPresent(Double.self, forKey: .contrast) ?? 0
        saturation = try c.decodeIfPresent(Double.self, forKey: .saturation) ?? 0
        temperature = try c.decodeIfPresent(Double.self, forKey: .temperature) ?? 0
        tint = try c.decodeIfPresent(Double.self, forKey: .tint) ?? 0
        highlights = try c.decodeIfPresent(Double.self, forKey: .highlights) ?? 0
        shadows = try c.decodeIfPresent(Double.self, forKey: .shadows) ?? 0
    }

    var isNeutral: Bool { self == ColorAdjust() }

    func apply(to image: CIImage) -> CIImage {
        guard !isNeutral else { return image }
        var v = image
        if abs(exposure) > 0.001 {
            v = v.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: exposure])
        }
        if abs(contrast) > 0.001 || abs(saturation) > 0.001 {
            v = v.applyingFilter("CIColorControls", parameters: [
                kCIInputContrastKey: 1 + contrast * 0.5, kCIInputSaturationKey: 1 + saturation, kCIInputBrightnessKey: 0,
            ])
        }
        if abs(temperature) > 0.001 || abs(tint) > 0.001 {
            // Neutral 6500 K; warmer pulls the target lower.
            v = v.applyingFilter("CITemperatureAndTint", parameters: [
                "inputNeutral": CIVector(x: 6500, y: 0),
                "inputTargetNeutral": CIVector(x: 6500 - CGFloat(temperature) * 2500, y: CGFloat(tint) * 60),
            ])
        }
        if abs(highlights) > 0.001 || abs(shadows) > 0.001 {
            v = v.applyingFilter("CIHighlightShadowAdjust", parameters: [
                "inputHighlightAmount": 1 + min(0, highlights),
                "inputShadowAmount": shadows,
            ])
            if highlights > 0.001 {
                // Brighter highlights: a gentle tone curve on the top end.
                v = v.applyingFilter("CIToneCurve", parameters: [
                    "inputPoint0": CIVector(x: 0, y: 0), "inputPoint1": CIVector(x: 0.25, y: 0.25),
                    "inputPoint2": CIVector(x: 0.5, y: 0.5), "inputPoint3": CIVector(x: 0.75, y: 0.75 + 0.15 * highlights),
                    "inputPoint4": CIVector(x: 1, y: 1),
                ])
            }
        }
        return v.cropped(to: image.extent)
    }

    static let fields: [(name: String, key: WritableKeyPath<ColorAdjust, Double>, range: ClosedRange<Double>)] = [
        ("Exposure", \.exposure, -2...2), ("Contrast", \.contrast, -1...1), ("Saturation", \.saturation, -1...1),
        ("Temperature", \.temperature, -1...1), ("Tint", \.tint, -1...1), ("Highlights", \.highlights, -1...1),
        ("Shadows", \.shadows, -1...1),
    ]
}

// MARK: - Chroma key

/// Green (or any color) screen removal for windows.
///
/// With `color` set, the formulas are those of `Keying.java` on Android: the distance between colors is
/// measured without brightness, and what is close to the removed color loses its tint ("spill"). Projects
/// saved before have only a hue and look as they did.
struct ChromaKey: Codable, Equatable, Sendable {
    var on = false
    /// The removed color, 0xRRGGBB; nil: `hue` is used.
    var color: UInt32?
    /// 0...1: how much of the tint is taken from the edges.
    var spill = 0.8
    /// Hue of the removed color, degrees (120: green, 240: blue).
    var hue = 120.0
    /// 0...1: how far from the hue a color is still removed.
    var tolerance = 0.25
    /// 0...1: width of the soft edge.
    var softness = 0.1

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        on = try c.decodeIfPresent(Bool.self, forKey: .on) ?? false
        color = try c.decodeIfPresent(UInt32.self, forKey: .color)
        spill = try c.decodeIfPresent(Double.self, forKey: .spill) ?? 0.8
        hue = try c.decodeIfPresent(Double.self, forKey: .hue) ?? 120
        tolerance = try c.decodeIfPresent(Double.self, forKey: .tolerance) ?? 0.25
        softness = try c.decodeIfPresent(Double.self, forKey: .softness) ?? 0.1
    }

    static let green: UInt32 = 0x00B140
    static let blue: UInt32 = 0x0047BB

    /// Removes `color` with the settings Android starts with. Another color keeps the settings already made.
    mutating func pick(_ color: UInt32) {
        if self.color == nil {
            tolerance = 0.4
            softness = 0.1
            spill = 0.8
        }
        self.color = color & 0xFFFFFF
    }

    /// Color without brightness (Cb and Cr).
    private static func chroma(_ r: Double, _ g: Double, _ b: Double) -> (cb: Double, cr: Double) {
        (-0.168736 * r - 0.331264 * g + 0.5 * b, 0.5 * r - 0.418688 * g - 0.081312 * b)
    }

    private static func smoothstep(_ lo: Double, _ hi: Double, _ x: Double) -> Double {
        let t = min(1, max(0, (x - lo) / (hi - lo)))
        return t * t * (3 - 2 * t)
    }

    /// The color (0...1 each) without the tint of the background, and its opacity.
    func keyed(r: Double, g: Double, b: Double) -> (r: Double, g: Double, b: Double, a: Double) {
        guard let color else { return (r, g, b, alpha(r: r, g: g, b: b)) }
        let key = Self.chroma(Double((color >> 16) & 0xFF) / 255, Double((color >> 8) & 0xFF) / 255, Double(color & 0xFF) / 255)
        let own = Self.chroma(r, g, b)
        let distance = hypot(own.cb - key.cb, own.cr - key.cr)
        let near = min(1, max(0, tolerance)) * 0.4, soft = min(1, max(0, softness)) * 0.3 + 0.005
        let tint = (1 - Self.smoothstep(near, near + soft + 0.15, distance)) * min(1, max(0, spill))
        let grey = 0.299 * r + 0.587 * g + 0.114 * b
        return (r + (grey - r) * tint, g + (grey - g) * tint, b + (grey - b) * tint, Self.smoothstep(near, near + soft, distance))
    }

    /// Opacity kept for an RGB color (0...1 each) by hue.
    func alpha(r: Double, g: Double, b: Double) -> Double {
        let mx = max(r, g, b), mn = min(r, g, b)
        let sat = mx > 0 ? (mx - mn) / mx : 0
        // Grey, black and white are never keyed out.
        guard sat > 0.12, mx > 0.08 else { return 1 }
        var h: Double
        let d = mx - mn
        if mx == r { h = 60 * ((g - b) / d).truncatingRemainder(dividingBy: 6) }
        else if mx == g { h = 60 * ((b - r) / d + 2) }
        else { h = 60 * ((r - g) / d + 4) }
        if h < 0 { h += 360 }
        var dist = abs(h - hue)
        if dist > 180 { dist = 360 - dist }
        // Pale colors count as farther away.
        let x = dist / 180 + (1 - sat) * 0.3
        let lo = tolerance, hi = tolerance + max(0.01, softness)
        if x <= lo { return 0 }
        if x >= hi { return 1 }
        let f = (x - lo) / (hi - lo)
        return f * f * (3 - 2 * f)
    }

    static let cubeSize = 32
    private static let cubes = OSAllocatedUnfairLock(uncheckedState: [ChromaKey: Data]())

    /// Color cube data (premultiplied RGBA float) for CIColorCube; cached for a few settings.
    func cube() -> Data {
        if let hit = Self.cubes.withLockUnchecked({ $0[self] }) { return hit }
        let n = Self.cubeSize
        var values = [Float](repeating: 0, count: n * n * n * 4)
        var i = 0
        for bi in 0..<n {
            for gi in 0..<n {
                for ri in 0..<n {
                    let r = Double(ri) / Double(n - 1), g = Double(gi) / Double(n - 1), b = Double(bi) / Double(n - 1)
                    let k = keyed(r: r, g: g, b: b)
                    values[i] = Float(k.r * k.a); values[i + 1] = Float(k.g * k.a); values[i + 2] = Float(k.b * k.a); values[i + 3] = Float(k.a)
                    i += 4
                }
            }
        }
        let data = values.withUnsafeBufferPointer { Data(buffer: $0) }
        Self.cubes.withLockUnchecked { c in
            if c.count > 8 { c.removeAll() }
            c[self] = data
        }
        return data
    }

    func apply(to image: CIImage) -> CIImage {
        guard on else { return image }
        return image.applyingFilter("CIColorCubeWithColorSpace", parameters: [
            "inputCubeDimension": Self.cubeSize, "inputCubeData": cube(),
            "inputColorSpace": CGColorSpace(name: CGColorSpace.sRGB) as Any,
        ])
    }
}

extension ChromaKey: Hashable {}

// MARK: - Masks

/// A shape that keeps part of a picture: rectangle, ellipse or a straight soft edge.
struct VideoMask: Codable, Equatable, Sendable {
    /// 0 none, 1 rectangle, 2 ellipse, 3 linear.
    var kind = 0
    /// Center and size in fractions of the picture; rotation in degrees.
    var cx = 0.5
    var cy = 0.5
    var w = 0.6
    var h = 0.6
    var rot = 0.0
    /// 0...0.5: soft edge, fraction of the shorter side.
    var feather = 0.05
    var invert = false

    static let names = ["No mask", "Rectangle", "Ellipse", "Linear"]

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decodeIfPresent(Int.self, forKey: .kind) ?? 0
        cx = try c.decodeIfPresent(Double.self, forKey: .cx) ?? 0.5
        cy = try c.decodeIfPresent(Double.self, forKey: .cy) ?? 0.5
        w = try c.decodeIfPresent(Double.self, forKey: .w) ?? 0.6
        h = try c.decodeIfPresent(Double.self, forKey: .h) ?? 0.6
        rot = try c.decodeIfPresent(Double.self, forKey: .rot) ?? 0
        feather = try c.decodeIfPresent(Double.self, forKey: .feather) ?? 0.05
        invert = try c.decodeIfPresent(Bool.self, forKey: .invert) ?? false
    }

    var isOn: Bool { kind > 0 }

    /// White where the picture stays, for a picture covering `extent` (Core Image coordinates).
    func image(for extent: CGRect) -> CIImage {
        let W = extent.width, H = extent.height
        let side = min(W, H)
        let f = max(0.5, CGFloat(feather) * side)
        let center = CGPoint(x: extent.minX + CGFloat(cx) * W, y: extent.minY + CGFloat(1 - cy) * H)
        let angle = CGFloat(-rot * .pi / 180)
        var m: CIImage
        switch kind {
        case 1:
            let rw = CGFloat(w) * W, rh = CGFloat(h) * H
            m = CIImage(color: .white).cropped(to: CGRect(x: -rw / 2, y: -rh / 2, width: rw, height: rh))
                .composited(over: CIImage(color: .black).cropped(to: CGRect(x: -2 * W, y: -2 * H, width: 4 * W, height: 4 * H)))
            if f > 0.6 { m = m.applyingGaussianBlur(sigma: Double(f) / 2) }
        case 2:
            // A circle of radius 100 scaled into the ellipse; the soft edge is set in the scaled units.
            let rx = max(1, CGFloat(w) * W / 2), ry = max(1, CGFloat(h) * H / 2)
            let soft = min(0.95, f / max(1, min(rx, ry)))
            let g = CIFilter.radialGradient()
            g.center = .zero
            g.radius0 = Float(100 * (1 - soft))
            g.radius1 = 100
            g.color0 = .white
            g.color1 = .black
            m = (g.outputImage ?? CIImage(color: .black)).transformed(by: CGAffineTransform(scaleX: rx / 100, y: ry / 100))
        case 3:
            // Kept above the line through the center (before rotation), fading over the feather width.
            let g = CIFilter.linearGradient()
            g.point0 = CGPoint(x: 0, y: f / 2)
            g.point1 = CGPoint(x: 0, y: -f / 2)
            g.color0 = .white
            g.color1 = .black
            m = g.outputImage ?? CIImage(color: .black)
        default:
            return CIImage(color: .white).cropped(to: extent)
        }
        m = m.transformed(by: CGAffineTransform(rotationAngle: angle).concatenating(CGAffineTransform(translationX: center.x, y: center.y)))
        if invert { m = m.applyingFilter("CIColorInvert") }
        return m.cropped(to: extent)
    }

    /// The picture inside the mask over transparency.
    func apply(to image: CIImage) -> CIImage {
        guard isOn else { return image }
        return image.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputMaskImageKey: self.image(for: image.extent), kCIInputBackgroundImageKey: CIImage.empty(),
        ])
    }
}

// MARK: - Stabilization

/// Correction for shaky footage at a source time: shift (fractions of the whole frame) that cancels the shake.
struct StabKey: Codable, Equatable, Sendable {
    var t: Double
    var dx: Double
    var dy: Double
}

/// Measures how each frame moved against the previous one.
protocol FrameRegistering: Sendable {
    /// Translation of `next` relative to `previous`, in pixels of the given images.
    func shift(from previous: CGImage, to next: CGImage) throws -> CGPoint
}

struct VisionRegistration: FrameRegistering {
    func shift(from previous: CGImage, to next: CGImage) throws -> CGPoint {
        let request = VNTranslationalImageRegistrationRequest(targetedCGImage: next)
        try VNImageRequestHandler(cgImage: previous, options: [:]).perform([request])
        guard let o = request.results?.first else { return .zero }
        return CGPoint(x: o.alignmentTransform.tx, y: o.alignmentTransform.ty)
    }
}

enum Stabilizer {
    static let rate = 10.0

    /// Camera path → corrections: the path is smoothed over `window` seconds and the difference
    /// (smooth − shaky) is what the frame is moved by. `strength` 0...1 scales it.
    static func corrections(times: [Double], path: [CGPoint], window: Double = 1.0, strength: Double = 1) -> [StabKey] {
        guard times.count == path.count, !times.isEmpty else { return [] }
        let half = max(1, Int(window * rate / 2))
        var out: [StabKey] = []
        for i in path.indices {
            let lo = max(0, i - half), hi = min(path.count - 1, i + half)
            var sx = 0.0, sy = 0.0
            for k in lo...hi {
                sx += Double(path[k].x)
                sy += Double(path[k].y)
            }
            let n = Double(hi - lo + 1)
            out.append(StabKey(t: times[i], dx: (sx / n - Double(path[i].x)) * strength, dy: (sy / n - Double(path[i].y)) * strength))
        }
        return out
    }

    static let maxZoom = 1.35

    /// How far a picture zoomed `zoom` times can move, in fractions of it, before its edge shows.
    static func room(at zoom: Double) -> Double { (1 - 1 / zoom) / 2 }

    /// Zoom that hides the moved edges: enough for the largest correction, at most `maxZoom`.
    static func zoom(for keys: [StabKey]) -> Double {
        let m = keys.reduce(0.0) { max($0, abs($1.dx), abs($1.dy)) }
        return m >= room(at: maxZoom) ? maxZoom : min(maxZoom, 1 / (1 - 2 * m) + 0.01)
    }

    /// The corrections for a picture that takes `visible` (fractions of the whole frame, which `keys` are
    /// measured in), and the zoom that hides its edges. Where even the largest zoom is not enough, the
    /// correction gets weaker around that moment, smoothly, so one jerk does not spoil the whole part.
    static func path(for keys: [StabKey], visible: CGSize = CGSize(width: 1, height: 1)) -> SteadyPath {
        let w = max(0.001, Double(visible.width)), h = max(0.001, Double(visible.height))
        let scaled = keys.map { StabKey(t: $0.t, dx: $0.dx / w, dy: $0.dy / h) }
        return SteadyPath(keys: limited(scaled, to: room(at: maxZoom)), zoom: zoom(for: scaled))
    }

    /// Corrections not larger than `room`; those within half a second of a larger one are weakened too.
    private static func limited(_ keys: [StabKey], to room: Double) -> [StabKey] {
        func size(_ k: StabKey) -> Double { max(abs(k.dx), abs(k.dy)) }
        guard keys.contains(where: { size($0) > room }) else { return keys }
        let r = Int(rate / 2)
        func neighbours(_ i: Int) -> ClosedRange<Int> { max(0, i - r)...min(keys.count - 1, i + r) }
        // The weakest share allowed nearby, then its average. Every averaged share is allowed at `i`, so the
        // average is too.
        let shares = keys.indices.map { i in neighbours(i).reduce(1.0) { min($0, room / max(room, size(keys[$1]))) } }
        return keys.indices.map { i in
            let near = neighbours(i)
            let share = near.reduce(0.0) { $0 + shares[$1] } / Double(near.count)
            return StabKey(t: keys[i].t, dx: keys[i].dx * share, dy: keys[i].dy * share)
        }
    }

    /// Correction at source time `t` (linear between keys).
    static func correction(_ keys: [StabKey], at t: Double) -> (dx: Double, dy: Double) {
        guard let first = keys.first else { return (0, 0) }
        if t <= first.t { return (first.dx, first.dy) }
        let last = keys[keys.count - 1]
        if t >= last.t { return (last.dx, last.dy) }
        var lo = 0, hi = keys.count - 1
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if keys[mid].t <= t { lo = mid } else { hi = mid }
        }
        let a = keys[lo], b = keys[hi]
        let f = (t - a.t) / max(1e-6, b.t - a.t)
        return (a.dx + (b.dx - a.dx) * f, a.dy + (b.dy - a.dy) * f)
    }

    /// Measures the camera path over a source range, `rate` frames a second, in the background.
    /// Returns times and the cumulative shift in fractions of the frame (y down).
    static func analyze(url: URL, start: Double, duration: Double, registration: FrameRegistering = VisionRegistration(),
                        progress: @Sendable (Double) -> Void) async throws -> (times: [Double], path: [CGPoint]) {
        let gen = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 320, height: 320)
        gen.requestedTimeToleranceBefore = CMTime(seconds: 0.02, preferredTimescale: 600)
        gen.requestedTimeToleranceAfter = CMTime(seconds: 0.02, preferredTimescale: 600)
        let count = max(2, Int((duration * rate).rounded(.up)))
        var times: [Double] = []
        var path: [CGPoint] = []
        var previous: CGImage?
        var acc = CGPoint.zero
        for i in 0..<count {
            try Task.checkCancellation()
            let t = start + min(duration, Double(i) / rate)
            guard let image = try? await gen.image(at: CMTime(seconds: t, preferredTimescale: 600)).image else { continue }
            if let previous {
                let s = (try? autoreleasepool { try registration.shift(from: previous, to: image) }) ?? .zero
                // Vision gives the shift in image pixels with y up; the path is in fractions with y down.
                acc.x += s.x / CGFloat(image.width)
                acc.y -= s.y / CGFloat(image.height)
            }
            previous = image
            times.append(t)
            path.append(acc)
            progress(Double(i + 1) / Double(count))
        }
        return (times, path)
    }
}

/// Corrections in fractions of the visible picture, and the zoom that hides its moved edges.
struct SteadyPath: Equatable, Sendable {
    let keys: [StabKey]
    let zoom: Double
}

// MARK: - Editing

extension Editor {
    func updateClip(_ change: (inout Clip) -> Void) {
        guard let i = selectedClipIndex else { return }
        var changed = project.clips[i]
        change(&changed)
        guard changed != project.clips[i] else { return }
        pushUndo()
        project.clips[i] = changed
        clipsChanged()
    }

    /// Finds the shake of the part under the playhead and stores the correction.
    func stabilize(strength: Double) {
        guard let i = selectedClipIndex, !project.clips[i].isPhoto else { return }
        let c = project.clips[i]
        let id = c.id
        pause()
        runWork(WorkProgress(title: localized("Stabilizing"), fraction: 0, keepsScreenOn: true, background: .cancel)) { [weak self] report in
            report.message(localized("Measuring the shake"))
            let r = try await Stabilizer.analyze(url: c.url, start: c.srcStart, duration: c.srcSpan) { report.fraction($0) }
            let keys = Stabilizer.corrections(times: r.times, path: r.path, strength: strength)
            await MainActor.run {
                guard let self, let j = self.project.clips.firstIndex(where: { $0.id == id }) else { return }
                self.pushUndo()
                self.project.clips[j].stabilization = keys
                self.project.clips[j].stabStrength = strength
                self.clipsChanged()
            }
        }
    }
}
