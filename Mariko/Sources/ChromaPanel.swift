import AVFoundation
import SwiftUI

/// Green screen removal of a window: the color is chosen from the video with a finger, or green and blue.
struct ChromaSheet: View {
    @ObservedObject var ed: Editor
    let index: Int
    @Environment(\.dismiss) private var dismiss
    @State private var k = ChromaKey()

    private static let colors: [(name: String, color: UInt32)] = [("Green", ChromaKey.green), ("Blue", ChromaKey.blue)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    MText(localized("Chroma key"), size: 18, bold: true)
                    Spacer()
                    IconButton(icon: "ic_close", label: localized("Close")) { dismiss() }
                }
                SwitchRow(title: localized("Remove the background color"), subtitle: localized("For videos shot on a green or blue screen"),
                          isOn: Binding(get: { k.on }, set: { on in
                              k.on = on
                              // An untouched key starts with the green of a screen.
                              if on, k.color == nil, k.hue == ChromaKey().hue, k.tolerance == ChromaKey().tolerance { k.pick(ChromaKey.green) }
                              save()
                          }))
                if k.on { controls }
            }
            .padding(18)
        }
        .background(Theme.bg.ignoresSafeArea())
        .preferredColorScheme(.dark)
        // Low enough to leave the video above it free for a finger.
        .presentationDetents([.height(300), .medium, .large])
        .presentationBackgroundInteraction(.enabled(upThrough: .medium))
        .onAppear { if let o = ed.project.overlays[safe: index] { k = o.chroma } }
        .onDisappear { ed.colorPickOverlay = nil }
        // A picked color and Undo change the key too.
        .onChange(of: ed.project.overlays[safe: index]?.chroma) { _, now in if let now { k = now } }
    }

    @ViewBuilder private var controls: some View {
        HStack(spacing: 8) {
            ForEach(Self.colors.indices, id: \.self) { c in
                Chip(label: localized(Self.colors[c].name), selected: k.color == Self.colors[c].color, size: 14, height: Metrics.touch) {
                    k.pick(Self.colors[c].color)
                    save()
                }
            }
            if let color = k.color {
                Circle()
                    .fill(Color(argb: 0xFF000000 | color))
                    .overlay(Circle().stroke(.white, lineWidth: 1.5))
                    .frame(width: 32, height: 32)
                    .accessibilityElement()
                    .accessibilityLabel(localized("The removed color"))
            }
        }
        if ed.colorPickOverlay == index {
            MText(localized("Move a finger over the background in the window and lift it on the color to remove."), size: 13)
            ActionChip(icon: "ic_close", label: localized("Do not pick")) { ed.colorPickOverlay = nil }
        } else {
            ActionChip(icon: "ic_style", label: localized("Pick the color on the video")) { startPicking() }
        }
        if k.color == nil {
            // A key made in an earlier version keeps its settings until a color is chosen.
            slider(localized("Color hue"), \.hue, 0...359, step: 1) { "\(Int($0))°" }
            slider(localized("Tolerance"), \.tolerance, 0.02...0.6, step: 0.01, format: Self.percent)
            slider(localized("Edge softness"), \.softness, 0...0.4, step: 0.01, format: Self.percent)
        } else {
            slider(localized("Tolerance"), \.tolerance, 0...1, step: 0.01, format: Self.percent)
            slider(localized("Edge softness"), \.softness, 0...1, step: 0.01, format: Self.percent)
            slider(localized("Remove the tint from the edges"), \.spill, 0...1, step: 0.05, format: Self.percent)
            MText(localized("A larger tolerance removes more shades. If edges of a face or clothes disappear, make it smaller."), size: 12, color: Theme.text2)
        }
    }

    private static func percent(_ v: Double) -> String { "\(Int((v * 100).rounded()))%" }

    private func slider(_ title: String, _ key: WritableKeyPath<ChromaKey, Double>, _ range: ClosedRange<Double>, step: Double,
                        format: @escaping (Double) -> String) -> some View {
        SliderRow(title: title, range: range, step: step, value: Binding(get: { k[keyPath: key] }, set: { k[keyPath: key] = $0 }), format: format) { save() }
    }

    private func startPicking() {
        guard let o = ed.project.overlays[safe: index] else { return }
        ed.pause()
        // The window must be on the screen to touch it.
        if ed.pos < o.start || ed.pos >= o.end { ed.seek(to: min(o.start + 0.05, max(o.start, o.end - 0.01))) }
        ed.colorPickOverlay = index
    }

    private func save() {
        let v = k
        ed.updateOverlay(index) { $0.chroma = v }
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
        let gen = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: maxSide, height: maxSide)
        gen.requestedTimeToleranceBefore = CMTime(seconds: 0.05, preferredTimescale: 600)
        gen.requestedTimeToleranceAfter = CMTime(seconds: 0.05, preferredTimescale: 600)
        let time = srcStart + min(max(0, local), max(0, duration - 0.02)) * speed
        let image = try await gen.image(at: CMTime(seconds: time, preferredTimescale: 600)).image
        let w = CGFloat(image.width), h = CGFloat(image.height)
        var r = CGRect(x: cropL * w, y: cropT * h, width: max(1, (cropR - cropL) * w), height: max(1, (cropB - cropT) * h))
        if shape == 2 {
            let side = min(r.width, r.height)
            r = CGRect(x: r.midX - side / 2, y: r.midY - side / 2, width: side, height: side)
        }
        return image.cropping(to: r) ?? image
    }
}

/// While a color is picked, the window is shown as filmed; the finger moves a loupe over it, and lifting it
/// takes the color. It lies over the whole preview, so nothing else moves.
struct ColorPickHandles: View {
    @ObservedObject var ed: Editor
    let index: Int
    let size: CGSize
    @State private var image: CGImage?
    @State private var pixels: PixelColors?
    @State private var finger: CGPoint?

    var body: some View {
        if let o = ed.project.overlays[safe: index] {
            let picture = PicturePlacement(of: o, at: ed.pos - o.start, canvas: size)
            ZStack {
                Color.black.opacity(0.35)
                if let image {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .frame(width: picture.size.width, height: picture.size.height)
                        .rotationEffect(.degrees(picture.rotation))
                        .position(picture.center)
                }
                if let finger, let color = self.color(at: finger, on: picture) {
                    Circle()
                        .fill(Color(argb: 0xFF000000 | color))
                        .overlay(Circle().stroke(.white, lineWidth: 3))
                        .overlay(Circle().stroke(.black.opacity(0.5), lineWidth: 1))
                        .frame(width: 56, height: 56)
                        // Above the finger, so it is not covered by it.
                        .position(x: finger.x, y: finger.y - 60)
                    Circle().stroke(.white, lineWidth: 2).frame(width: 14, height: 14).position(finger)
                }
            }
            .frame(width: size.width, height: size.height)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { finger = $0.location }
                .onEnded { v in
                    finger = nil
                    guard let color = self.color(at: v.location, on: picture) else { return }
                    ed.updateOverlay(index) { $0.chroma.pick(color) }
                    ed.colorPickOverlay = nil
                })
            .accessibilityElement()
            .accessibilityLabel(localized("Pick the color on the video"))
            .accessibilityHint(localized("Move a finger over the background in the window and lift it on the color to remove."))
            .task {
                do {
                    let frame = try await o.plainFrame(at: ed.pos - o.start)
                    try Task.checkCancellation()
                    image = frame
                    pixels = await Task.detached { PixelColors(frame) }.value
                } catch {
                    guard !Task.isCancelled else { return }
                    ed.showToast(localized("The frame could not be read"))
                    ed.colorPickOverlay = nil
                }
            }
        }
    }

    /// The color under a point of the preview; nil outside the window.
    private func color(at point: CGPoint, on picture: PicturePlacement) -> UInt32? {
        guard let pixels, let place = picture.place(of: point) else { return nil }
        return pixels.color(at: place)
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
