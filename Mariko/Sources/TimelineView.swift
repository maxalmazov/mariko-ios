import SwiftUI
import UIKit

/// The lane of what an open panel is about.
enum TimelineFocus: Equatable {
    case video, subtitles, lane(TimelineLane)

    init?(panel: Panel?, layer: LayerRef? = nil) {
        switch panel {
        case .none: return nil
        case .video, .filters: self = .video
        case .layers:
            switch layer {
            case .window: self = .lane(.overlays)
            case .sticker: self = .lane(.stickers)
            case .title: self = .lane(.titles)
            case .subtitle, nil: self = .video
            }
        case .captions, .style: self = .subtitles
        case .sound: self = .lane(.audio)
        }
    }
}

/// Timeline like in video editors: tracks move under a fixed playhead in the center.
struct TimelineView: View {
    @ObservedObject var ed: Editor
    @ObservedObject private var clock: Clock
    @ObservedObject private var film = FilmStrip.shared
    @ObservedObject private var waves = WaveformStore.shared
    @ObservedObject private var beats = BeatStore.shared
    /// A panel is open on a short screen: lanes without the selected object are thin, so the video keeps its height. The user's
    /// own choice of folded lanes stays as it is.
    let foldsOtherLanes: Bool
    let onAddClip: () -> Void

    init(ed: Editor, foldsOtherLanes: Bool = false, onAddClip: @escaping () -> Void) {
        self.foldsOtherLanes = foldsOtherLanes
        _ed = ObservedObject(wrappedValue: ed)
        _clock = ObservedObject(wrappedValue: ed.clock)
        self.onAddClip = onAddClip
    }

    private var pxPerSec: Double { ed.timelineScale }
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
    /// Edges the dragged item sticks to, and the edge it sticks to now.
    @State private var snapper: Snapper?
    @State private var snapGuide: Double?
    /// The time of the dragged edge, shown over the timeline while dragging.
    @State private var dragTime: Double?

    private enum DragMode { case none, pending, scrub, trimLeft, trimRight, cueStart, cueEnd, moveTrack, moveOverlay, moveSticker, moveTitle, titleTrimStart, titleTrimEnd, overlayTrimStart, overlayTrimEnd,
                                  audioTrimStart, audioTrimEnd, reorderClip, moveCue }

    private let rulerH: CGFloat = 22
    /// Heights of the main track, the subtitle lane, other lanes and window lanes for the workspace size.
    private var metrics: (clip: CGFloat, sub: CGFloat, lane: CGFloat, window: CGFloat) {
        if let focus {
            // Everything but the lane of the selected object is a thin row.
            return (focus == .video ? 36 : foldH, focus == .subtitles ? 28 : foldH, 24, 34)
        }
        switch ed.prefs.workspace {
        case .compact: return (40, 24, 20, 30)
        case .normal: return (52, 28, 24, 40)
        case .expanded: return (68, 32, 36, 54)
        }
    }
    private var clipY: CGFloat { rulerH + (focus == nil ? 4 : 2) }
    private var clipH: CGFloat { metrics.clip }
    /// The thin speech strip under the main track.
    private var speechY: CGFloat { clipY + clipH + 2 }
    private var subY: CGFloat { clipY + clipH + (focus == nil ? 8 : 3) }
    /// Without subtitles the lane is only an offer to make them; while something else is edited it gives its room to the panel.
    private var hasSubtitleLane: Bool { ed.cueCount > 0 || ed.panel == nil || ed.panel == .captions || ed.panel == .style }
    private var subH: CGFloat { hasSubtitleLane ? metrics.sub : 0 }
    private var overlayY: CGFloat { hasSubtitleLane ? subY + subH + (focus == nil ? 6 : 3) : subY }
    private var laneH: CGFloat { metrics.lane }
    /// Window lanes are taller: they show frames of the window video, like the main track.
    private var overlayH: CGFloat { metrics.window }
    /// Height of a folded lane: items show as thin colored bars.
    private var foldH: CGFloat { focus == nil ? 9 : 5 }

    /// The only lane at full height while a panel is open on a short screen; nil: all of them, as the user has set.
    private var focus: TimelineFocus? { foldsOtherLanes ? TimelineFocus(panel: ed.panel, layer: ed.openLayer) : nil }

    /// A folded lane group shows all its items in one thin row. The compact workspace folds all of them.
    private func folded(_ lane: TimelineLane) -> Bool {
        if let focus { return focus != .lane(lane) }
        return ed.prefs.workspace == .compact || ed.prefs.collapsedLanes.contains(lane)
    }

    private func rowH(_ lane: TimelineLane) -> CGFloat {
        folded(lane) ? foldH : (lane == .overlays ? overlayH : laneH)
    }

    private func rows(_ lane: TimelineLane, _ count: Int) -> CGFloat {
        CGFloat(folded(lane) ? min(1, count) : count)
    }

    private var stickerY: CGFloat { overlayY + rows(.overlays, overlayLaneCount) * (rowH(.overlays) + 3) }
    private var titleY: CGFloat { stickerY + rows(.stickers, stickerLaneCount) * (rowH(.stickers) + 3) }
    private var audioY: CGFloat { titleY + rows(.titles, titleLaneCount) * (rowH(.titles) + 3) }
    private var height: CGFloat {
        audioY + (musicPlaceholder ? laneH + 3 : rows(.audio, laneCount) * (rowH(.audio) + 3)) + 6
    }

    /// With video but no music or voice yet, an empty dashed lane invites adding them, unless something else is being edited.
    private var musicPlaceholder: Bool { ed.project.audios.isEmpty && !ed.project.clips.isEmpty && (ed.panel == nil || ed.panel == .sound) }

    /// An empty lane: dashed outline and a hint, the same look for every kind of lane.
    private func drawEmptyLane(_ ctx: inout GraphicsContext, y: CGFloat, height: CGFloat, w: CGFloat, text: String, color: Color) {
        let r = CGRect(x: 8, y: y, width: w - 16, height: height)
        ctx.stroke(Path(roundedRect: r, cornerRadius: 6), with: .color(color.opacity(0.55)), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
        ctx.draw(Text(verbatim: text).font(AppFont.regular(TextSize.caption)).foregroundColor(Theme.text2),
                 // Right of the playhead: its line would cross the words.
                 at: CGPoint(x: r.midX + 10, y: r.midY), anchor: .leading)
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

    /// What the timeline holds, for VoiceOver.
    private var laneSummary: String {
        let photos = ed.project.clips.filter(\.isPhoto).count
        var parts = [localized("Parts: %d", ed.project.clips.count - photos)]
        if photos > 0 { parts.append(localized("photos: %d", photos)) }
        parts.append(localized("subtitles: %d", ed.cueCount))
        if !ed.project.overlays.isEmpty { parts.append(localized("overlays: %d", ed.project.overlays.count)) }
        if !ed.project.stickers.isEmpty { parts.append(localized("stickers: %d", ed.project.stickers.count)) }
        if !ed.project.titles.isEmpty { parts.append(localized("texts: %d", ed.project.titles.count)) }
        parts.append(localized("sound tracks: %d", ed.project.audios.count))
        return parts.joined(separator: ", ")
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
        let lane = folded(.titles) ? 0 : lanes[i]
        return CGRect(x: x0 + 1, y: titleY + CGFloat(lane) * (rowH(.titles) + 3), width: max(8, x1 - x0 - 2), height: rowH(.titles))
    }

    private func stickerRect(_ i: Int, _ w: CGFloat, lanes: [Int]) -> CGRect {
        let s = ed.project.stickers[i]
        let x0 = xOf(s.start, w), x1 = xOf(min(s.end, ed.total), w)
        let lane = folded(.stickers) ? 0 : lanes[i]
        return CGRect(x: x0 + 1, y: stickerY + CGFloat(lane) * (rowH(.stickers) + 3), width: max(8, x1 - x0 - 2), height: rowH(.stickers))
    }

    private func overlayRect(_ i: Int, _ w: CGFloat, lanes: [Int]) -> CGRect {
        let o = ed.project.overlays[i]
        let x0 = xOf(o.start, w), x1 = xOf(min(o.end, ed.total), w)
        let lane = folded(.overlays) ? 0 : lanes[i]
        return CGRect(x: x0 + 1, y: overlayY + CGFloat(lane) * (rowH(.overlays) + 3), width: max(8, x1 - x0 - 2), height: rowH(.overlays))
    }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let _ = film.version
            let _ = waves.version
            let _ = beats.version
            Canvas { ctx, size in
                draw(&ctx, size: size)
            }
            .contentShape(Rectangle())
            // VoiceOver: one adjustable element; swipe up or down to move the playhead by a second.
            .accessibilityElement()
            .accessibilityLabel(localized("Timeline"))
            .accessibilityValue(localized("%@ of %@", TimeFmt.tenths(clock.t), TimeFmt.clock(ed.total)) + ". " + laneSummary)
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
                        ed.timelineScale = max(12, min(500, (pinchBase ?? 60) * v.magnification))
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
        let x0 = xOf(a.start, w), x1 = xOf(a.end(total: ed.total), w)
        let lane = folded(.audio) ? 0 : lanes[i]
        let y = audioY + CGFloat(lane) * (rowH(.audio) + 3)
        return CGRect(x: x0 + 1, y: y, width: max(8, x1 - x0 - 2), height: rowH(.audio))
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
            if s >= 0 && s <= ed.timelineEnd + 0.0001 {
                let x = xOf(s, w)
                ctx.fill(Path(CGRect(x: x - 0.5, y: rulerH - 7, width: 1, height: 5)), with: .color(.white.opacity(0.27)))
                let label = step < 1 ? TimeFmt.tenths(s) : TimeFmt.clock(s)
                ctx.draw(Text(verbatim: label).font(AppFont.regular(TextSize.caption)).foregroundColor(Theme.text2),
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
            let map = c.timeMap
            ctx.drawLayer { layer in
                layer.clip(to: shape)
                let tw = max(20, min(120, clipH * CGFloat(c.dispW / max(1, c.dispH))))
                var x = r.minX
                if x < -tw { x += ((-tw - x) / tw).rounded(.down) * tw }
                while x < min(r.maxX, w + tw) {
                    let local = Double(x + tw / 2 - x0) / pxPerSec
                    let src = map.source(local: local)
                    if let img = film.frame(file: c.file, url: c.url, seconds: src) {
                        layer.draw(Image(decorative: img, scale: 1), in: CGRect(x: x, y: r.minY, width: tw, height: r.height))
                    }
                    x += tw
                }
                layer.fill(Path(r), with: .color(.black.opacity(0.33)))
                if clipH > 30, ed.prefs.layers.waveforms, c.hasAudio, !c.isPhoto,
                   let wave = waves.data(file: c.file, url: c.url) {
                    let gain = min(1.6, ed.project.origVolPct / 100)
                    let band = CGRect(x: r.minX, y: r.maxY - r.height * 0.55, width: r.width, height: r.height * 0.55 - 14)
                    drawWave(&layer, wave, in: band, visible: max(0, r.minX)...min(w, r.maxX), gain: gain,
                             color: .white.opacity(gain > 0 ? 0.6 : 0.2)) { x in
                        map.source(local: Double(x - x0) / pxPerSec)
                    }
                }
                if clipH > 30 { for point in c.visibleZoomKeys {
                    // Zoom points: diamonds along the top; a hollow one was set by auto zoom.
                    let px = x0 + CGFloat(point.local * pxPerSec)
                    guard px > -10, px < w + 10 else { continue }
                    let side: CGFloat = 5
                    let diamond = Path { p in
                        p.move(to: CGPoint(x: px, y: r.minY + 9 - side))
                        p.addLine(to: CGPoint(x: px + side, y: r.minY + 9))
                        p.addLine(to: CGPoint(x: px, y: r.minY + 9 + side))
                        p.addLine(to: CGPoint(x: px - side, y: r.minY + 9))
                        p.closeSubpath()
                    }
                    layer.fill(diamond, with: .color(point.key.isAutomatic ? .black.opacity(0.6) : Theme.accent))
                    layer.stroke(diamond, with: .color(point.key.isAutomatic ? Theme.accent : .white), lineWidth: 1.5)
                } }
                if clipH > 30, !c.volumeKeys.isEmpty {
                    // Volume line of the points, over the lower half where the sound is drawn.
                    let band = CGRect(x: r.minX, y: r.maxY - r.height * 0.55, width: r.width, height: r.height * 0.55 - 14)
                    func level(_ gain: Double) -> CGFloat { band.maxY - CGFloat(gain) * band.height }
                    var line = Path()
                    var lx = max(r.minX, 0)
                    var first = true
                    while lx <= min(r.maxX, w) {
                        let g = AudioEnvelope.keyGain(c.volumeKeys, at: map.source(local: Double(lx - x0) / pxPerSec))
                        let p = CGPoint(x: lx, y: level(g))
                        if first { line.move(to: p) } else { line.addLine(to: p) }
                        first = false
                        lx += 4
                    }
                    layer.stroke(line, with: .color(Theme.filler), lineWidth: 1.5)
                    for k in c.visibleVolumeKeys {
                        let kx = x0 + CGFloat(k.t * pxPerSec)
                        layer.fill(Path(ellipseIn: CGRect(x: kx - 3.5, y: level(k.pct / 100) - 3.5, width: 7, height: 7)), with: .color(Theme.filler))
                    }
                }
                var tag = (c.isPhoto ? "\(n + 1) · " + localized("photo") : "\(n + 1)") + "  \(TimeFmt.clock(c.duration))"
                if c.speedCurve.count >= 2 { tag += "  ∿" } else if abs(c.speed - 1) > 0.01 { tag += "  " + SpeedFmt.label(c.speed) }
                if clipH > 20 { layer.draw(Text(verbatim: tag).font(AppFont.semibold(TextSize.caption)).foregroundColor(.white),
                           at: CGPoint(x: max(r.minX, 0) + 6, y: r.maxY - 12), anchor: .leading) }
            }
            if c.isPhoto && clipH > 20 {
                // Photos: a light inner frame tells them from video at a glance.
                ctx.stroke(Path(roundedRect: r.insetBy(dx: 2, dy: 2), cornerRadius: 8), with: .color(.white.opacity(0.35)),
                           style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            }
            if n == selected {
                ctx.stroke(shape, with: .color(Theme.accent.opacity(0.35)), lineWidth: 7)
                ctx.stroke(shape, with: .color(Theme.accent), lineWidth: 2.5)
                drawHandle(&ctx, edge: r.minX, top: r.minY, bottom: r.maxY, left: true)
                drawHandle(&ctx, edge: r.maxX, top: r.minY, bottom: r.maxY, left: false)
            }
        }
        drawSpeechMarks(&ctx, w: w)

        // "+" at the end of the track.
        if !ed.project.clips.isEmpty {
            let r = plusRect(lastEnd)
            ctx.fill(Path(roundedRect: r, cornerRadius: 6), with: .color(Theme.surface2))
            let cx = r.midX, cy = r.midY
            if clipH > 20 { ctx.fill(Path(CGRect(x: cx - 9, y: cy - 1.5, width: 18, height: 3)), with: .color(Theme.text))
            ctx.fill(Path(CGRect(x: cx - 1.5, y: cy - 9, width: 3, height: 18)), with: .color(Theme.text)) }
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
                let color: Color = covered ? .white.opacity(0.2) : Theme.cue
                cueBox(&ctx, CGRect(x: x0 + 1, y: subY, width: max(3, x1 - x0 - 2), height: subH), text: q.text, color: color, isSelected: isActive)
            }
            off += c.duration
        }
        for (ai, a) in ed.project.audios.enumerated() where a.subs {
            for (qi, q) in a.cues.enumerated() {
                let x0 = xOf(a.start + q.start, w), x1 = xOf(a.start + q.end, w)
                if x1 < 0 || x0 > w { continue }
                let isActive = active == CueRef(owner: .audio(ai), index: qi)
                cueBox(&ctx, CGRect(x: x0 + 1, y: subY, width: max(3, x1 - x0 - 2), height: subH), text: q.text,
                       color: Theme.voice, isSelected: isActive)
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

        // Windows over the video.
        let oln = overlayLanes
        for (i, o) in ed.project.overlays.enumerated() {
            let r = overlayRect(i, w, lanes: oln)
            if r.maxX < 0 || r.minX > w { continue }
            let shape = Path(roundedRect: r, cornerRadius: 6)
            ctx.fill(shape, with: .color(Theme.overlay.opacity(0.85)))
            if !folded(.overlays) { ctx.drawLayer { l in
                l.clip(to: shape)
                // Frames of the window video along its whole length.
                let x0 = xOf(o.start, w)
                let tw = max(20, min(90, overlayH * CGFloat(o.dispW / max(1, o.dispH))))
                var x = r.minX
                if x < -tw { x += ((-tw - x) / tw).rounded(.down) * tw }
                while x < min(r.maxX, w + tw) {
                    let local = Double(x + tw / 2 - x0) / pxPerSec
                    let src = o.isPhoto ? 0 : o.srcStart + max(0, min(o.duration, local)) * o.speed
                    if let img = film.frame(file: o.file, url: o.url, seconds: src) {
                        l.draw(Image(decorative: img, scale: 1), in: CGRect(x: x, y: r.minY, width: tw, height: r.height))
                    }
                    x += tw
                }
                l.fill(Path(CGRect(x: r.minX, y: r.maxY - 15, width: r.width, height: 15)), with: .color(.black.opacity(0.45)))
                l.draw(Text(verbatim: ed.windowName(i) + "  " + TimeFmt.clock(o.duration)).font(AppFont.semibold(TextSize.caption)).foregroundColor(.white),
                       at: CGPoint(x: max(r.minX, 0) + 6, y: r.maxY - 7.5), anchor: .leading)
            } }
            if ed.isOpen(.window(i)) {
                ctx.stroke(shape, with: .color(Theme.accent), lineWidth: 2.5)
                drawHandle(&ctx, edge: r.minX, top: r.minY, bottom: r.maxY, left: true)
                drawHandle(&ctx, edge: r.maxX, top: r.minY, bottom: r.maxY, left: false)
            } else {
                ctx.stroke(shape, with: .color(Theme.overlay), lineWidth: 1.5)
            }
        }

        // Stickers.
        let sln = stickerLanes
        for (i, s) in ed.project.stickers.enumerated() {
            let r = stickerRect(i, w, lanes: sln)
            if r.maxX < 0 || r.minX > w { continue }
            let shape = Path(roundedRect: r, cornerRadius: 6)
            ctx.fill(shape, with: .color(Theme.sticker.opacity(0.85)))
            if !folded(.stickers) { ctx.drawLayer { l in
                l.clip(to: shape)
                if let img = StickerStore.image(s.key, px: 64, t: 0.5) {
                    let iw = r.height * CGFloat(img.width) / CGFloat(max(1, img.height))
                    l.draw(Image(decorative: img, scale: 1), in: CGRect(x: max(r.minX, 0) + 3, y: r.minY + 1, width: iw - 2, height: r.height - 2))
                }
                if !s.keys.isEmpty {
                    for k in s.keys {
                        let kx = xOf(s.start + k.t, w)
                        l.fill(Path(ellipseIn: CGRect(x: kx - 3, y: r.midY - 3, width: 6, height: 6)), with: .color(.white))
                    }
                }
            } }
            if ed.isOpen(.sticker(s.id)) {
                ctx.stroke(shape, with: .color(Theme.accent), lineWidth: 2.5)
            }
        }

        // Text titles.
        let tln = titleLanes
        for (i, title) in ed.project.titles.enumerated() {
            let r = titleRect(i, w, lanes: tln)
            if r.maxX < 0 || r.minX > w { continue }
            let shape = Path(roundedRect: r, cornerRadius: 6)
            ctx.fill(shape, with: .color(Theme.title.opacity(0.9)))
            if !folded(.titles) { ctx.drawLayer { l in
                l.clip(to: shape)
                l.draw(Text(verbatim: "T  " + title.text.replacingOccurrences(of: "\n", with: " "))
                        .font(AppFont.regular(TextSize.caption)).foregroundColor(.white),
                       at: CGPoint(x: max(r.minX, 0) + 6, y: r.midY), anchor: .leading)
                for k in title.keys {
                    let kx = xOf(title.start + k.t, w)
                    l.fill(Path(ellipseIn: CGRect(x: kx - 3, y: r.midY - 3, width: 6, height: 6)), with: .color(.white))
                }
            } }
            if ed.isOpen(.title(title.id)) {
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
            let color = a.voice ? Theme.voice : Theme.music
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
            if !folded(.audio) { ctx.drawLayer { l in
                l.clip(to: shape)
                if ed.prefs.layers.beats, !a.voice, let b = beats.beats(file: a.file, url: a.url) {
                    var ticks = Path()
                    for t in a.timelineBeats(b, total: ed.total) {
                        let bx = xOf(t, w)
                        if bx >= r.minX - 1 && bx <= r.maxX + 1 { ticks.addRect(CGRect(x: bx - 0.75, y: r.minY, width: 1.5, height: 6)) }
                    }
                    l.fill(ticks, with: .color(Theme.filler.opacity(0.9)))
                }
                if ed.prefs.layers.waveforms, let wave = waves.data(file: a.file, url: a.url) {
                    let gain = min(1.6, a.volPct / 100)
                    let x0 = xOf(a.start, w)
                    drawWave(&l, wave, in: r.insetBy(dx: 0, dy: 2), visible: max(0, r.minX)...min(w, r.maxX), gain: gain,
                             color: .white.opacity(0.35)) { x in
                        var local = max(0, Double(x - x0) / pxPerSec)
                        if a.loop, a.duration > 0.05 { local = local.truncatingRemainder(dividingBy: a.duration) }
                        return a.srcStart + local
                    }
                }
                if !a.volumeKeys.isEmpty || a.fadeIn > 0.01 || a.fadeOut > 0.01 {
                    // Volume line: keys and fades.
                    // Fades end with the video, as they are heard.
                    let end = a.start < ed.total ? min(a.end(total: ed.total), ed.total) : a.end(total: ed.total)
                    var line = Path()
                    var x = max(r.minX, 0)
                    var first = true
                    while x <= min(r.maxX, w) {
                        let local = timeAt(x, w) - a.start
                        let g = AudioEnvelope.keyGain(a.volumeKeys, at: local)
                            * AudioEnvelope.fadeGain(at: local, length: end - a.start, fadeIn: a.fadeIn, fadeOut: a.fadeOut)
                        let y = r.maxY - 2 - CGFloat(g) * (r.height - 4)
                        if first { line.move(to: CGPoint(x: x, y: y)); first = false } else { line.addLine(to: CGPoint(x: x, y: y)) }
                        x += 4
                    }
                    l.stroke(line, with: .color(.white.opacity(0.9)), lineWidth: 1.5)
                    for k in a.volumeKeys {
                        let kx = xOf(a.start + k.t, w)
                        let ky = r.maxY - 2 - CGFloat(k.pct / 100) * (r.height - 4)
                        l.fill(Path(ellipseIn: CGRect(x: kx - 3.5, y: ky - 3.5, width: 7, height: 7)), with: .color(.white))
                    }
                }
                var label = (a.voice ? "🎙 " : "♪ ") + a.name
                if a.muteVideo { label += "  🔇" }
                if a.duck { label += "  ↘" }
                l.draw(Text(verbatim: label).font(AppFont.semibold(TextSize.caption)).foregroundColor(.white),
                       at: CGPoint(x: max(r.minX, 0) + 6, y: r.midY), anchor: .leading)
            } }
            if ed.panel == .sound && ed.selectedAudio == i {
                ctx.stroke(shape, with: .color(Theme.accent), lineWidth: 2.5)
                drawHandle(&ctx, edge: r.minX, top: r.minY, bottom: r.maxY, left: true)
                drawHandle(&ctx, edge: min(r.maxX, xOf(a.start + a.duration, w)), top: r.minY, bottom: r.maxY, left: false)
            }
        }

        if ed.timelineEnd > total + 0.05 { drawRest(&ctx, from: xOf(total, w), w: w, height: size.height) }

        // A part being moved: a ghost under the finger and a marker where it will go.
        if mode == .reorderClip, ed.project.clips.indices.contains(reorderTarget) {
            let target = reorderTarget
            let edgeT = target > reorderFrom ? ed.offset(of: target) + ed.project.clips[target].duration : ed.offset(of: target)
            let mx = xOf(edgeT, w)
            ctx.fill(Path(roundedRect: CGRect(x: mx - 2, y: clipY - 4, width: 4, height: clipH + 8), cornerRadius: 2), with: .color(Theme.accent))
            let ghost = CGRect(x: reorderX - 36, y: clipY - 8, width: 72, height: clipH + 4)
            ctx.fill(Path(roundedRect: ghost, cornerRadius: 10), with: .color(Theme.accent.opacity(0.85)))
            ctx.draw(Text(verbatim: "\(reorderFrom + 1)").font(AppFont.semibold(TextSize.panelTitle)).foregroundColor(Theme.onAccent),
                     at: CGPoint(x: ghost.midX, y: ghost.midY))
        }

        // Snap guide and the time of the dragged edge.
        if let g = snapGuide {
            let gx = xOf(g, w)
            var line = Path()
            line.move(to: CGPoint(x: gx, y: rulerH))
            line.addLine(to: CGPoint(x: gx, y: size.height))
            ctx.stroke(line, with: .color(Theme.filler), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
        }
        if let t = dragTime {
            let label = Text(verbatim: TimeFmt.precise(t)).font(AppFont.semibold(TextSize.caption)).foregroundColor(Theme.onAccent)
            let box = CGRect(x: w / 2 + 8, y: 2, width: 64, height: 18)
            ctx.fill(Path(roundedRect: box, cornerRadius: 9), with: .color(snapGuide != nil ? Theme.filler : Theme.accent))
            ctx.draw(label, at: CGPoint(x: box.midX, y: box.midY))
        }

        if !ed.project.clips.isEmpty && ed.cueCount == 0 && hasSubtitleLane && (focus == nil || focus == .subtitles) {
            drawEmptyLane(&ctx, y: subY, height: subH, w: w, text: localized("No subtitles · create"), color: Theme.cue)
        }
        if musicPlaceholder {
            drawEmptyLane(&ctx, y: audioY, height: laneH, w: w, text: localized("No sound · add"), color: Theme.music)
        }

        // Lane colors on the left edge: which kind of lane is which, without reading labels.
        var strips: [(CGFloat, CGFloat, Color)] = [(clipY, clipH, Theme.text2), (subY, subH, Theme.cue)]
        if !ed.project.overlays.isEmpty { strips.append((overlayY, stickerY - overlayY - 3, Theme.overlay)) }
        if !ed.project.stickers.isEmpty { strips.append((stickerY, titleY - stickerY - 3, Theme.sticker)) }
        if !ed.project.titles.isEmpty { strips.append((titleY, audioY - titleY - 3, Theme.title)) }
        if !ed.project.audios.isEmpty { strips.append((audioY, height - audioY - 9, Theme.music)) }
        for s in strips where s.1 > 2 {
            ctx.fill(Path(roundedRect: CGRect(x: 0, y: s.0, width: 3, height: s.1), cornerRadius: 1.5), with: .color(s.2))
        }

        // Playhead: a white line with a dark edge, readable over light and dark frames.
        let cx = w / 2
        ctx.fill(Path(CGRect(x: cx - 2, y: 0, width: 4, height: size.height)), with: .color(.black.opacity(0.35)))
        ctx.fill(Path(CGRect(x: cx - 1, y: 0, width: 2, height: size.height)), with: .color(.white))
        var knob = Path()
        knob.move(to: CGPoint(x: cx - 6, y: 0))
        knob.addLine(to: CGPoint(x: cx + 6, y: 0))
        knob.addLine(to: CGPoint(x: cx + 6, y: 6))
        knob.addLine(to: CGPoint(x: cx, y: 12))
        knob.addLine(to: CGPoint(x: cx - 6, y: 6))
        knob.closeSubpath()
        ctx.fill(knob, with: .color(.white))
    }

    /// Mirrored bars of a waveform across `rect`, for the visible x range; `sourceTime` maps x to file seconds.
    private func drawWave(_ ctx: inout GraphicsContext, _ wave: WaveformData, in rect: CGRect, visible: ClosedRange<CGFloat>,
                          gain: Double, color: Color, sourceTime: (CGFloat) -> Double) {
        let step: CGFloat = 3
        let lo = max(rect.minX, visible.lowerBound), hi = min(rect.maxX, visible.upperBound)
        guard hi > lo, rect.height > 2 else { return }
        var path = Path()
        let mid = rect.midY, half = rect.height / 2
        var x = lo
        while x < hi {
            let t0 = sourceTime(x), t1 = sourceTime(min(hi, x + step))
            if t1 > t0, let p = wave.peaks(from: t0, to: t1, count: 1).first {
                let a = CGFloat(min(1, Double(p) * gain)) * half
                if a > 0.4 { path.addRect(CGRect(x: x, y: mid - a, width: step - 1, height: a * 2)) }
            }
            x += step
        }
        ctx.fill(path, with: .color(color))
    }

    /// Speech, pauses and filler words (optional, see the timeline view menu).
    private func drawSpeechMarks(_ ctx: inout GraphicsContext, w: CGFloat) {
        let layers = ed.prefs.layers
        guard layers.speech || layers.pauses || layers.fillers, ed.cueCount > 0 else { return }
        let marks = ed.speechMarks()
        func visible(_ r: ClosedRange<Double>) -> CGRect? {
            let x0 = xOf(r.lowerBound, w), x1 = xOf(r.upperBound, w)
            return x1 < 0 || x0 > w ? nil : CGRect(x: x0, y: 0, width: max(1, x1 - x0), height: 0)
        }
        if layers.speech {
            var p = Path()
            for s in marks.speech {
                if let r = visible(s) { p.addRoundedRect(in: CGRect(x: r.minX, y: speechY, width: r.width, height: 4), cornerSize: CGSize(width: 2, height: 2)) }
            }
            ctx.fill(p, with: .color(Theme.speech))
        }
        if layers.pauses {
            for s in marks.pauses {
                guard let r = visible(s) else { continue }
                ctx.fill(Path(CGRect(x: r.minX, y: clipY, width: r.width, height: clipH)), with: .color(Theme.pause.opacity(0.22)))
                ctx.fill(Path(roundedRect: CGRect(x: r.minX, y: speechY, width: r.width, height: 4), cornerRadius: 2), with: .color(Theme.pause))
            }
        }
        if layers.fillers {
            for f in marks.fillers {
                guard let r = visible(f.time) else { continue }
                var tri = Path()
                tri.move(to: CGPoint(x: r.midX - 5, y: subY - 1))
                tri.addLine(to: CGPoint(x: r.midX + 5, y: subY - 1))
                tri.addLine(to: CGPoint(x: r.midX, y: subY + 6))
                tri.closeSubpath()
                ctx.fill(tri, with: .color(Theme.filler))
                ctx.fill(Path(CGRect(x: r.minX, y: subY + subH - 3, width: r.width, height: 3)), with: .color(Theme.filler))
            }
        }
    }

    /// What lies after the end of the video is dimmed: it is here to be cut and moved, and is not in the result.
    private func drawRest(_ ctx: inout GraphicsContext, from x: CGFloat, w: CGFloat, height: CGFloat) {
        guard x < w else { return }
        let left = max(0, x)
        ctx.fill(Path(CGRect(x: left, y: audioY - 2, width: w - left, height: height - audioY)), with: .color(Theme.bg.opacity(0.55)))
        ctx.fill(Path(CGRect(x: x - 0.75, y: rulerH, width: 1.5, height: height - rulerH)), with: .color(Theme.text2))
        guard clipH > 20 else { return }
        ctx.draw(Text(verbatim: localized("Not in the video")).font(AppFont.regular(TextSize.caption)).foregroundColor(Theme.text2),
                 at: CGPoint(x: max(x + clipH + 16, 8), y: clipY + clipH / 2), anchor: .leading)
    }

    private func cueBox(_ ctx: inout GraphicsContext, _ r: CGRect, text: String, color: Color, isSelected: Bool = false) {
        ctx.fill(Path(roundedRect: r, cornerRadius: 5), with: .color(color))
        if isSelected { ctx.stroke(Path(roundedRect: r, cornerRadius: 5), with: .color(Theme.accent), lineWidth: 2.5) }
        guard r.height > 14 else { return }
        ctx.drawLayer { layer in
            layer.clip(to: Path(r))
            layer.draw(Text(verbatim: text.replacingOccurrences(of: "\n", with: " ")).font(AppFont.regular(TextSize.caption)).foregroundColor(.white),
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
                var dt = Double(v.translation.width) / pxPerSec
                if snapper == nil, ed.prefs.snapping, let subject = snapSubject {
                    // During moves the timeline stays put, so the playhead is a target too.
                    snapper = ed.snapTargets(excluding: subject, playhead: isMove)
                }
                let tol = 10 / pxPerSec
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
                    guard ed.project.audios.indices.contains(trackIndex) else { break }
                    let s = snappedStart(trackStart + dt, length: ed.project.audios[trackIndex].duration, tol)
                    ed.moveTrack(trackIndex, to: s)
                case .moveOverlay:
                    guard ed.project.overlays.indices.contains(trackIndex) else { break }
                    let s = snappedStart(trackStart + dt, length: ed.project.overlays[trackIndex].duration, tol)
                    ed.moveOverlay(trackIndex, to: s)
                case .audioTrimStart, .audioTrimEnd:
                    guard var a = audioOrig, ed.project.audios.indices.contains(trackIndex) else { break }
                    let edge = mode == .audioTrimStart ? a.start : a.start + a.duration
                    dt = snappedEdge(edge + dt, tol) - edge
                    if mode == .audioTrimStart {
                        a.trimStart(by: dt)
                        ed.pos = min(ed.timelineEnd, a.start)
                    } else {
                        // The user says where it ends: repeating would take it to the end of the video again.
                        a.loop = false
                        a.trimEnd(by: dt)
                        ed.pos = min(ed.timelineEnd, a.start + a.duration)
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
                    let edge = mode == .overlayTrimStart ? o.start : o.end
                    dt = snappedEdge(edge + dt, tol) - edge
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
                        let ns = max(0, min(ed.total - 0.1, snappedStart(trackStart + dt, length: len, tol)))
                        ed.project.titles[trackIndex].start = ns
                        ed.project.titles[trackIndex].end = ns + len
                    }
                case .titleTrimStart:
                    if ed.project.titles.indices.contains(trackIndex) {
                        let ns = max(0, min(ed.project.titles[trackIndex].end - 0.2, snappedEdge(trackStart + dt, tol)))
                        ed.project.titles[trackIndex].moveStart(to: ns)
                        ed.pos = ns
                    }
                case .titleTrimEnd:
                    if ed.project.titles.indices.contains(trackIndex) {
                        let ne = min(ed.total, max(ed.project.titles[trackIndex].start + 0.2, snappedEdge(trackStart + dt, tol)))
                        ed.project.titles[trackIndex].end = ne
                        ed.pos = max(ed.project.titles[trackIndex].start, ne - 0.05)
                    }
                case .moveSticker:
                    if ed.project.stickers.indices.contains(trackIndex) {
                        let len = ed.project.stickers[trackIndex].end - ed.project.stickers[trackIndex].start
                        let ns = max(0, min(ed.total - 0.1, snappedStart(trackStart + dt, length: len, tol)))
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
                snapper = nil
                snapGuide = nil
                dragTime = nil
                trimOrig = nil
                cueOrig = nil
                overlayOrig = nil
                audioOrig = nil
                cueMove = nil
                longPressToken = UUID()
            }
    }

    /// What the current drag moves, for snapping (nil: the drag does not snap).
    private var snapSubject: SnapSubject? {
        switch mode {
        case .moveTrack, .audioTrimStart, .audioTrimEnd: return .audio(trackIndex)
        case .moveOverlay, .overlayTrimStart, .overlayTrimEnd: return .overlay(trackIndex)
        case .moveSticker: return .sticker(trackIndex)
        case .moveTitle, .titleTrimStart, .titleTrimEnd: return .title(trackIndex)
        default: return nil
        }
    }

    private var isMove: Bool { [.moveTrack, .moveOverlay, .moveSticker, .moveTitle].contains(mode) }

    private func setGuide(_ g: Double?, edge: Double) {
        dragTime = g ?? edge
        if g != snapGuide {
            if g != nil { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
            snapGuide = g
        }
    }

    private func snappedStart(_ start: Double, length: Double, _ tol: Double) -> Double {
        guard let snapper else {
            dragTime = start
            return start
        }
        let r = snapper.snapMove(start: start, length: length, tolerance: tol)
        setGuide(r.guide, edge: r.start)
        return r.start
    }

    private func snappedEdge(_ t: Double, _ tol: Double) -> Double {
        guard let snapper else {
            dragTime = t
            return t
        }
        let s = snapper.snap(t, tolerance: tol)
        setGuide(s, edge: t)
        return s ?? t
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
        if ed.panel == .layers, let i = ed.titleIndex {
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
        if ed.panel == .layers, let i = ed.stickerIndex,
           stickerRect(i, w, lanes: stickerLanes).insetBy(dx: 0, dy: -4).contains(p) {
            mode = .moveSticker
            ed.pause()
            ed.pushUndo()
            trackIndex = i
            trackStart = ed.project.stickers[i].start
            return
        }
        if ed.panel == .layers, let i = ed.selectedOverlay, ed.project.overlays.indices.contains(i) {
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
        if ed.panel == .layers, let i = ed.selectedOverlay, ed.project.overlays.indices.contains(i),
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
            var nd = max(0.3, min(maxDur, o.duration + dt))
            if ed.prefs.snapping {
                // The end of a part sticks to beats and to other items (parts after it move with it).
                if snapper == nil {
                    snapper = Snapper.targets(of: ed.project, excluding: .none, playhead: nil, beats: ed.beatTimes(), includeParts: false)
                }
                let off = ed.offset(of: trimIndex)
                nd = max(0.3, min(maxDur, snappedEdge(off + nd, 10 / pxPerSec) - off))
            }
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
        if hasSubtitleLane, p.y >= subY - 4 && p.y <= subY + subH + 4, let o = ed.cueOwner(at: t) {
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
        // Window: select it on the page of layers.
        if p.y >= overlayY - 2 && p.y < stickerY {
            let oln = overlayLanes
            if let i = ed.project.overlays.indices.first(where: { overlayRect($0, w, lanes: oln).insetBy(dx: 0, dy: -2).contains(p) }) {
                ed.openLayer(.window(i))
                return
            }
        }
        // Sticker: the same.
        if p.y >= stickerY - 2 && p.y < titleY {
            let sln = stickerLanes
            if let i = ed.project.stickers.indices.first(where: { stickerRect($0, w, lanes: sln).insetBy(dx: 0, dy: -2).contains(p) }) {
                ed.openLayer(.sticker(ed.project.stickers[i].id))
                return
            }
        }
        // Text title: the same.
        if p.y >= titleY - 2 && p.y < audioY {
            let tln = titleLanes
            if let i = ed.project.titles.indices.first(where: { titleRect($0, w, lanes: tln).insetBy(dx: 0, dy: -2).contains(p) }) {
                ed.openLayer(.title(ed.project.titles[i].id))
                return
            }
        }
        if musicPlaceholder, p.y >= audioY - 2, p.y <= audioY + laneH + 2 {
            ed.panel = .sound
            return
        }
        // Audio track: select it and open "Sound".
        if p.y >= audioY - 2 {
            let ln = lanes
            if let i = ed.project.audios.indices.first(where: { trackRect($0, w, lanes: ln).insetBy(dx: 0, dy: -2).contains(p) }) {
                ed.selectedAudio = i
                ed.openPanel(.sound)
                return
            }
        }
        if hasSubtitleLane, p.y >= subY - 4 && p.y <= subY + subH + 4 {
            if ed.cueCount == 0 {
                ed.panel = .captions
                return
            }
            if let o = ed.cueOwner(at: t) {
                let off = ed.ownerOffset(o)
                if let q = ed.cues(o).first(where: { t >= off + $0.start && t < off + $0.end }) {
                    ed.seek(to: off + q.start + 0.001)
                    ed.openPanel(.captions)
                    return
                }
            }
        }
        if t >= 0 && t <= ed.timelineEnd { ed.seek(to: t) }
    }
}

enum SpeedFmt {
    static let values: [Double] = [0.25, 0.5, 0.75, 1, 1.5, 2, 3, 4, 8, 10]
    /// Slowest and fastest speed of a part or a window.
    static let range: ClosedRange<Double> = 0.25...10

    static func clamped(_ v: Double) -> Double { min(range.upperBound, max(range.lowerBound, v)) }

    static func label(_ v: Double) -> String {
        let s = abs(v - v.rounded()) < 0.01 ? String(Int(v.rounded())) : String(v).replacingOccurrences(of: ".", with: ",")
        return s + "×"
    }
}
