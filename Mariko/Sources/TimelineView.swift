import SwiftUI
import UIKit

/// Timeline like in video editors: tracks move under a fixed playhead in the center.
struct TimelineView: View {
    @ObservedObject var ed: Editor
    @ObservedObject private var clock: Clock
    @ObservedObject private var film = FilmStrip.shared
    let onAddClip: () -> Void

    init(ed: Editor, onAddClip: @escaping () -> Void) {
        _ed = ObservedObject(wrappedValue: ed)
        _clock = ObservedObject(wrappedValue: ed.clock)
        self.onAddClip = onAddClip
    }

    @State private var pxPerSec: Double = 60
    @State private var pinchBase: Double?
    @State private var mode: DragMode = .none
    @State private var scrubStart: Double = 0
    @State private var trimIndex = 0
    @State private var trimOrig: Clip?
    @State private var cueOrig: (owner: CueOwner, cue: Cue, prevEnd: Double, nextStart: Double)?
    @State private var trackIndex = 0
    @State private var trackStart: Double = 0
    @State private var overlayOrig: OverlayItem?
    @State private var audioOrig: AudioTrack?
    /// Long press: the pending touch that may turn into a drag of a part or of a subtitle line.
    @State private var longPressToken = UUID()
    @State private var reorderFrom = 0
    @State private var reorderTarget = 0
    @State private var reorderX: CGFloat = 0
    @State private var cueMove: (owner: CueOwner, cue: Cue, bounds: ClosedRange<Double>)?

    private enum DragMode { case none, pending, scrub, trimLeft, trimRight, cueStart, cueEnd, moveTrack, moveOverlay, moveSticker, moveTitle, titleTrimStart, titleTrimEnd, overlayTrimStart, overlayTrimEnd,
                                  audioTrimStart, audioTrimEnd, reorderClip, moveCue }

    private static let music = Color(argb: 0xFF1F7A6B)
    private static let voice = Color(argb: 0xFFE5484D)
    private static let window = Color(argb: 0xFF7B4DFF)
    private static let stickerColor = Color(argb: 0xFFFF8A1F)
    private static let titleColor = Color(argb: 0xFF3A7BD5)

    private let rulerH: CGFloat = 22
    private var clipY: CGFloat { rulerH + 4 }
    private let clipH: CGFloat = 52
    private var subY: CGFloat { clipY + clipH + 6 }
    private let subH: CGFloat = 28
    private var overlayY: CGFloat { subY + subH + 6 }
    private let laneH: CGFloat = 24
    /// Window lanes are taller: they show frames of the window video, like the main track.
    private let overlayH: CGFloat = 40
    private var stickerY: CGFloat { overlayY + CGFloat(overlayLaneCount) * (overlayH + 3) }
    private var titleY: CGFloat { stickerY + CGFloat(stickerLaneCount) * (laneH + 3) }
    private var audioY: CGFloat { titleY + CGFloat(titleLaneCount) * (laneH + 3) }
    private var height: CGFloat {
        audioY + CGFloat(laneCount) * (laneH + 3) + 6
    }

    /// Windows spread over lanes like audio tracks.
    private var overlayLanes: [Int] {
        var ends: [Double] = []
        var out = Array(repeating: 0, count: ed.project.overlays.count)
        for i in ed.project.overlays.indices.sorted(by: { ed.project.overlays[$0].start < ed.project.overlays[$1].start }) {
            let o = ed.project.overlays[i]
            var l = 0
            while l < ends.count && ends[l] > o.start + 0.001 { l += 1 }
            if l == ends.count { ends.append(o.end) } else { ends[l] = o.end }
            out[i] = min(l, 2)
        }
        return out
    }

    private var overlayLaneCount: Int { ed.project.overlays.isEmpty ? 0 : (overlayLanes.max() ?? 0) + 1 }

    /// Stickers spread over at most three lanes.
    private var stickerLanes: [Int] {
        var ends: [Double] = []
        var out = Array(repeating: 0, count: ed.project.stickers.count)
        for i in ed.project.stickers.indices.sorted(by: { ed.project.stickers[$0].start < ed.project.stickers[$1].start }) {
            let s = ed.project.stickers[i]
            var l = 0
            while l < ends.count && ends[l] > s.start + 0.001 { l += 1 }
            if l == ends.count { ends.append(s.end) } else { ends[l] = s.end }
            out[i] = min(l, 2)
        }
        return out
    }

    private var stickerLaneCount: Int { ed.project.stickers.isEmpty ? 0 : (stickerLanes.max() ?? 0) + 1 }

    /// Text titles spread over at most three lanes of their own.
    private var titleLanes: [Int] { Self.lanes(ed.project.titles.map { (start: $0.start, end: $0.end) }) }
    private var titleLaneCount: Int { ed.project.titles.isEmpty ? 0 : (titleLanes.max() ?? 0) + 1 }

    /// Lane of each item so that items in a lane do not overlap; at most three lanes.
    static func lanes(_ items: [(start: Double, end: Double)]) -> [Int] {
        var ends: [Double] = []
        var out = Array(repeating: 0, count: items.count)
        for i in items.indices.sorted(by: { items[$0].start < items[$1].start }) {
            var l = 0
            while l < ends.count && ends[l] > items[i].start + 0.001 { l += 1 }
            if l == ends.count { ends.append(items[i].end) } else { ends[l] = items[i].end }
            out[i] = min(l, 2)
        }
        return out
    }

    private func titleRect(_ i: Int, _ w: CGFloat, lanes: [Int]) -> CGRect {
        let s = ed.project.titles[i]
        let x0 = xOf(s.start, w), x1 = xOf(min(s.end, ed.total), w)
        return CGRect(x: x0 + 1, y: titleY + CGFloat(lanes[i]) * (laneH + 3), width: max(8, x1 - x0 - 2), height: laneH)
    }

    private func stickerRect(_ i: Int, _ w: CGFloat, lanes: [Int]) -> CGRect {
        let s = ed.project.stickers[i]
        let x0 = xOf(s.start, w), x1 = xOf(min(s.end, ed.total), w)
        return CGRect(x: x0 + 1, y: stickerY + CGFloat(lanes[i]) * (laneH + 3), width: max(8, x1 - x0 - 2), height: laneH)
    }

    private func overlayRect(_ i: Int, _ w: CGFloat, lanes: [Int]) -> CGRect {
        let o = ed.project.overlays[i]
        let x0 = xOf(o.start, w), x1 = xOf(min(o.end, ed.total), w)
        return CGRect(x: x0 + 1, y: overlayY + CGFloat(lanes[i]) * (overlayH + 3), width: max(8, x1 - x0 - 2), height: overlayH)
    }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let _ = film.version
            Canvas { ctx, size in
                draw(&ctx, size: size)
            }
            .contentShape(Rectangle())
            // VoiceOver: one adjustable element; swipe up or down to move the playhead by a second.
            .accessibilityElement()
            .accessibilityLabel(localized("Timeline"))
            .accessibilityValue(localized("%@ of %@", TimeFmt.tenths(clock.t), TimeFmt.clock(ed.total)))
            .accessibilityHint(localized("Swipe up or down to move by one second."))
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: ed.seek(to: ed.pos + 1)
                case .decrement: ed.seek(to: ed.pos - 1)
                @unknown default: break
                }
            }
            .gesture(drag(width: w))
            .simultaneousGesture(
                MagnifyGesture()
                    .onChanged { v in
                        if pinchBase == nil { pinchBase = pxPerSec }
                        pxPerSec = max(12, min(500, (pinchBase ?? 60) * v.magnification))
                    }
                    .onEnded { _ in pinchBase = nil }
            )
        }
        .frame(height: height)
    }

    // MARK: - Geometry

    private func xOf(_ t: Double, _ w: CGFloat) -> CGFloat {
        w / 2 + CGFloat((t - ed.pos) * pxPerSec)
    }

    private func timeAt(_ x: CGFloat, _ w: CGFloat) -> Double {
        ed.pos + Double(x - w / 2) / pxPerSec
    }

    /// Audio tracks spread over lanes so overlapping ones do not cover each other.
    private var lanes: [Int] {
        let total = ed.total
        var ends: [Double] = []
        var out = Array(repeating: 0, count: ed.project.audios.count)
        for i in ed.project.audios.indices.sorted(by: { ed.project.audios[$0].start < ed.project.audios[$1].start }) {
            let a = ed.project.audios[i]
            var l = 0
            while l < ends.count && ends[l] > a.start + 0.001 { l += 1 }
            if l == ends.count { ends.append(a.end(total: total)) } else { ends[l] = a.end(total: total) }
            out[i] = min(l, 3)
        }
        return out
    }

    private var laneCount: Int { ed.project.audios.isEmpty ? 0 : (lanes.max() ?? 0) + 1 }

    private func trackRect(_ i: Int, _ w: CGFloat, lanes: [Int]) -> CGRect {
        let a = ed.project.audios[i]
        let x0 = xOf(a.start, w), x1 = xOf(min(a.end(total: ed.total), ed.total), w)
        let y = audioY + CGFloat(lanes[i]) * (laneH + 3)
        return CGRect(x: x0 + 1, y: y, width: max(8, x1 - x0 - 2), height: laneH)
    }

    // MARK: - Drawing

    private func draw(_ ctx: inout GraphicsContext, size: CGSize) {
        let w = size.width
        let total = ed.total
        ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Theme.bg))

        // Ruler.
        let steps: [Double] = [0.1, 0.2, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600]
        let step = steps.first { $0 * pxPerSec >= 56 } ?? 600
        let startSec = max(0, ed.pos - Double(w / 2) / pxPerSec)
        let endSec = ed.pos + Double(w / 2) / pxPerSec
        var s = (startSec / step).rounded(.down) * step
        while s <= endSec {
            if s >= 0 && s <= total + 0.0001 {
                let x = xOf(s, w)
                ctx.fill(Path(CGRect(x: x - 0.5, y: rulerH - 7, width: 1, height: 5)), with: .color(.white.opacity(0.27)))
                let label = step < 1 ? TimeFmt.tenths(s) : TimeFmt.clock(s)
                ctx.draw(Text(verbatim: label).font(AppFont.regular(11)).foregroundColor(Theme.text2),
                         at: CGPoint(x: x + 3, y: rulerH - 12), anchor: .leading)
            }
            s += step
        }

        // Video track.
        let selected = ed.panel == .video ? ed.selectedClipIndex : nil
        var off = 0.0
        var lastEnd = xOf(0, w)
        for (n, c) in ed.project.clips.enumerated() {
            let x0 = xOf(off, w), x1 = xOf(off + c.duration, w)
            off += c.duration
            lastEnd = x1
            if x1 < 0 || x0 > w { continue }
            let r = CGRect(x: x0 + 1, y: clipY, width: max(2, x1 - x0 - 2), height: clipH)
            let shape = Path(roundedRect: r, cornerRadius: 10)
            ctx.fill(shape, with: .color(Theme.surface2))
            ctx.drawLayer { layer in
                layer.clip(to: shape)
                let tw = max(20, min(120, clipH * CGFloat(c.dispW / max(1, c.dispH))))
                var x = r.minX
                if x < -tw { x += ((-tw - x) / tw).rounded(.down) * tw }
                while x < min(r.maxX, w + tw) {
                    let local = Double(x + tw / 2 - x0) / pxPerSec
                    let src = c.srcStart + max(0, min(c.duration, local)) * c.speed
                    if let img = film.frame(file: c.file, url: c.url, seconds: src) {
                        layer.draw(Image(decorative: img, scale: 1), in: CGRect(x: x, y: r.minY, width: tw, height: r.height))
                    }
                    x += tw
                }
                layer.fill(Path(r), with: .color(.black.opacity(0.33)))
                var tag = "\(n + 1)  \(TimeFmt.clock(c.duration))"
                if abs(c.speed - 1) > 0.01 { tag += "  " + SpeedFmt.label(c.speed) }
                layer.draw(Text(verbatim: tag).font(AppFont.semibold(11)).foregroundColor(.white),
                           at: CGPoint(x: max(r.minX, 0) + 6, y: r.maxY - 12), anchor: .leading)
            }
            if n == selected {
                ctx.stroke(shape, with: .color(Theme.accent), lineWidth: 2.5)
                drawHandle(&ctx, edge: r.minX, top: r.minY, bottom: r.maxY, left: true)
                drawHandle(&ctx, edge: r.maxX, top: r.minY, bottom: r.maxY, left: false)
            }
        }
        // "+" at the end of the track.
        if !ed.project.clips.isEmpty {
            let r = plusRect(lastEnd)
            ctx.fill(Path(roundedRect: r, cornerRadius: 6), with: .color(Theme.surface2))
            let cx = r.midX, cy = r.midY
            ctx.fill(Path(CGRect(x: cx - 9, y: cy - 1.5, width: 18, height: 3)), with: .color(Theme.text))
            ctx.fill(Path(CGRect(x: cx - 1.5, y: cy - 9, width: 3, height: 18)), with: .color(Theme.text))
        }

        // Subtitle track: video lines, and track lines in the voice color on the same lane.
        let active = ed.activeCue
        off = 0
        for (ci, c) in ed.project.clips.enumerated() {
            for (qi, q) in c.cues.enumerated() {
                let x0 = xOf(off + q.start, w), x1 = xOf(off + min(q.end, c.duration), w)
                if x1 < 0 || x0 > w { continue }
                let covered = ed.project.subtitleOverride(at: off + (q.start + q.end) / 2) != nil
                let isActive = active == CueRef(owner: .clip(ci), index: qi)
                let color: Color = covered ? .white.opacity(0.2) : (isActive ? Theme.accent : Theme.cue)
                cueBox(&ctx, CGRect(x: x0 + 1, y: subY, width: max(3, x1 - x0 - 2), height: subH), text: q.text, color: color)
            }
            off += c.duration
        }
        for (ai, a) in ed.project.audios.enumerated() where a.subs {
            for (qi, q) in a.cues.enumerated() {
                let x0 = xOf(a.start + q.start, w), x1 = xOf(a.start + q.end, w)
                if x1 < 0 || x0 > w { continue }
                let isActive = active == CueRef(owner: .audio(ai), index: qi)
                cueBox(&ctx, CGRect(x: x0 + 1, y: subY, width: max(3, x1 - x0 - 2), height: subH), text: q.text,
                       color: isActive ? Theme.accent : Self.voice)
            }
        }
        if ed.panel == .captions, let r = active {
            let o = ed.ownerOffset(r.owner)
            let q = ed.cue(r)
            let x0 = xOf(o + q.start, w), x1 = xOf(o + q.end, w)
            if x1 > 0 && x0 < w {
                drawHandle(&ctx, edge: x0 + 1, top: subY, bottom: subY + subH, left: true)
                drawHandle(&ctx, edge: x1 - 1, top: subY, bottom: subY + subH, left: false)
            }
        }
        if total > 0 && ed.cueCount == 0 {
            ctx.draw(Text(verbatim: localized("No subtitles — open \"Subtitles\"")).font(AppFont.regular(11)).foregroundColor(Theme.text2),
                     at: CGPoint(x: max(xOf(0, w), 0) + 8, y: subY + subH / 2), anchor: .leading)
        }

        // Windows over the video.
        let oln = overlayLanes
        for (i, o) in ed.project.overlays.enumerated() {
            let r = overlayRect(i, w, lanes: oln)
            if r.maxX < 0 || r.minX > w { continue }
            let shape = Path(roundedRect: r, cornerRadius: 6)
            ctx.fill(shape, with: .color(Self.window.opacity(0.85)))
            ctx.drawLayer { l in
                l.clip(to: shape)
                // Frames of the window video along its whole length.
                let x0 = xOf(o.start, w)
                let tw = max(20, min(90, overlayH * CGFloat(o.dispW / max(1, o.dispH))))
                var x = r.minX
                if x < -tw { x += ((-tw - x) / tw).rounded(.down) * tw }
                while x < min(r.maxX, w + tw) {
                    let local = Double(x + tw / 2 - x0) / pxPerSec
                    let src = o.srcStart + max(0, min(o.duration, local))
                    if let img = film.frame(file: o.file, url: o.url, seconds: src) {
                        l.draw(Image(decorative: img, scale: 1), in: CGRect(x: x, y: r.minY, width: tw, height: r.height))
                    }
                    x += tw
                }
                l.fill(Path(CGRect(x: r.minX, y: r.maxY - 15, width: r.width, height: 15)), with: .color(.black.opacity(0.45)))
                l.draw(Text(verbatim: localized("Window %d", i + 1) + "  " + TimeFmt.clock(o.duration)).font(AppFont.semibold(10)).foregroundColor(.white),
                       at: CGPoint(x: max(r.minX, 0) + 6, y: r.maxY - 7.5), anchor: .leading)
            }
            if ed.panel == .overlay && ed.selectedOverlay == i {
                ctx.stroke(shape, with: .color(Theme.accent), lineWidth: 2.5)
                drawHandle(&ctx, edge: r.minX, top: r.minY, bottom: r.maxY, left: true)
                drawHandle(&ctx, edge: r.maxX, top: r.minY, bottom: r.maxY, left: false)
            } else {
                ctx.stroke(shape, with: .color(Self.window), lineWidth: 1.5)
            }
        }

        // Stickers.
        let sln = stickerLanes
        for (i, s) in ed.project.stickers.enumerated() {
            let r = stickerRect(i, w, lanes: sln)
            if r.maxX < 0 || r.minX > w { continue }
            let shape = Path(roundedRect: r, cornerRadius: 6)
            ctx.fill(shape, with: .color(Self.stickerColor.opacity(0.85)))
            ctx.drawLayer { l in
                l.clip(to: shape)
                if let img = StickerStore.image(s.key, px: 64, t: 0.5) {
                    let iw = laneH * CGFloat(img.width) / CGFloat(max(1, img.height))
                    l.draw(Image(decorative: img, scale: 1), in: CGRect(x: max(r.minX, 0) + 3, y: r.minY + 1, width: iw - 2, height: laneH - 2))
                }
                if !s.keys.isEmpty {
                    for k in s.keys {
                        let kx = xOf(s.start + k.t, w)
                        l.fill(Path(ellipseIn: CGRect(x: kx - 3, y: r.midY - 3, width: 6, height: 6)), with: .color(.white))
                    }
                }
            }
            if ed.panel == .stickers && ed.selectedSticker == s.id {
                ctx.stroke(shape, with: .color(Theme.accent), lineWidth: 2.5)
            }
        }

        // Text titles.
        let tln = titleLanes
        for (i, title) in ed.project.titles.enumerated() {
            let r = titleRect(i, w, lanes: tln)
            if r.maxX < 0 || r.minX > w { continue }
            let shape = Path(roundedRect: r, cornerRadius: 6)
            ctx.fill(shape, with: .color(Self.titleColor.opacity(0.9)))
            ctx.drawLayer { l in
                l.clip(to: shape)
                l.draw(Text(verbatim: "T  " + title.text.replacingOccurrences(of: "\n", with: " "))
                        .font(AppFont.regular(11)).foregroundColor(.white),
                       at: CGPoint(x: max(r.minX, 0) + 6, y: r.midY), anchor: .leading)
            }
            if ed.panel == .titles && ed.selectedTitle == title.id {
                ctx.stroke(shape, with: .color(Theme.accent), lineWidth: 2.5)
                drawHandle(&ctx, edge: r.minX, top: r.minY, bottom: r.maxY, left: true)
                drawHandle(&ctx, edge: r.maxX, top: r.minY, bottom: r.maxY, left: false)
            }
        }

        // Audio tracks.
        let ln = lanes
        for (i, a) in ed.project.audios.enumerated() {
            let r = trackRect(i, w, lanes: ln)
            if r.maxX < 0 || r.minX > w { continue }
            let color = a.voice ? Self.voice : Self.music
            let shape = Path(roundedRect: r, cornerRadius: 6)
            ctx.fill(shape, with: .color(color.opacity(0.85)))
            // Repeats are drawn lighter.
            if a.loop {
                let x1 = xOf(a.start + a.duration, w)
                if x1 < r.maxX {
                    ctx.drawLayer { l in
                        l.clip(to: shape)
                        l.fill(Path(CGRect(x: x1, y: r.minY, width: r.maxX - x1, height: r.height)), with: .color(.black.opacity(0.3)))
                    }
                }
            }
            ctx.drawLayer { l in
                l.clip(to: shape)
                var label = (a.voice ? "🎙 " : "♪ ") + a.name
                if a.muteVideo { label += "  🔇" }
                l.draw(Text(verbatim: label).font(AppFont.semibold(11)).foregroundColor(.white),
                       at: CGPoint(x: max(r.minX, 0) + 6, y: r.midY), anchor: .leading)
            }
            if ed.panel == .sound && ed.selectedAudio == i {
                ctx.stroke(shape, with: .color(Theme.accent), lineWidth: 2.5)
                drawHandle(&ctx, edge: r.minX, top: r.minY, bottom: r.maxY, left: true)
                drawHandle(&ctx, edge: min(r.maxX, xOf(a.start + a.duration, w)), top: r.minY, bottom: r.maxY, left: false)
            }
        }

        // A part being moved: a ghost under the finger and a marker where it will go.
        if mode == .reorderClip, ed.project.clips.indices.contains(reorderTarget) {
            let target = reorderTarget
            let edgeT = target > reorderFrom ? ed.offset(of: target) + ed.project.clips[target].duration : ed.offset(of: target)
            let mx = xOf(edgeT, w)
            ctx.fill(Path(roundedRect: CGRect(x: mx - 2, y: clipY - 4, width: 4, height: clipH + 8), cornerRadius: 2), with: .color(Theme.accent))
            let ghost = CGRect(x: reorderX - 36, y: clipY - 8, width: 72, height: clipH + 4)
            ctx.fill(Path(roundedRect: ghost, cornerRadius: 10), with: .color(Theme.accent.opacity(0.85)))
            ctx.draw(Text(verbatim: "\(reorderFrom + 1)").font(AppFont.semibold(16)).foregroundColor(Theme.onAccent),
                     at: CGPoint(x: ghost.midX, y: ghost.midY))
        }

        // Playhead.
        let cx = w / 2
        ctx.fill(Path(CGRect(x: cx - 1, y: 0, width: 2, height: size.height)), with: .color(.white))
        ctx.fill(Path(ellipseIn: CGRect(x: cx - 4, y: 0, width: 8, height: 8)), with: .color(.white))
    }

    private func cueBox(_ ctx: inout GraphicsContext, _ r: CGRect, text: String, color: Color) {
        ctx.fill(Path(roundedRect: r, cornerRadius: 5), with: .color(color))
        ctx.drawLayer { layer in
            layer.clip(to: Path(r))
            layer.draw(Text(verbatim: text.replacingOccurrences(of: "\n", with: " ")).font(AppFont.regular(11)).foregroundColor(.white),
                       at: CGPoint(x: r.minX + 5, y: r.midY), anchor: .leading)
        }
    }

    /// Trim handle: an accent bar on the edge with two white strokes.
    private func drawHandle(_ ctx: inout GraphicsContext, edge: CGFloat, top: CGFloat, bottom: CGFloat, left: Bool) {
        let hw: CGFloat = 14
        let l = left ? edge - 1 : edge - hw + 1
        let r = CGRect(x: l, y: top - 3, width: hw, height: bottom - top + 6)
        ctx.fill(Path(roundedRect: r, cornerRadius: 5), with: .color(Theme.accent))
        let h = min(14, r.height * 0.4)
        for dx in [-2.0, 2.0] {
            ctx.fill(Path(roundedRect: CGRect(x: r.midX + dx - 0.75, y: r.midY - h / 2, width: 1.5, height: h), cornerRadius: 0.75),
                     with: .color(.white))
        }
    }

    private func plusRect(_ lastEnd: CGFloat) -> CGRect {
        CGRect(x: lastEnd + 6, y: clipY, width: clipH, height: clipH)
    }

    // MARK: - Gestures

    private func drag(width w: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { v in
                if mode == .none {
                    begin(at: v.startLocation, w: w)
                    if mode == .pending { scheduleLongPress(at: v.startLocation, w: w) }
                }
                let dt = Double(v.translation.width) / pxPerSec
                switch mode {
                case .pending:
                    if abs(v.translation.width) > 6 || abs(v.translation.height) > 6 {
                        longPressToken = UUID()
                        mode = .scrub
                        ed.pause()
                        scrubStart = ed.pos
                    }
                case .scrub:
                    ed.seek(to: scrubStart - dt)
                case .trimLeft, .trimRight:
                    trim(dt)
                case .cueStart, .cueEnd:
                    moveCueEdge(dt)
                case .moveTrack:
                    ed.moveTrack(trackIndex, to: trackStart + dt)
                case .moveOverlay:
                    ed.moveOverlay(trackIndex, to: trackStart + dt)
                case .audioTrimStart, .audioTrimEnd:
                    guard var a = audioOrig, ed.project.audios.indices.contains(trackIndex) else { break }
                    if mode == .audioTrimStart {
                        a.trimStart(by: dt)
                        ed.pos = min(ed.total, a.start)
                    } else {
                        a.trimEnd(by: dt)
                        ed.pos = min(ed.total, a.start + a.duration)
                    }
                    ed.project.audios[trackIndex] = a
                case .reorderClip:
                    reorderX = v.location.x
                    let t = timeAt(v.location.x, w)
                    reorderTarget = t <= 0 ? 0 : (ed.clipIndex(at: t) ?? reorderFrom)
                case .moveCue:
                    if let m = cueMove { ed.moveCue(owner: m.owner, original: m.cue, by: dt, within: m.bounds) }
                case .overlayTrimStart, .overlayTrimEnd:
                    guard var o = overlayOrig, ed.project.overlays.indices.contains(trackIndex) else { break }
                    if mode == .overlayTrimStart {
                        o.trimStart(by: dt)
                        ed.pos = o.start
                    } else {
                        o.trimEnd(by: dt, timelineLength: ed.total)
                        ed.pos = min(ed.total, o.end)
                    }
                    ed.project.overlays[trackIndex] = o
                case .moveTitle:
                    if ed.project.titles.indices.contains(trackIndex) {
                        let len = ed.project.titles[trackIndex].end - ed.project.titles[trackIndex].start
                        let ns = max(0, min(ed.total - 0.1, trackStart + dt))
                        ed.project.titles[trackIndex].start = ns
                        ed.project.titles[trackIndex].end = ns + len
                    }
                case .titleTrimStart:
                    if ed.project.titles.indices.contains(trackIndex) {
                        let ns = max(0, min(ed.project.titles[trackIndex].end - 0.2, trackStart + dt))
                        ed.project.titles[trackIndex].start = ns
                        ed.pos = ns
                    }
                case .titleTrimEnd:
                    if ed.project.titles.indices.contains(trackIndex) {
                        let ne = min(ed.total, max(ed.project.titles[trackIndex].start + 0.2, trackStart + dt))
                        ed.project.titles[trackIndex].end = ne
                        ed.pos = max(ed.project.titles[trackIndex].start, ne - 0.05)
                    }
                case .moveSticker:
                    if ed.project.stickers.indices.contains(trackIndex) {
                        let len = ed.project.stickers[trackIndex].end - ed.project.stickers[trackIndex].start
                        let ns = max(0, min(ed.total - 0.1, trackStart + dt))
                        ed.project.stickers[trackIndex].start = ns
                        ed.project.stickers[trackIndex].end = ns + len
                    }
                case .none:
                    break
                }
            }
            .onEnded { v in
                switch mode {
                case .pending: tap(at: v.location, w: w)
                case .trimLeft, .trimRight: endTrim()
                case .cueStart, .cueEnd: ed.scheduleAutosave()
                case .moveTrack, .moveOverlay: ed.clipsChanged()
                case .audioTrimStart, .audioTrimEnd: ed.clipsChanged()
                case .reorderClip: ed.moveClip(from: reorderFrom, to: reorderTarget)
                case .moveCue: ed.scheduleAutosave()
                case .overlayTrimStart, .overlayTrimEnd:
                    if let o = ed.project.overlays[safe: trackIndex] {
                        ed.pos = mode == .overlayTrimStart ? o.start + 0.001 : max(o.start, o.end - 0.15)
                    }
                    ed.clipsChanged()
                case .moveSticker, .moveTitle, .titleTrimStart, .titleTrimEnd: ed.scheduleAutosave()
                default: break
                }
                mode = .none
                trimOrig = nil
                cueOrig = nil
                overlayOrig = nil
                audioOrig = nil
                cueMove = nil
                longPressToken = UUID()
            }
    }

    private func begin(at p: CGPoint, w: CGFloat) {
        mode = .pending
        if ed.panel == .video, let i = ed.selectedClipIndex, p.y > clipY - 8, p.y < clipY + clipH + 8 {
            let x0 = xOf(ed.offset(of: i), w), x1 = xOf(ed.offset(of: i) + ed.project.clips[i].duration, w)
            if abs(p.x - x0) < 20 || abs(p.x - x1) < 20 {
                mode = abs(p.x - x0) < abs(p.x - x1) ? .trimLeft : .trimRight
                ed.pause()
                ed.pushUndo()
                trimIndex = i
                trimOrig = ed.project.clips[i]
                return
            }
        }
        if ed.panel == .captions, let r = ed.activeCue, p.y > subY - 8, p.y < subY + subH + 8 {
            let o = ed.ownerOffset(r.owner)
            let cues = ed.cues(r.owner)
            let q = cues[r.index]
            let x0 = xOf(o + q.start, w), x1 = xOf(o + q.end, w)
            if abs(p.x - x0) < 18 || abs(p.x - x1) < 18 {
                mode = abs(p.x - x0) < abs(p.x - x1) ? .cueStart : .cueEnd
                ed.pause()
                ed.pushUndo()
                let prevEnd = r.index > 0 ? cues[r.index - 1].end : 0
                let nextStart = r.index + 1 < cues.count ? cues[r.index + 1].start : ed.ownerLength(r.owner)
                cueOrig = (r.owner, q, prevEnd, nextStart)
                return
            }
        }
        if ed.panel == .titles, let i = ed.titleIndex {
            let r = titleRect(i, w, lanes: titleLanes)
            if p.y > r.minY - 6, p.y < r.maxY + 6 {
                let nearStart = abs(p.x - r.minX) < 18, nearEnd = abs(p.x - r.maxX) < 18
                if nearStart || nearEnd || r.contains(p) {
                    ed.pause()
                    ed.pushUndo()
                    trackIndex = i
                    if nearStart && (!nearEnd || abs(p.x - r.minX) <= abs(p.x - r.maxX)) {
                        mode = .titleTrimStart
                        trackStart = ed.project.titles[i].start
                    } else if nearEnd {
                        mode = .titleTrimEnd
                        trackStart = ed.project.titles[i].end
                    } else {
                        mode = .moveTitle
                        trackStart = ed.project.titles[i].start
                    }
                    return
                }
            }
        }
        if ed.panel == .stickers, let i = ed.stickerIndex,
           stickerRect(i, w, lanes: stickerLanes).insetBy(dx: 0, dy: -4).contains(p) {
            mode = .moveSticker
            ed.pause()
            ed.pushUndo()
            trackIndex = i
            trackStart = ed.project.stickers[i].start
            return
        }
        if ed.panel == .overlay, let i = ed.selectedOverlay, ed.project.overlays.indices.contains(i) {
            let r = overlayRect(i, w, lanes: overlayLanes)
            if p.y > r.minY - 8, p.y < r.maxY + 8, abs(p.x - r.minX) < 20 || abs(p.x - r.maxX) < 20 {
                mode = abs(p.x - r.minX) < abs(p.x - r.maxX) ? .overlayTrimStart : .overlayTrimEnd
                ed.pause()
                ed.pushUndo()
                trackIndex = i
                overlayOrig = ed.project.overlays[i]
                return
            }
        }
        if ed.panel == .overlay, let i = ed.selectedOverlay, ed.project.overlays.indices.contains(i),
           overlayRect(i, w, lanes: overlayLanes).insetBy(dx: 0, dy: -4).contains(p) {
            mode = .moveOverlay
            ed.pause()
            ed.pushUndo()
            trackIndex = i
            trackStart = ed.project.overlays[i].start
            return
        }
        if ed.panel == .sound, let i = ed.selectedAudio, ed.project.audios.indices.contains(i) {
            let r = trackRect(i, w, lanes: lanes)
            let right = min(r.maxX, xOf(ed.project.audios[i].start + ed.project.audios[i].duration, w))
            if p.y > r.minY - 8, p.y < r.maxY + 8, abs(p.x - r.minX) < 20 || abs(p.x - right) < 20 {
                mode = abs(p.x - r.minX) < abs(p.x - right) ? .audioTrimStart : .audioTrimEnd
                ed.pause()
                ed.pushUndo()
                trackIndex = i
                audioOrig = ed.project.audios[i]
                return
            }
        }
        if ed.panel == .sound, let i = ed.selectedAudio, ed.project.audios.indices.contains(i),
           trackRect(i, w, lanes: lanes).insetBy(dx: 0, dy: -4).contains(p) {
            mode = .moveTrack
            ed.pause()
            ed.pushUndo()
            trackIndex = i
            trackStart = ed.project.audios[i].start
        }
    }

    private func trim(_ dt: Double) {
        guard let o = trimOrig else { return }
        if mode == .trimLeft {
            let d = max(-o.srcStart / o.speed, min(o.duration - 0.3, dt))
            ed.trimClip(trimIndex, original: o, srcStart: o.srcStart + d * o.speed, duration: o.duration - d)
            ed.pos = ed.offset(of: trimIndex)
        } else {
            let maxDur = (o.srcDuration - o.srcStart) / o.speed
            let nd = max(0.3, min(maxDur, o.duration + dt))
            ed.trimClip(trimIndex, original: o, srcStart: o.srcStart, duration: nd)
            ed.pos = ed.offset(of: trimIndex) + nd
        }
    }

    private func endTrim() {
        guard ed.project.clips.indices.contains(trimIndex) else { return }
        let off = ed.offset(of: trimIndex)
        let c = ed.project.clips[trimIndex]
        ed.pos = mode == .trimLeft ? off + 0.001 : off + max(0.001, c.duration - 0.15)
        ed.clipsChanged()
    }

    private func moveCueEdge(_ dt: Double) {
        guard let o = cueOrig else { return }
        if mode == .cueStart {
            let ns = max(o.prevEnd, min(o.cue.end - 0.2, o.cue.start + dt))
            ed.setCueBounds(owner: o.owner, cueID: o.cue.id, start: ns, end: o.cue.end)
        } else {
            let ne = min(o.nextStart, max(o.cue.start + 0.2, o.cue.end + dt))
            ed.setCueBounds(owner: o.owner, cueID: o.cue.id, start: o.cue.start, end: ne)
        }
    }

    /// A finger held still for a moment over a part or a subtitle line starts dragging it.
    private func scheduleLongPress(at p: CGPoint, w: CGFloat) {
        let token = UUID()
        longPressToken = token
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(450))
            guard longPressToken == token, mode == .pending else { return }
            beginLongPress(at: p, w: w)
        }
    }

    private func beginLongPress(at p: CGPoint, w: CGFloat) {
        let t = timeAt(p.x, w)
        if p.y >= subY - 4 && p.y <= subY + subH + 4, let o = ed.cueOwner(at: t) {
            let off = ed.ownerOffset(o)
            let list = ed.cues(o)
            if let qi = list.firstIndex(where: { t >= off + $0.start && t < off + $0.end }) {
                let low = qi > 0 ? list[qi - 1].end : 0
                let high = qi + 1 < list.count ? list[qi + 1].start : ed.ownerLength(o)
                ed.pause()
                ed.pushUndo()
                cueMove = (o, list[qi], low...max(low, high))
                mode = .moveCue
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                return
            }
        }
        if p.y >= clipY - 4 && p.y <= clipY + clipH + 4, ed.project.clips.count > 1, t >= 0, t <= ed.total,
           let i = ed.clipIndex(at: t) {
            ed.pause()
            ed.pushUndo()
            reorderFrom = i
            reorderTarget = i
            reorderX = p.x
            mode = .reorderClip
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        }
    }

    private func tap(at p: CGPoint, w: CGFloat) {
        let total = ed.total
        if !ed.project.clips.isEmpty, plusRect(xOf(total, w)).insetBy(dx: -6, dy: -6).contains(p) {
            onAddClip()
            return
        }
        let t = timeAt(p.x, w)
        guard total > 0 else { return }
        ed.pause()
        // Window: select it and open "Overlay".
        if p.y >= overlayY - 2 && p.y < stickerY {
            let oln = overlayLanes
            if let i = ed.project.overlays.indices.first(where: { overlayRect($0, w, lanes: oln).insetBy(dx: 0, dy: -2).contains(p) }) {
                ed.selectedOverlay = i
                if ed.panel != .overlay { ed.panel = .overlay }
                return
            }
        }
        // Sticker: select it and open "Stickers".
        if p.y >= stickerY - 2 && p.y < titleY {
            let sln = stickerLanes
            if let i = ed.project.stickers.indices.first(where: { stickerRect($0, w, lanes: sln).insetBy(dx: 0, dy: -2).contains(p) }) {
                ed.selectedSticker = ed.project.stickers[i].id
                ed.stickerTab = 0
                if ed.panel != .stickers { ed.panel = .stickers }
                return
            }
        }
        // Text title: select it and open "Text".
        if p.y >= titleY - 2 && p.y < audioY {
            let tln = titleLanes
            if let i = ed.project.titles.indices.first(where: { titleRect($0, w, lanes: tln).insetBy(dx: 0, dy: -2).contains(p) }) {
                ed.selectedTitle = ed.project.titles[i].id
                if ed.panel != .titles { ed.panel = .titles }
                return
            }
        }
        // Audio track: select it and open "Sound".
        if p.y >= audioY - 2 {
            let ln = lanes
            if let i = ed.project.audios.indices.first(where: { trackRect($0, w, lanes: ln).insetBy(dx: 0, dy: -2).contains(p) }) {
                ed.selectedAudio = i
                if ed.panel != .sound { ed.panel = .sound }
                return
            }
        }
        if p.y >= subY - 4 && p.y <= subY + subH + 4 {
            if ed.cueCount == 0 {
                ed.panel = .captions
                return
            }
            if let o = ed.cueOwner(at: t) {
                let off = ed.ownerOffset(o)
                if let q = ed.cues(o).first(where: { t >= off + $0.start && t < off + $0.end }) {
                    ed.seek(to: off + q.start + 0.001)
                    if ed.panel != .captions { ed.panel = .captions }
                    return
                }
            }
        }
        if t >= 0 && t <= total { ed.seek(to: t) }
    }
}

enum SpeedFmt {
    static let values: [Double] = [0.25, 0.5, 0.75, 1, 1.5, 2, 3, 4]

    static func label(_ v: Double) -> String {
        let s = abs(v - v.rounded()) < 0.01 ? String(Int(v.rounded())) : String(v).replacingOccurrences(of: ".", with: ",")
        return s + "×"
    }
}
