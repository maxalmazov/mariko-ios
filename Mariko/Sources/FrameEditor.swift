import AVFoundation
import SwiftUI

/// A crop as fractions of the frame: left, top, right, bottom.
struct CropFrame: Equatable {
    static let minimumSide = 0.08
    static let full = CropFrame(left: 0, top: 0, right: 1, bottom: 1)
    var left: Double
    var top: Double
    var right: Double
    var bottom: Double

    var width: Double { right - left }
    var height: Double { bottom - top }

    /// Which sides a finger moves; all of them: the whole frame.
    struct Sides: Equatable {
        var left = false
        var top = false
        var right = false
        var bottom = false
        static let all = Sides(left: true, top: true, right: true, bottom: true)
    }

    /// The frame after its `sides` were moved by fractions of the video, inside the video.
    /// - Parameters:
    ///   - lock: width to height in pixels to keep; 0: free.
    ///   - video: the size of the video in pixels.
    func moved(_ sides: Sides, dx: Double, dy: Double, lock: Double, video: CGSize) -> CropFrame {
        if sides == .all {
            let l = max(0, min(1 - width, left + dx)), t = max(0, min(1 - height, top + dy))
            return CropFrame(left: l, top: t, right: l + width, bottom: t + height)
        }
        var n = self
        if sides.left { n.left = max(0, min(right - Self.minimumSide, left + dx)) }
        if sides.top { n.top = max(0, min(bottom - Self.minimumSide, top + dy)) }
        if sides.right { n.right = min(1, max(left + Self.minimumSide, right + dx)) }
        if sides.bottom { n.bottom = min(1, max(top + Self.minimumSide, bottom + dy)) }
        guard lock > 0 else { return n }
        // Proportions are kept: the height follows the width, and what does not fit makes the width smaller.
        let vw = Double(max(1, video.width)), vh = Double(max(1, video.height))
        let room = sides.top ? n.bottom : 1 - n.top
        let h = min(room, n.width * vw / lock / vh), w = h * vh * lock / vw
        if sides.top { n.top = n.bottom - h } else { n.bottom = n.top + h }
        if sides.left { n.left = n.right - w } else { n.right = n.left + w }
        return n
    }

    /// The largest frame of the proportions inside this one, around its middle.
    func locked(to lock: Double, video: CGSize) -> CropFrame {
        guard lock > 0 else { return self }
        let vw = Double(max(1, video.width)), vh = Double(max(1, video.height))
        var w = width * vw, h = height * vh
        if w / h > lock { w = h * lock } else { h = w / lock }
        if w > vw { w = vw; h = w / lock }
        if h > vh { h = vh; w = h * lock }
        let cx = (left + right) / 2 * vw, cy = (top + bottom) / 2 * vh
        let l = max(0, min(vw - w, cx - w / 2)), t = max(0, min(vh - h, cy - h / 2))
        return CropFrame(left: l / vw, top: t / vh, right: (l + w) / vw, bottom: (t + h) / vh)
    }
}

extension Editor {
    /// The video whose frame is cut: its file, size, crop and the moment to show.
    struct CropSource {
        let url: URL
        let size: CGSize
        let crop: CropFrame
        let time: Double
        /// Parts made from the same file.
        let parts: Int
        var isPhoto = false
    }

    func cropSource(of target: EffectTarget) -> CropSource? {
        switch target {
        case .clip:
            guard let i = selectedClipIndex else { return nil }
            let c = project.clips[i]
            return CropSource(url: c.url, size: CGSize(width: c.dispW, height: c.dispH),
                              crop: CropFrame(left: c.cropL, top: c.cropT, right: c.cropR, bottom: c.cropB),
                              time: c.timeMap.source(local: pos - offset(of: i)),
                              parts: project.clips.filter { $0.file == c.file }.count, isPhoto: c.isPhoto)
        case .overlay(let i):
            guard let o = project.overlays[safe: i] else { return nil }
            return CropSource(url: o.url, size: CGSize(width: o.dispW, height: o.dispH),
                              crop: CropFrame(left: o.cropL, top: o.cropT, right: o.cropR, bottom: o.cropB),
                              time: o.srcStart + max(0, min(o.duration, pos - o.start)) * o.speed, parts: 1, isPhoto: o.isPhoto)
        }
    }

    /// Cuts the frame as it was set on the screen; nothing is recorded when it is the same.
    func applyCrop(to target: EffectTarget) {
        guard let source = cropSource(of: target) else { return }
        let f = pages.crop
        guard f != source.crop || (pages.isScopeChosen && pages.cropsAllParts) else { return }
        switch target {
        case .clip: setCrop([f.left, f.top, f.right, f.bottom], all: pages.cropsAllParts)
        case .overlay(let i): updateOverlay(i) { o in
            o.cropL = f.left
            o.cropT = f.top
            o.cropR = f.right
            o.cropB = f.bottom
        }
        }
    }
}

/// The whole frame of the video with the part that stays, on the picture area of focus mode.
struct FrameEditor: View {
    @ObservedObject var ed: Editor
    let target: EffectTarget
    @State private var image: CGImage?
    @State private var drag: (from: CropFrame, sides: CropFrame.Sides)?

    var body: some View {
        GeometryReader { geo in
            if let source = ed.cropSource(of: target) {
                // Room for the corners at the edges.
                let area = CGSize(width: max(1, geo.size.width - 32), height: max(1, geo.size.height - 32))
                let fit = AVMakeRect(aspectRatio: source.size, insideRect: CGRect(origin: .zero, size: area)).size
                ZStack {
                    Color.black
                    picture(fit).frame(width: fit.width * k, height: fit.height * k).offset(ed.viewZoom.offset)
                    outline(fit, in: geo.size)
                    TouchSurface(zoom: $ed.viewZoom, picture: fit, slop: 0, zoomsView: { true }, onDrag: { touch in
                        if drag == nil { drag = (ed.pages.crop, sides(at: touch.start, picture: fit)) }
                        guard let drag else { return }
                        ed.pages.crop = drag.from.moved(drag.sides, dx: Double(touch.translation.width / (fit.width * k)),
                                                        dy: Double(touch.translation.height / (fit.height * k)), lock: ed.pages.cropLock, video: source.size)
                    }, onEnd: { _ in drag = nil })
                    .accessibilityElement()
                    .accessibilityLabel(localized("Frame"))
                    .accessibilityValue(localized("%d by %d percent", Int((ed.pages.crop.width * 100).rounded()), Int((ed.pages.crop.height * 100).rounded())))
                    .accessibilityHint(localized("Drag the corners of the frame, or move it whole."))
                    .accessibilityIdentifier("frame.surface")
                }
                .task { image = await Self.frame(of: source) }
            }
        }
    }

    private var k: CGFloat { CGFloat(ed.viewZoom.scale) }

    @ViewBuilder private func picture(_ fit: CGSize) -> some View {
        if let image { Image(decorative: image, scale: 1).resizable() } else { Color.black }
    }

    /// The frame on the screen, from the middle of the area.
    private func rect(_ f: CropFrame, picture: CGSize) -> CGRect {
        let a = ed.viewZoom.point(of: CGPoint(x: f.left, y: f.top), picture: picture), b = ed.viewZoom.point(of: CGPoint(x: f.right, y: f.bottom), picture: picture)
        return CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y)
    }

    private func corners(_ r: CGRect) -> [(point: CGPoint, sides: CropFrame.Sides)] {
        let a = r.outsideHandles
        return [(CGPoint(x: a.minX, y: a.minY), .init(left: true, top: true)), (CGPoint(x: a.maxX, y: a.minY), .init(top: true, right: true)),
                (CGPoint(x: a.maxX, y: a.maxY), .init(right: true, bottom: true)), (CGPoint(x: a.minX, y: a.maxY), .init(left: true, bottom: true))]
    }

    private func sides(at p: CGPoint, picture: CGSize) -> CropFrame.Sides {
        let near = corners(rect(ed.pages.crop, picture: picture)).min { hypot($0.point.x - p.x, $0.point.y - p.y) < hypot($1.point.x - p.x, $1.point.y - p.y) }
        guard let near, abs(near.point.x - p.x) <= PictureHandle.touch / 2 + 4, abs(near.point.y - p.y) <= PictureHandle.touch / 2 + 4 else { return .all }
        return near.sides
    }

    private func outline(_ fit: CGSize, in area: CGSize) -> some View {
        let r = rect(ed.pages.crop, picture: fit).offsetBy(dx: area.width / 2, dy: area.height / 2)
        let whole = rect(.full, picture: fit).offsetBy(dx: area.width / 2, dy: area.height / 2)
        return ZStack(alignment: .topLeading) {
            Path { p in
                p.addRect(whole)
                p.addRect(r)
            }
            .fill(Color.black.opacity(0.55), style: FillStyle(eoFill: true))
            Path(r).stroke(Color.white, lineWidth: 2)
            ForEach(0..<4, id: \.self) { n in PictureHandle().position(corners(r)[n].point) }
        }
        .allowsHitTesting(false)
    }

    private static func frame(of source: Editor.CropSource) async -> CGImage? {
        if source.isPhoto {
            let url = source.url
            return await Task.detached { PhotoCache.decode(url, maxSide: 1280) }.value
        }
        let gen = AVAssetImageGenerator(asset: AVURLAsset(url: source.url))
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 1280, height: 1280)
        gen.requestedTimeToleranceBefore = .zero
        gen.requestedTimeToleranceAfter = .zero
        return try? await gen.image(at: CMTime(seconds: source.time, preferredTimescale: 600)).image
    }
}

extension CGRect {
    /// Where the corner handles stand: on the corners, or outside an object so small that they would cover it.
    var outsideHandles: CGRect {
        func out(_ side: CGFloat) -> CGFloat { side < 2 * PictureHandle.touch ? min(22, PictureHandle.touch - side / 2) : 0 }
        return insetBy(dx: -max(0, out(width)), dy: -max(0, out(height)))
    }
}

/// Proportions of the frame, and whether other parts of the same video follow.
struct FrameControls: View {
    @ObservedObject var ed: Editor
    let target: EffectTarget

    var body: some View {
        if let source = ed.cropSource(of: target) {
            ChipRow {
                let own = Double(source.size.width / max(1, source.size.height))
                let locks: [(String, Double)] = [(localized("Free"), 0), (localized("As is"), own), ("9:16", 9.0 / 16), ("1:1", 1), ("4:5", 0.8), ("16:9", 16.0 / 9)]
                ForEach(locks.indices, id: \.self) { n in
                    Chip(label: locks[n].0, selected: abs(ed.pages.cropLock - locks[n].1) < 0.001) {
                        ed.pages.cropLock = locks[n].1
                        ed.pages.crop = ed.pages.crop.locked(to: locks[n].1, video: source.size)
                    }
                }
                Chip(label: localized("Reset")) {
                    ed.pages.crop = .full
                    ed.pages.cropLock = 0
                }
            }
            if source.parts > 1 {
                Chip(label: localized("For all parts of this video"), selected: ed.pages.cropsAllParts) {
                    ed.pages.cropsAllParts.toggle()
                    ed.pages.isScopeChosen = true
                }
            }
        }
    }
}
