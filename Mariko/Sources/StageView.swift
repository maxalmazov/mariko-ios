import AVFoundation
import SwiftUI
import UIKit

/// AVPlayerLayer host.
struct PlayerLayerView: UIViewRepresentable {
    let player: AVPlayer

    final class Host: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }

    func makeUIView(context: Context) -> Host {
        let v = Host()
        v.backgroundColor = .black
        v.playerLayer.videoGravity = .resizeAspect
        v.playerLayer.player = player
        return v
    }

    func updateUIView(_ uiView: Host, context: Context) {
        if uiView.playerLayer.player !== player { uiView.playerLayer.player = player }
    }
}

/// Preview: the video in the output frame plus the live subtitle that can be dragged,
/// pinched (size) and rotated, like in stories.
struct StageView: View {
    @ObservedObject var ed: Editor
    let onPickVideo: () -> Void

    var body: some View {
        GeometryReader { geo in
            let aspect = ed.canvasAspect
            let avail = geo.size
            let fit = avail.width / max(1, avail.height) > aspect
                ? CGSize(width: avail.height * aspect, height: avail.height)
                : CGSize(width: avail.width, height: avail.width / aspect)
            ZStack {
                if ed.project.clips.isEmpty {
                    EmptyStateView(onPick: onPickVideo)
                        .frame(width: avail.width, height: avail.height)
                } else {
                    ZStack {
                        PlayerLayerView(player: ed.player)
                            .contentShape(Rectangle())
                            .onTapGesture { ed.togglePlay() }
                        OverlayHandles(ed: ed, size: fit)
                        StickerOverlay(ed: ed, size: fit)
                        if ed.project.burn {
                            SubtitleOverlay(ed: ed, size: fit)
                        }
                    }
                    .frame(width: fit.width, height: fit.height)
                    .background(Color.black)
                    .clipShape(RoundedRectangle(cornerRadius: 26))
                }
            }
            .frame(width: avail.width, height: avail.height)
        }
    }
}

/// Invisible handle over the active video window: drag to move it, pinch to resize.
struct OverlayHandles: View {
    @ObservedObject var ed: Editor
    @ObservedObject private var clock: Clock
    let size: CGSize

    init(ed: Editor, size: CGSize) {
        _ed = ObservedObject(wrappedValue: ed)
        _clock = ObservedObject(wrappedValue: ed.clock)
        self.size = size
    }
    @State private var start: (Double, Double)?
    @State private var scaleStart: Double?

    var body: some View {
        if let i = ed.overlayAtPlayhead {
            let o = ed.project.overlays[i]
            let w = size.width * o.scale
            let h = o.shape == 2 ? w : w * o.dispH / max(1, o.dispW)
            Rectangle()
                .fill(Color.white.opacity(0.001))
                .overlay(
                    RoundedRectangle(cornerRadius: o.shape == 2 ? w / 2 : (o.shape == 1 ? min(w, h) * 0.12 : 0))
                        .stroke(ed.panel == .overlay && ed.selectedOverlay == i ? Theme.accent : .clear, lineWidth: 2)
                )
                .frame(width: w, height: h)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 3)
                        .onChanged { v in
                            if start == nil {
                                ed.pause()
                                ed.pushUndo()
                                ed.selectedOverlay = i
                                start = (o.cx, o.cy)
                            }
                            guard let s = start else { return }
                            ed.project.overlays[i].cx = max(0, min(1, s.0 + Double(v.translation.width / size.width)))
                            ed.project.overlays[i].cy = max(0, min(1, s.1 + Double(v.translation.height / size.height)))
                        }
                        .onEnded { _ in
                            start = nil
                            ed.clipsChanged()
                        }
                        .simultaneously(with: MagnifyGesture()
                            .onChanged { v in
                                if scaleStart == nil { scaleStart = o.scale }
                                ed.project.overlays[i].scale = max(0.04, min(1, (scaleStart ?? o.scale) * v.magnification))
                            }
                            .onEnded { _ in
                                scaleStart = nil
                                ed.clipsChanged()
                            })
                )
                .onTapGesture {
                    ed.pause()
                    ed.selectedOverlay = i
                    ed.panel = .overlay
                }
                .position(x: o.cx * size.width, y: o.cy * size.height)
                .frame(width: size.width, height: size.height)
        }
    }
}

struct EmptyStateView: View {
    let onPick: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Image("Logo").resizable().scaledToFit().frame(width: 96, height: 96)
            Text(verbatim: "Mariko")
                .font(AppFont.brand(28))
                .foregroundStyle(Theme.text)
                .padding(.top, 10)
            MText(localized("Voice subtitles, editing and music.\nSpeech is recognized right on the phone."), size: 14, color: Theme.text2)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
                .padding(.top, 8)
            PrimaryButton(label: localized("Choose a video from the gallery"), height: 50, action: onPick)
                .padding(.top, 22)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 26).fill(Theme.bg))
    }
}

/// The subtitle drawn with the export renderer at the stage size, with direct manipulation.
struct SubtitleOverlay: View {
    @ObservedObject var ed: Editor
    @ObservedObject private var clock: Clock
    let size: CGSize

    init(ed: Editor, size: CGSize) {
        _ed = ObservedObject(wrappedValue: ed)
        _clock = ObservedObject(wrappedValue: ed.clock)
        self.size = size
    }
    @Environment(\.displayScale) private var scale
    @State private var dragStart: (x: Double, y: Double)?
    @State private var pinchStart: Double?
    @State private var rotateStart: Double?

    var body: some View {
        let current = currentText()
        if let current,
           let r = SubtitleImageCache.shared.render(current.text, style: ed.style,
                                                    canvas: CGSize(width: size.width * scale, height: size.height * scale),
                                                    active: current.active) {
            Image(decorative: r.image, scale: scale)
                .rotationEffect(.degrees(r.rotation))
                .contentShape(Rectangle())
                .gesture(dragGesture.simultaneously(with: pinchGesture).simultaneously(with: rotateGesture))
                .onTapGesture {
                    ed.pause()
                    if ed.panel != .captions && ed.panel != .style { ed.panel = .captions }
                }
                .position(x: r.center.x / scale, y: r.center.y / scale)
                .frame(width: size.width, height: size.height)
        }
    }

    private func currentText() -> (text: String, active: Int)? {
        guard let r = ed.activeCue else { return nil }
        let off = ed.ownerOffset(r.owner)
        let q = ed.cue(r)
        let active = ed.style.hlMode > 0 ? q.activeWordIndex(at: ed.pos - off) : -1
        return (q.text, active)
    }

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { v in
                if dragStart == nil {
                    ed.pause()
                    dragStart = (ed.style.posXPct, ed.style.posPct)
                }
                guard let s = dragStart else { return }
                let dx = Double(v.translation.width / size.width) * 100
                let dy = Double(v.translation.height / size.height) * 100
                ed.style.posXPct = max(0, min(100, s.x + dx))
                ed.style.posPct = max(0, min(100, s.y + dy))
            }
            .onEnded { _ in dragStart = nil }
    }

    private var pinchGesture: some Gesture {
        MagnifyGesture()
            .onChanged { v in
                if pinchStart == nil { pinchStart = ed.style.sizePct }
                ed.style.sizePct = max(2, min(16, (pinchStart ?? 6) * v.magnification))
            }
            .onEnded { _ in pinchStart = nil }
    }

    private var rotateGesture: some Gesture {
        RotateGesture()
            .onChanged { v in
                if rotateStart == nil { rotateStart = ed.style.rotDeg }
                var r = (rotateStart ?? 0) + v.rotation.degrees
                if r > 180 { r -= 360 }
                if r < -180 { r += 360 }
                // Snap to straight.
                if abs(r) < 4 { r = 0 }
                ed.style.rotDeg = r.rounded()
            }
            .onEnded { _ in rotateStart = nil }
    }
}

/// The last subtitle image of the preview: redrawn only when the text, the word, the style or the size changes.
@MainActor
final class SubtitleImageCache {
    static let shared = SubtitleImageCache()
    private var text = ""
    private var active = -2
    private var style: StyleSettings?
    private var canvas: CGSize = .zero
    private var result: SubtitleRenderer.Result?

    func render(_ text: String, style: StyleSettings, canvas: CGSize, active: Int) -> SubtitleRenderer.Result? {
        if text == self.text, active == self.active, canvas == self.canvas, style == self.style, let result { return result }
        let r = SubtitleRenderer.render(text, style: style, canvas: canvas, active: active)
        self.text = text
        self.active = active
        self.style = style
        self.canvas = canvas
        result = r
        return r
    }
}
