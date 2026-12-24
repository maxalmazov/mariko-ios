import AVFoundation
import CoreImage
import SwiftUI
import Vision

/// Automatic vertical reframing: a landscape part shown in a 9:16 frame follows the faces in it.
///
/// Faces are found with Vision a few times a second. There is no speaker identification: the
/// followed face is the most prominent one (large and near the middle), kept with hysteresis so the
/// frame does not jump between people. The window moves only when the face leaves a dead zone, and
/// its motion is smoothed and speed-limited. The path is stored in the clip and can be shifted by hand.
struct ReframeKey: Codable, Equatable, Sendable {
    /// Source time, seconds.
    var t: Double
    /// Center of the visible window, fraction of the width of the whole frame.
    var cx: Double
}

/// Faces found in one sampled frame: normalized rects, origin at the top-left corner.
struct FaceSample: Codable, Equatable, Sendable {
    var t: Double
    var faces: [CGRect]
}

protocol FaceDetecting: Sendable {
    func faces(in image: CGImage) throws -> [CGRect]
}

/// Vision face rectangles, converted to top-left normalized rects.
struct VisionFaceDetector: FaceDetecting {
    func faces(in image: CGImage) throws -> [CGRect] {
        let request = VNDetectFaceRectanglesRequest()
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        return (request.results ?? []).map { o in
            let b = o.boundingBox
            return CGRect(x: b.minX, y: 1 - b.maxY, width: b.width, height: b.height)
        }
    }
}

enum Reframe {
    struct Settings: Equatable {
        /// Samples per second.
        var rate = 3.0
        /// The window does not move while the face center stays within this fraction of the window width from its center.
        var deadZone = 0.18
        /// Fastest window motion, source widths per second.
        var maxSpeed = 0.35
        /// Smoothing time constant, seconds.
        var smoothing = 0.45
        /// Another face must be this much more prominent ...
        var switchRatio = 1.6
        /// ... for this long before the frame moves to it.
        var switchHold = 0.8
    }

    /// Width of the visible window as a fraction of the source width (1 when the source is not wider than the output).
    static func windowWidth(sourceAspect: Double, outputAspect: Double) -> Double {
        guard sourceAspect > 0, outputAspect > 0 else { return 1 }
        return min(1, outputAspect / sourceAspect)
    }

    /// The window center kept so the window stays inside the frame.
    static func clamp(_ cx: Double, width: Double) -> Double {
        let half = width / 2
        return half >= 0.5 ? 0.5 : max(half, min(1 - half, cx))
    }

    /// How much a face draws the eye: its area, less when it is far from the middle.
    static func prominence(_ r: CGRect) -> Double {
        let area = Double(r.width * r.height)
        let off = abs(Double(r.midX) - 0.5) + 0.5 * abs(Double(r.midY) - 0.45)
        return area * max(0.2, 1 - off)
    }

    /// Window path for the samples (sorted by time) of a source with `sourceAspect`, shown in `outputAspect`.
    static func path(_ samples: [FaceSample], sourceAspect: Double, outputAspect: Double,
                     settings s: Settings = Settings()) -> [ReframeKey] {
        let w = windowWidth(sourceAspect: sourceAspect, outputAspect: outputAspect)
        guard !samples.isEmpty else { return [] }
        guard w < 0.999 else { return samples.map { ReframeKey(t: $0.t, cx: 0.5) } }
        var keys: [ReframeKey] = []
        var subject: CGRect?
        var challenger: (rect: CGRect, since: Double)?
        var target = 0.5
        var cx = 0.5
        var lastT = samples[0].t
        var first = true
        for sample in samples {
            // 1. Which face to follow.
            if let best = sample.faces.max(by: { prominence($0) < prominence($1) }) {
                if let cur = subject {
                    // The followed face in this frame is the one nearest to where it was.
                    let same = sample.faces.min { abs($0.midX - cur.midX) + abs($0.midY - cur.midY) < abs($1.midX - cur.midX) + abs($1.midY - cur.midY) }
                    let near = same.map { abs($0.midX - cur.midX) < 0.25 } ?? false
                    if let same, near {
                        subject = same
                        if best != same && prominence(best) > prominence(same) * s.switchRatio {
                            if let c = challenger, abs(c.rect.midX - best.midX) < 0.15 {
                                if sample.t - c.since >= s.switchHold {
                                    subject = best
                                    challenger = nil
                                } else {
                                    challenger = (best, c.since)
                                }
                            } else {
                                challenger = (best, sample.t)
                            }
                        } else {
                            challenger = nil
                        }
                    } else {
                        // The followed face is gone: take the most prominent one.
                        subject = best
                        challenger = nil
                    }
                } else {
                    subject = best
                }
            }
            // No face: keep the last subject (the window holds).
            // 2. Dead zone: move the target only when the face leaves it.
            if let f = subject {
                let fx = Double(f.midX)
                if first || abs(fx - target) > s.deadZone * w {
                    target = fx
                }
            }
            target = clamp(target, width: w)
            // 3. Smooth, speed-limited motion toward the target.
            let dt = max(0, sample.t - lastT)
            if first {
                cx = target
                first = false
            } else if dt > 0 {
                let k = 1 - exp(-dt / max(0.01, s.smoothing))
                var step = (target - cx) * k
                let limit = s.maxSpeed * dt
                step = max(-limit, min(limit, step))
                cx += step
            }
            cx = clamp(cx, width: w)
            keys.append(ReframeKey(t: sample.t, cx: cx))
            lastT = sample.t
        }
        return keys
    }

    /// The faces seen in a picture cropped to `crop` (fractions of the frame), in fractions of that picture.
    /// A face whose middle is cut off is not visible, so it is not followed.
    static func samples(_ samples: [FaceSample], inside crop: CGRect) -> [FaceSample] {
        samples.map { s in
            FaceSample(t: s.t, faces: s.faces.compactMap { f -> CGRect? in
                guard f.midX >= crop.minX, f.midX <= crop.maxX, f.midY >= crop.minY, f.midY <= crop.maxY else { return nil }
                return CGRect(x: (f.minX - crop.minX) / crop.width, y: (f.minY - crop.minY) / crop.height,
                              width: f.width / crop.width, height: f.height / crop.height)
            })
        }
    }

    /// A path saved in fractions of the whole frame, in fractions of a picture cropped to `crop`.
    static func path(_ keys: [ReframeKey], inside crop: CGRect) -> [ReframeKey] {
        // Without faces the window stays in the middle of whatever is shown.
        guard keys.contains(where: { $0.cx != 0.5 }) else { return keys }
        return keys.map { ReframeKey(t: $0.t, cx: ($0.cx - Double(crop.minX)) / Double(crop.width)) }
    }

    /// Window center at source time `t`, linear between keys, plus the manual offset.
    static func center(_ keys: [ReframeKey], at t: Double, offset: Double, width: Double) -> Double {
        guard let firstKey = keys.first else { return clamp(0.5 + offset, width: width) }
        var c = firstKey.cx
        if t >= keys[keys.count - 1].t {
            c = keys[keys.count - 1].cx
        } else if t > firstKey.t {
            var lo = 0, hi = keys.count - 1
            while hi - lo > 1 {
                let mid = (lo + hi) / 2
                if keys[mid].t <= t { lo = mid } else { hi = mid }
            }
            let a = keys[lo], b = keys[hi]
            let f = (t - a.t) / max(1e-6, b.t - a.t)
            c = a.cx + (b.cx - a.cx) * f
        }
        return clamp(c + offset, width: width)
    }

    /// Finds faces in `[start, start + duration)` of the source, `rate` times a second.
    /// Runs off the main thread; reports 0...1 and stops at cancellation.
    static func analyze(url: URL, start: Double, duration: Double, rate: Double = Settings().rate,
                        detector: FaceDetecting = VisionFaceDetector(),
                        progress: @Sendable (Double) -> Void) async throws -> [FaceSample] {
        let asset = AVURLAsset(url: url)
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 480, height: 480)
        gen.requestedTimeToleranceBefore = CMTime(seconds: 0.1, preferredTimescale: 600)
        gen.requestedTimeToleranceAfter = CMTime(seconds: 0.1, preferredTimescale: 600)
        let count = max(1, Int((duration * rate).rounded(.up)))
        var out: [FaceSample] = []
        out.reserveCapacity(count)
        for i in 0..<count {
            try Task.checkCancellation()
            let t = start + min(duration, Double(i) / rate)
            let faces: [CGRect]
            do {
                let image = try await gen.image(at: CMTime(seconds: t, preferredTimescale: 600)).image
                faces = try autoreleasepool { try detector.faces(in: image) }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // An unreadable frame counts as a frame without faces.
                faces = []
            }
            out.append(FaceSample(t: t, faces: faces))
            progress(Double(i + 1) / Double(count))
        }
        return out
    }

    /// Output frames this narrow (9:16) use the reframe path of the parts that have one.
    static func isVertical(_ size: CGSize) -> Bool { size.width / max(1, size.height) < widestVertical }
    static let widestVertical = 0.75
}

// MARK: - Editing

extension Editor {
    /// Finds faces in the selected part and makes its 9:16 path. Switches the format to 9:16 if needed.
    func autoReframe() {
        guard let i = selectedClipIndex else { return }
        let clip = project.clips[i]
        guard !clip.isPhoto else {
            showToast(localized("Auto reframe works with video parts."))
            return
        }
        pause()
        let rate = Reframe.Settings().rate
        let sourceAspect = clip.dispW / max(1, clip.dispH)
        let id = clip.id
        runWork(WorkProgress(title: localized("Following faces"), fraction: 0, keepsScreenOn: true, background: .cancel)) { [weak self] report in
            report.message(localized("Looking for faces in the part"))
            let samples = try await Reframe.analyze(url: clip.url, start: clip.srcStart, duration: clip.duration * clip.speed, rate: rate) {
                report.fraction($0)
            }
            let keys = Reframe.path(samples, sourceAspect: sourceAspect, outputAspect: 9.0 / 16.0)
            let found = samples.contains { !$0.faces.isEmpty }
            await MainActor.run {
                guard let self, let j = self.project.clips.firstIndex(where: { $0.id == id }) else { return }
                self.pushUndo()
                self.project.clips[j].faces = samples
                self.project.clips[j].reframe = keys
                self.project.clips[j].reframeOn = true
                self.project.clips[j].reframeOffset = 0
                if self.project.aspectIdx != 1 {
                    self.project.aspectIdx = 1
                    self.showToast(localized("Format switched to 9:16"))
                } else if !found {
                    self.showToast(localized("No faces found: the frame stays in the middle."))
                }
                self.clipsChanged()
            }
        }
    }

    func setReframe(on: Bool) {
        guard let i = selectedClipIndex else { return }
        pushUndo()
        project.clips[i].reframeOn = on
        clipsChanged()
    }

    func setReframeOffset(_ v: Double) {
        guard let i = selectedClipIndex else { return }
        pushUndo()
        project.clips[i].reframeOffset = max(-0.5, min(0.5, v))
        clipsChanged()
    }
}

/// Settings of the 9:16 face following for the selected part.
struct ReframeSheet: View {
    @ObservedObject var ed: Editor
    @Environment(\.dismiss) private var dismiss
    @State private var offset: Double = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                MText(localized("Auto reframe 9:16"), size: 18, bold: true)
                Spacer()
                IconButton(icon: "ic_close", label: localized("Close")) { dismiss() }
            }
            MText(localized("The frame follows the most noticeable face: the largest one near the middle. It does not know who is speaking."),
                  size: 13, color: Theme.text2)
            if let i = ed.selectedClipIndex {
                let c = ed.project.clips[i]
                if c.reframe.isEmpty {
                    PrimaryButton(label: localized("Find faces"), fullWidth: true) { ed.autoReframe() }
                        .accessibilityLabel(localized("Find faces and follow them in 9:16"))
                } else {
                    SwitchRow(title: localized("Follow faces"), isOn: Binding(get: { c.reframeOn }, set: { ed.setReframe(on: $0) }))
                    SliderRow(title: localized("Shift the frame"), range: -50...50, step: 1, value: $offset, format: { "\(Int($0))%" }) {
                        ed.setReframeOffset(offset / 100)
                    }
                    .accessibilityLabel(localized("Shift the frame left or right"))
                    ActionChip(icon: "ic_video", label: localized("Find faces again")) { ed.autoReframe() }
                    if ed.project.aspectIdx != 1 {
                        MText(localized("The path is used when the format is 9:16."), size: 12, color: Theme.text2)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(18)
        .background(Theme.bg.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .presentationDetents([.medium])
        .onAppear {
            if let i = ed.selectedClipIndex { offset = ed.project.clips[i].reframeOffset * 100 }
        }
    }
}
