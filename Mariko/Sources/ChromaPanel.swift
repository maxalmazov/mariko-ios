import AVFoundation
import SwiftUI

private let screenColors: [(name: String, color: UInt32)] = [("Green", ChromaKey.green), ("Blue", ChromaKey.blue)]

extension Editor {
    /// Removes a color from the window; the key is on from now.
    func pickChroma(_ color: UInt32, of index: Int) {
        updateOverlay(index) {
            $0.chroma.pick(color)
            $0.chroma.on = true
        }
    }
}

/// Green screen removal of a window: on or off, the color, how much of it goes.
struct ChromaControls: View {
    @ObservedObject var ed: Editor
    let index: Int
    @State private var k = ChromaKey()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SwitchRow(title: localized("Remove the background color"), subtitle: localized("For videos shot on a green or blue screen"),
                      isOn: Binding(get: { k.on }, set: { on in
                          k.on = on
                          // An untouched key starts with the green of a screen.
                          if on, k.color == nil, k.hue == ChromaKey().hue, k.tolerance == ChromaKey().tolerance { k.pick(ChromaKey.green) }
                          save()
                      }))
            if k.on { controls }
        }
        .onAppear { if let o = ed.project.overlays[safe: index] { k = o.chroma } }
        // A picked color and Undo change the key too.
        .onChange(of: ed.project.overlays[safe: index]?.chroma) { _, now in if let now { k = now } }
    }

    @ViewBuilder private var controls: some View {
        HStack(spacing: Metrics.gap) { ChromaColorChips(ed: ed, index: index) }
        SecondaryButton(icon: "ic_style", label: localized("Take the color from the video")) { ed.open(.chromaColor(index)) }
        if k.color == nil {
            // A key made in an earlier version keeps its settings until a color is chosen.
            slider(localized("Color hue"), \.hue, 0...359, step: 1) { "\(Int($0))°" }
            slider(localized("Tolerance"), \.tolerance, 0.02...0.6, step: 0.01, format: percent)
            slider(localized("Edge softness"), \.softness, 0...0.4, step: 0.01, format: percent)
        } else {
            slider(localized("Tolerance"), \.tolerance, 0...1, step: 0.01, format: percent)
            slider(localized("Edge softness"), \.softness, 0...1, step: 0.01, format: percent)
            slider(localized("Remove the tint from the edges"), \.spill, 0...1, step: 0.05, format: percent)
            MText(localized("A larger tolerance removes more shades. If edges of a face or clothes disappear, make it smaller."), size: TextSize.secondary, color: Theme.text2)
        }
    }

    private func slider(_ title: String, _ key: WritableKeyPath<ChromaKey, Double>, _ range: ClosedRange<Double>, step: Double,
                        format: @escaping (Double) -> String) -> some View {
        SliderRow(title: title, range: range, step: step, value: Binding(get: { k[keyPath: key] }, set: { k[keyPath: key] = $0 }), format: format) { save() }
    }

    private func save() {
        let v = k
        ed.updateOverlay(index) { $0.chroma = v }
    }
}

private func percent(_ v: Double) -> String { "\(Int((v * 100).rounded()))%" }

/// Green, blue, and the color that is removed now.
private struct ChromaColorChips: View {
    @ObservedObject var ed: Editor
    let index: Int

    var body: some View {
        let color = ed.project.overlays[safe: index]?.chroma.color
        ForEach(screenColors.indices, id: \.self) { c in
            Chip(label: localized(screenColors[c].name), selected: color == screenColors[c].color) { ed.pickChroma(screenColors[c].color, of: index) }
        }
        if let color { ColorDot(color: color).accessibilityLabel(localized("The removed color")).accessibilityValue(String(format: "#%06X", color)) }
    }
}

/// The bar of the color tool: the color, then the result with one slider at a time.
struct ChromaColorControls: View {
    @ObservedObject var ed: Editor
    let index: Int

    var body: some View {
        if let key = ed.project.overlays[safe: index]?.chroma {
            switch ed.pages.chroma {
            case .color:
                ChipRow {
                    ChromaColorChips(ed: ed, index: index)
                    Chip(label: localized("Result")) { ed.pages.chroma = .result }.accessibilityIdentifier("chroma.result")
                }
            case .result:
                ChipRow {
                    Chip(label: localized("Color")) {
                        ed.viewZoom = ViewZoom()
                        ed.pages.chroma = .color
                    }
                    .accessibilityIdentifier("chroma.color")
                    ForEach(0..<3, id: \.self) { n in
                        Chip(label: Self.titles[n], selected: ed.pages.chromaSlider == n) { ed.pages.chromaSlider = n }
                    }
                }
                switch ed.pages.chromaSlider {
                case 0: slider(0, key.tolerance, key.color == nil ? 0.02...0.6 : 0...1) { v in ed.updateOverlay(index) { $0.chroma.tolerance = v } }
                case 1: slider(1, key.softness, key.color == nil ? 0...0.4 : 0...1) { v in ed.updateOverlay(index) { $0.chroma.softness = v } }
                default: slider(2, key.spill, 0...1) { v in ed.updateOverlay(index) { $0.chroma.spill = v } }
                }
            }
        }
    }

    private static var titles: [String] { [localized("Tolerance"), localized("Edge softness"), localized("Remove the tint")] }

    private func slider(_ n: Int, _ value: Double, _ range: ClosedRange<Double>, save: @escaping (Double) -> Void) -> some View {
        CompactSlider(title: Self.titles[n], range: range, value: value, format: percent, onEnd: save).id(n)
    }
}

/// The colors of one picture, for picking one with a finger.
struct PixelColors: Sendable {
    let width: Int
    let height: Int
    private let bytes: [UInt8]

    init?(_ image: CGImage) {
        let w = image.width, h = image.height
        guard w > 0, h > 0 else { return nil }
        var data = [UInt8](repeating: 0, count: w * h * 4)
        let isDrawn = data.withUnsafeMutableBytes { p -> Bool in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let ctx = CGContext(data: p.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard isDrawn else { return nil }
        width = w
        height = h
        bytes = data
    }

    /// Average 0xRRGGBB of a few pixels around a place, fractions from the top-left corner: one pixel may be noise.
    func color(at place: CGPoint, radius: Int = 3) -> UInt32 {
        func index(_ v: CGFloat, _ count: Int) -> Int { min(count - 1, max(0, Int(v * CGFloat(count)))) }
        let x = index(place.x, width), y = index(place.y, height)
        var sum = (0, 0, 0), n = 0
        for py in max(0, y - radius)...min(height - 1, y + radius) {
            for px in max(0, x - radius)...min(width - 1, x + radius) {
                let i = (py * width + px) * 4
                sum.0 += Int(bytes[i])
                sum.1 += Int(bytes[i + 1])
                sum.2 += Int(bytes[i + 2])
                n += 1
            }
        }
        func mean(_ v: Int) -> UInt32 { UInt32((Double(v) / Double(n)).rounded()) }
        return mean(sum.0) << 16 | mean(sum.1) << 8 | mean(sum.2)
    }
}

extension OverlayItem {
    /// The frame of the window's file at `local` seconds, cut the way the window shows it, without any effect.
    func plainFrame(at local: Double, maxSide: CGFloat = 640) async throws -> CGImage {
        let image = isPhoto ? try await photo(maxSide: maxSide) : try await videoFrame(at: local, maxSide: maxSide)
        let w = CGFloat(image.width), h = CGFloat(image.height)
        var r = CGRect(x: cropL * w, y: cropT * h, width: max(1, (cropR - cropL) * w), height: max(1, (cropB - cropT) * h))
        if shape == 2 {
            let side = min(r.width, r.height)
            r = CGRect(x: r.midX - side / 2, y: r.midY - side / 2, width: side, height: side)
        }
        return image.cropping(to: r) ?? image
    }

    private func photo(maxSide: CGFloat) async throws -> CGImage {
        let url = url
        guard let image = await Task.detached(operation: { PhotoCache.decode(url, maxSide: Int(maxSide)) }).value else { throw CocoaError(.fileReadCorruptFile) }
        return image
    }

    private func videoFrame(at local: Double, maxSide: CGFloat) async throws -> CGImage {
        let gen = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: maxSide, height: maxSide)
        gen.requestedTimeToleranceBefore = CMTime(seconds: 0.05, preferredTimescale: 600)
        gen.requestedTimeToleranceAfter = CMTime(seconds: 0.05, preferredTimescale: 600)
        let time = srcStart + min(max(0, local), max(0, duration - 0.02)) * speed
        return try await gen.image(at: CMTime(seconds: time, preferredTimescale: 600)).image
    }
}

/// Where the loupe stands: above the finger; near the top edge beside it. It never leaves the area and never lies on the finger.
enum Loupe {
    static let diameter: CGFloat = 96
    /// Screen points for one pixel of the frame.
    static let magnification: CGFloat = 8
    static let distance: CGFloat = 92

    /// Points are measured from the middle of the area.
    static func center(for finger: CGPoint, in area: CGSize) -> CGPoint {
        let r = diameter / 2 + 4, x = max(0, area.width / 2 - r), y = max(0, area.height / 2 - r)
        func inside(_ p: CGPoint) -> CGPoint { CGPoint(x: min(x, max(-x, p.x)), y: min(y, max(-y, p.y))) }
        let above = CGPoint(x: finger.x, y: finger.y - distance)
        if above.y >= -y { return inside(above) }
        return inside(CGPoint(x: finger.x + (finger.x > 0 ? -distance : distance), y: finger.y))
    }
}

/// The place a color is taken from. A finger that starts on the marker moves it slowly, for a precise choice.
enum ColorMarker {
    static let slowdown: CGFloat = 0.25
    /// A finger this close to the marker takes it.
    static let reach: CGFloat = 26

    static func moved(from place: CGPoint, by translation: CGSize, picture: CGSize, scale: CGFloat) -> CGPoint {
        clamped(CGPoint(x: place.x + translation.width * slowdown / max(1, picture.width * scale),
                        y: place.y + translation.height * slowdown / max(1, picture.height * scale)))
    }

    static func clamped(_ p: CGPoint) -> CGPoint { CGPoint(x: min(1, max(0, p.x)), y: min(1, max(0, p.y))) }
}

/// The frame of a window alone, as it was shot, as large as the screen allows. A finger moves the marker over it with a loupe;
/// lifting it takes the color, and the marker can be dragged further.
struct ChromaColorPicker: View {
    @ObservedObject var ed: Editor
    let index: Int
    @State private var image: CGImage?
    @State private var pixels: PixelColors?
    @State private var finger: CGPoint?
    /// The marker when a finger took it; nil while the finger is over the picture itself.
    @State private var markerStart: CGPoint?

    var body: some View {
        GeometryReader { geo in
            let source = image.map { CGSize(width: $0.width, height: $0.height) } ?? CGSize(width: 16, height: 9)
            let fit = AVMakeRect(aspectRatio: source, insideRect: CGRect(origin: .zero, size: geo.size)).size
            let k = CGFloat(ed.viewZoom.scale)
            ZStack {
                Color.black
                if let image {
                    Image(decorative: image, scale: 1).resizable().interpolation(k > 3 ? .none : .medium)
                        .frame(width: fit.width * k, height: fit.height * k)
                        .offset(ed.viewZoom.offset)
                }
                if let place = ed.pages.marker, let color = pixels?.color(at: place) {
                    let p = ed.viewZoom.point(of: place, picture: fit)
                    MarkerRing(color: color).offset(x: p.x, y: p.y)
                    if let finger, let image {
                        let c = Loupe.center(for: finger, in: geo.size)
                        LoupeView(image: image, place: place, color: color).offset(x: c.x, y: c.y)
                    }
                }
                TouchSurface(zoom: $ed.viewZoom, picture: fit, slop: 0, zoomsView: { true }, onTap: { p in
                    mark(ed.viewZoom.place(of: p, picture: fit))
                }, onDrag: { touch in
                    if finger == nil, let place = ed.pages.marker {
                        let p = ed.viewZoom.point(of: place, picture: fit)
                        markerStart = hypot(p.x - touch.start.x, p.y - touch.start.y) <= ColorMarker.reach ? place : nil
                    }
                    finger = touch.location
                    if let markerStart {
                        ed.pages.marker = ColorMarker.moved(from: markerStart, by: touch.translation, picture: fit, scale: k)
                    } else {
                        ed.pages.marker = ColorMarker.clamped(ed.viewZoom.place(of: touch.location, picture: fit))
                    }
                }, onEnd: { isDrag in
                    finger = nil
                    markerStart = nil
                    if isDrag, let place = ed.pages.marker { mark(place) }
                })
                .accessibilityElement()
                .accessibilityLabel(localized("Take the color from the video"))
                .accessibilityHint(localized("Move a finger over the background and lift it on the color to remove."))
                .accessibilityIdentifier("chroma.surface")
            }
        }
        // Another moment has another frame.
        .task(id: Int((ed.pos * 10).rounded())) { await load() }
    }

    private func mark(_ place: CGPoint) {
        guard CGRect(x: 0, y: 0, width: 1, height: 1).insetBy(dx: -0.001, dy: -0.001).contains(place), let pixels else { return }
        ed.pages.marker = ColorMarker.clamped(place)
        ed.pickChroma(pixels.color(at: ColorMarker.clamped(place)), of: index)
    }

    private func load() async {
        guard let o = ed.project.overlays[safe: index] else { return }
        do {
            let frame = try await o.plainFrame(at: ed.pos - o.start, maxSide: 1920)
            try Task.checkCancellation()
            let colors = await Task.detached { PixelColors(frame) }.value
            guard !Task.isCancelled else { return }
            image = frame
            pixels = colors
        } catch {
            guard !Task.isCancelled else { return }
            ed.showToast(localized("The frame could not be read"))
        }
    }
}

private struct MarkerRing: View {
    let color: UInt32

    var body: some View {
        Circle().fill(Color(argb: 0xFF000000 | color)).frame(width: 16, height: 16)
            .overlay(Circle().stroke(.white, lineWidth: 2))
            .overlay(Circle().stroke(.black.opacity(0.6), lineWidth: 1).padding(-2))
            .accessibilityHidden(true)
    }
}

/// Enlarged pixels around a place, with a cross in the middle and a ring in the color.
private struct LoupeView: View {
    let image: CGImage
    let place: CGPoint
    let color: UInt32

    var body: some View {
        Canvas { ctx, size in
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black))
            let m = Loupe.magnification, w = CGFloat(image.width), h = CGFloat(image.height)
            let x = place.x * w, y = place.y * h
            // Only the seen pixels are drawn.
            let seen = CGRect(x: x - size.width / 2 / m, y: y - size.height / 2 / m, width: size.width / m, height: size.height / m)
                .integral.intersection(CGRect(x: 0, y: 0, width: w, height: h))
            if !seen.isEmpty, let part = image.cropping(to: seen) {
                ctx.draw(Image(decorative: part, scale: 1).interpolation(.none),
                         in: CGRect(x: (seen.minX - x) * m + size.width / 2, y: (seen.minY - y) * m + size.height / 2, width: seen.width * m, height: seen.height * m))
            }
            var cross = Path()
            cross.move(to: CGPoint(x: size.width / 2 - 8, y: size.height / 2))
            cross.addLine(to: CGPoint(x: size.width / 2 + 8, y: size.height / 2))
            cross.move(to: CGPoint(x: size.width / 2, y: size.height / 2 - 8))
            cross.addLine(to: CGPoint(x: size.width / 2, y: size.height / 2 + 8))
            ctx.stroke(cross, with: .color(.black), lineWidth: 3)
            ctx.stroke(cross, with: .color(.white), lineWidth: 1)
        }
        .frame(width: Loupe.diameter, height: Loupe.diameter)
        .clipShape(Circle())
        .overlay(Circle().strokeBorder(Color(argb: 0xFF000000 | color), lineWidth: 7))
        .overlay(Circle().stroke(.white, lineWidth: 2))
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

extension PicturePlacement {
    /// A point of the preview in fractions of the picture from its top-left corner; nil outside the picture.
    func place(of point: CGPoint) -> CGPoint? {
        let p = point.applying(transform.inverted())
        let place = CGPoint(x: p.x / max(1, size.width) + 0.5, y: p.y / max(1, size.height) + 0.5)
        return CGRect(x: 0, y: 0, width: 1, height: 1).insetBy(dx: -1e-9, dy: -1e-9).contains(place) ? place : nil
    }
}
