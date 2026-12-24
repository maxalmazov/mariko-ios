import CoreGraphics
import Foundation

/// Which part of the source frame a video part shows at each moment. One answer for the preview, the export
/// and freeze frames.
///
/// The steps go in this order: crop, stabilization, reframe. Each one takes a rectangle inside the previous
/// one. What was measured (shake, faces) is kept in fractions of the whole frame and converted here, so a crop
/// changed later needs no new analysis.
struct PictureWindow: Sendable {
    /// Fractions of the upright frame, from its top-left corner.
    let crop: CGRect
    let steady: SteadyPath?
    /// Path of the face-following window, in fractions of the cropped picture; nil when it is not used.
    let follow: [ReframeKey]?
    let followOffset: Double
    private let map: TimeMap
    /// Nothing is cut off at any moment.
    let isWhole: Bool

    /// - Parameter vertical: the output is a vertical frame, where parts follow faces.
    init(of clip: Clip, vertical: Bool) {
        crop = clip.cropRect
        map = clip.timeMap
        steady = clip.isPhoto || clip.stabilization.isEmpty ? nil : Stabilizer.path(for: clip.stabilization, visible: clip.cropRect.size)
        follow = vertical && clip.reframeOn && !clip.isPhoto && !clip.reframe.isEmpty ? clip.facePath : nil
        followOffset = clip.reframeOffset
        isWhole = !clip.hasCrop && steady == nil && follow == nil
    }

    /// The visible part changes with time or depends on the output format.
    var moves: Bool { steady != nil || follow != nil }

    /// The visible part `local` seconds after the start of the part, in fractions of the whole frame.
    /// - Parameters:
    ///   - frame: size of the upright source frame; only its shape matters.
    ///   - outputAspect: width / height of the output.
    func rect(at local: Double, frame: CGSize, outputAspect: Double) -> CGRect {
        var x = Double(crop.minX), y = Double(crop.minY), w = Double(crop.width), h = Double(crop.height)
        let time = map.source(local: local)
        if let steady {
            // The picture moves against the shake, so the window moves with it.
            let c = Stabilizer.correction(steady.keys, at: time)
            let room = 1 - 1 / steady.zoom
            x += w * min(max(0, room / 2 - c.dx), room)
            y += h * min(max(0, room / 2 - c.dy), room)
            w /= steady.zoom
            h /= steady.zoom
        }
        if let follow {
            let aspect = w * Double(frame.width) / max(0.001, h * Double(frame.height))
            let width = Reframe.windowWidth(sourceAspect: aspect, outputAspect: outputAspect)
            if width < 0.999 {
                let c = Reframe.center(follow, at: time, offset: followOffset, width: width)
                x += w * (c - width / 2)
                w *= width
            }
        }
        return CGRect(x: x, y: y, width: w, height: h)
    }
}

extension Clip {
    /// The face-following path for the current crop, in fractions of the cropped picture. Projects saved
    /// without the found faces convert their finished path instead.
    var facePath: [ReframeKey] {
        guard !faces.isEmpty else { return Reframe.path(reframe, inside: cropRect) }
        return Reframe.path(Reframe.samples(faces, inside: cropRect), sourceAspect: effW / max(1, effH), outputAspect: 9.0 / 16.0)
    }
}
