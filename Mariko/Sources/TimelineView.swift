import SwiftUI

/// Timeline like in video editors: tracks move under a fixed playhead in the center.
struct TimelineView: View {
    @ObservedObject var ed: Editor
    @ObservedObject private var film = FilmStrip.shared
    let onAddClip: () -> Void

    @State private var pxPerSec: Double = 60
    @State private var pinchBase: Double?
    @State private var mode: DragMode = .none
    @State private var scrubStart: Double = 0
    @State private var trimIndex = 0
    @State private var trimOrig: Clip?
    @State private var cueOrig: (clip: Int, cue: Cue, prevEnd: Double, nextStart: Double)?

    private enum DragMode { case none, pending, scrub, trimLeft, trimRight, cueStart, cueEnd }

    private let rulerH: CGFloat = 22
    private var clipY: CGFloat { rulerH + 4 }
    private let clipH: CGFloat = 52
    private var subY: CGFloat { clipY + clipH + 6 }
    private let subH: CGFloat = 28
    private var height: CGFloat { subY + subH + 10 }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let _ = film.version
            Canvas { ctx, size in
                draw(&ctx, size: size)
            }
            .contentShape(Rectangle())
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
            let clipOff = off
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
            _ = clipOff
        }
        // "+" at the end of the track.
        if !ed.project.clips.isEmpty {
            let r = plusRect(lastEnd)
            ctx.fill(Path(roundedRect: r, cornerRadius: 6), with: .color(Theme.surface2))
            let cx = r.midX, cy = r.midY
            ctx.fill(Path(CGRect(x: cx - 9, y: cy - 1.5, width: 18, height: 3)), with: .color(Theme.text))
            ctx.fill(Path(CGRect(x: cx - 1.5, y: cy - 9, width: 3, height: 18)), with: .color(Theme.text))
        }

        // Subtitle track.
        let active = ed.activeCue
        off = 0
        for (ci, c) in ed.project.clips.enumerated() {
            for (qi, q) in c.cues.enumerated() {
                let x0 = xOf(off + q.start, w), x1 = xOf(off + min(q.end, c.duration), w)
                if x1 < 0 || x0 > w { continue }
                let r = CGRect(x: x0 + 1, y: subY, width: max(3, x1 - x0 - 2), height: subH)
                let isActive = active?.clip == ci && active?.cue == qi
                ctx.fill(Path(roundedRect: r, cornerRadius: 5), with: .color(isActive ? Theme.accent : Theme.cue))
                ctx.drawLayer { layer in
                    layer.clip(to: Path(r))
                    layer.draw(Text(verbatim: q.text.replacingOccurrences(of: "\n", with: " "))
                                .font(AppFont.regular(11)).foregroundColor(.white),
                               at: CGPoint(x: r.minX + 5, y: r.midY), anchor: .leading)
                }
            }
            off += c.duration
        }
        if ed.panel == .captions, let a = active {
            let o = ed.offset(of: a.clip)
            let q = ed.project.clips[a.clip].cues[a.cue]
            let x0 = xOf(o + q.start, w), x1 = xOf(o + q.end, w)
            if x1 > 0 && x0 < w {
                drawHandle(&ctx, edge: x0 + 1, top: subY, bottom: subY + subH, left: true)
                drawHandle(&ctx, edge: x1 - 1, top: subY, bottom: subY + subH, left: false)
            }
        }
        if total > 0 && ed.cueCount == 0 {
            ctx.draw(Text(verbatim: L("No subtitles — open \"Subtitles\"")).font(AppFont.regular(11)).foregroundColor(Theme.text2),
                     at: CGPoint(x: max(xOf(0, w), 0) + 8, y: subY + subH / 2), anchor: .leading)
        }

        // Playhead.
        let cx = w / 2
        ctx.fill(Path(CGRect(x: cx - 1, y: 0, width: 2, height: size.height)), with: .color(.white))
        ctx.fill(Path(ellipseIn: CGRect(x: cx - 4, y: 0, width: 8, height: 8)), with: .color(.white))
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
                if mode == .none { begin(at: v.startLocation, w: w) }
                let dt = Double(v.translation.width) / pxPerSec
                switch mode {
                case .pending:
                    if abs(v.translation.width) > 6 || abs(v.translation.height) > 6 {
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
                case .none:
                    break
                }
            }
            .onEnded { v in
                switch mode {
                case .pending: tap(at: v.location, w: w)
                case .trimLeft, .trimRight: endTrim()
                case .cueStart, .cueEnd: ed.scheduleAutosave()
                default: break
                }
                mode = .none
                trimOrig = nil
                cueOrig = nil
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
        if ed.panel == .captions, let a = ed.activeCue, p.y > subY - 8, p.y < subY + subH + 8 {
            let o = ed.offset(of: a.clip)
            let cues = ed.project.clips[a.clip].cues
            let q = cues[a.cue]
            let x0 = xOf(o + q.start, w), x1 = xOf(o + q.end, w)
            if abs(p.x - x0) < 18 || abs(p.x - x1) < 18 {
                mode = abs(p.x - x0) < abs(p.x - x1) ? .cueStart : .cueEnd
                ed.pause()
                ed.pushUndo()
                let prevEnd = a.cue > 0 ? cues[a.cue - 1].end : 0
                let nextStart = a.cue + 1 < cues.count ? cues[a.cue + 1].start : ed.project.clips[a.clip].duration
                cueOrig = (a.clip, q, prevEnd, nextStart)
            }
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
            ed.setCueBounds(clip: o.clip, cueID: o.cue.id, start: ns, end: o.cue.end)
        } else {
            let ne = min(o.nextStart, max(o.cue.start + 0.2, o.cue.end + dt))
            ed.setCueBounds(clip: o.clip, cueID: o.cue.id, start: o.cue.start, end: ne)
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
        if p.y >= subY - 4 && p.y <= subY + subH + 4 {
            if ed.cueCount == 0 {
                ed.panel = .captions
                return
            }
            var off = 0.0
            for c in ed.project.clips {
                if let q = c.cues.first(where: { t >= off + $0.start && t < off + $0.end }) {
                    ed.seek(to: off + q.start + 0.001)
                    if ed.panel != .captions { ed.panel = .captions }
                    return
                }
                off += c.duration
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
