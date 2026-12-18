import SwiftUI

/// What the timeline shows and how large it is.
struct TimelineOptionsSheet: View {
    @ObservedObject var ed: Editor
    @Environment(\.dismiss) private var dismiss
    @State private var threshold: Double = 0.8

    private static let laneNames: [TimelineLane: String] = [
        .overlays: "Windows", .stickers: "Stickers", .titles: "Text", .audio: "Music and voice",
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    MText(localized("Timeline view"), size: 18, bold: true)
                    Spacer()
                    IconButton(icon: "ic_close", label: localized("Close")) { dismiss() }
                }
                MText(localized("Timeline size"), size: 13, color: Theme.text2)
                WorkspacePicker(ed: ed)
                MText(localized("Show"), size: 13, color: Theme.text2)
                SwitchRow(title: localized("Sound waves"), isOn: layer(\.waveforms))
                SwitchRow(title: localized("Speech"), subtitle: localized("Green strip under the video where words are recognized"),
                          isOn: layer(\.speech))
                SwitchRow(title: localized("Pauses"), subtitle: localized("Orange: long gaps between words"), isOn: layer(\.pauses))
                if ed.prefs.layers.pauses {
                    SliderRow(title: localized("Pause from"), range: 0.3...3, step: 0.1, value: $threshold,
                              format: { localized("%@ s", String(format: "%.1f", $0)) }) {
                        ed.prefs.layers.pauseThreshold = threshold
                    }
                    .accessibilityLabel(localized("Shortest pause shown"))
                }
                SwitchRow(title: localized("Filler words"), subtitle: localized("Yellow marks on the subtitle lane"), isOn: layer(\.fillers))
                SwitchRow(title: localized("Beats"), subtitle: localized("Yellow ticks on music tracks; edges stick to them"), isOn: layer(\.beats))
                SwitchRow(title: localized("Snap to edges"), subtitle: localized("Moved and trimmed edges stick to parts, subtitles and the playhead"),
                          isOn: Binding(get: { ed.prefs.snapping }, set: { ed.prefs.snapping = $0 }))
                MText(localized("Fold lanes"), size: 13, color: Theme.text2)
                ForEach(TimelineLane.allCases, id: \.self) { lane in
                    SwitchRow(title: localized(Self.laneNames[lane] ?? ""), isOn: Binding(
                        get: { ed.prefs.collapsedLanes.contains(lane) },
                        set: { on in
                            if on { ed.prefs.collapsedLanes.insert(lane) } else { ed.prefs.collapsedLanes.remove(lane) }
                        }))
                }
                MText(localized("Marks only show what was recognized; nothing is changed by them."), size: 12, color: Theme.text2)
            }
            .padding(18)
        }
        .background(Theme.bg.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .presentationDetents([.medium, .large])
        .onAppear { threshold = ed.prefs.layers.pauseThreshold }
    }

    private func layer(_ key: WritableKeyPath<TimelineLayers, Bool>) -> Binding<Bool> {
        Binding(get: { ed.prefs.layers[keyPath: key] }, set: { ed.prefs.layers[keyPath: key] = $0 })
    }
}

/// Compact, normal, expanded: three chips with the current one marked by fill and a check.
struct WorkspacePicker: View {
    @ObservedObject var ed: Editor
    static let names = ["Compact", "Normal size", "Expanded"]

    var body: some View {
        HStack(spacing: 8) {
            ForEach(Workspace.allCases, id: \.self) { ws in
                Chip(label: localized(Self.names[ws.rawValue]), selected: ed.prefs.workspace == ws) {
                    withAnimation(.easeInOut(duration: 0.25)) { ed.prefs.workspace = ws }
                }
                .accessibilityAddTraits(ed.prefs.workspace == ws ? .isSelected : [])
            }
        }
    }
}

/// The grabber above the timeline: drag up for a larger timeline, down for a smaller one; tap cycles.
struct WorkspaceHandle: View {
    @ObservedObject var ed: Editor
    @State private var moved = false

    var body: some View {
        Capsule()
            .fill(Theme.text2.opacity(0.5))
            .frame(width: 40, height: 5)
            .frame(maxWidth: .infinity, minHeight: 22)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 6)
                    .onChanged { v in
                        guard !moved, abs(v.translation.height) > 28 else { return }
                        moved = true
                        step(v.translation.height < 0 ? 1 : -1)
                    }
                    .onEnded { _ in moved = false }
            )
            .onTapGesture { step(ed.prefs.workspace == .expanded ? -2 : 1) }
            .accessibilityElement()
            .accessibilityLabel(localized("Timeline size"))
            .accessibilityValue(localized(WorkspacePicker.names[ed.prefs.workspace.rawValue]))
            .accessibilityAdjustableAction { d in
                step(d == .increment ? 1 : -1)
            }
    }

    private func step(_ by: Int) {
        let next = max(0, min(2, ed.prefs.workspace.rawValue + by))
        guard next != ed.prefs.workspace.rawValue, let ws = Workspace(rawValue: next) else { return }
        UISelectionFeedbackGenerator().selectionChanged()
        withAnimation(.easeInOut(duration: 0.25)) { ed.prefs.workspace = ws }
    }
}

/// Sticky edges on the timeline: a moved or trimmed edge that comes close to another edge,
/// a subtitle boundary or the playhead lands exactly on it.
struct Snapper: Equatable {
    /// Sorted times, seconds.
    let targets: [Double]

    init(_ targets: [Double]) {
        var sorted = targets.filter { $0.isFinite }.sorted()
        // Equal targets are one target.
        sorted = sorted.reduce(into: []) { out, t in if let l = out.last, abs(l - t) < 0.0005 { return } else { out.append(t) } }
        self.targets = sorted
    }

    /// The target nearest to `t` when it is within `tolerance` seconds.
    func snap(_ t: Double, tolerance: Double) -> Double? {
        guard !targets.isEmpty, tolerance > 0 else { return nil }
        var lo = 0, hi = targets.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if targets[mid] < t { lo = mid + 1 } else { hi = mid }
        }
        var best: Double?
        for k in [lo - 1, lo] where targets.indices.contains(k) {
            let d = abs(targets[k] - t)
            if d <= tolerance, best == nil || d < abs(best! - t) { best = targets[k] }
        }
        return best
    }

    /// A moved item of `length`: its start or its end sticks, whichever is closer to a target.
    func snapMove(start: Double, length: Double, tolerance: Double) -> (start: Double, guide: Double?) {
        let s = snap(start, tolerance: tolerance)
        let e = snap(start + length, tolerance: tolerance)
        switch (s, e) {
        case let (s?, e?):
            return abs(s - start) <= abs(e - start - length) ? (s, s) : (e - length, e)
        case let (s?, nil): return (s, s)
        case let (nil, e?): return (e - length, e)
        default: return (start, nil)
        }
    }
}

/// What is being moved, so its own edges are not targets.
enum SnapSubject: Equatable {
    case audio(Int), overlay(Int), sticker(Int), title(Int), none
}

extension Snapper {
    /// Edges to stick to: start and end of the video, part boundaries, subtitle lines, other
    /// items' edges, beats and (when it stays put during the drag) the playhead.
    static func targets(of project: Project, excluding subject: SnapSubject, playhead: Double?, beats: [Double] = [],
                        includeParts: Bool = true) -> Snapper {
        var t: [Double] = includeParts ? [0, project.total] : []
        if let playhead { t.append(playhead) }
        var off = 0.0
        for c in project.clips where includeParts {
            for q in c.cues where q.start < c.duration {
                t.append(off + q.start)
                t.append(off + min(q.end, c.duration))
            }
            off += c.duration
            t.append(off)
        }
        for (i, a) in project.audios.enumerated() where subject != .audio(i) {
            t.append(a.start)
            t.append(a.start + a.duration)
        }
        for (i, o) in project.overlays.enumerated() where subject != .overlay(i) {
            t.append(o.start)
            t.append(o.end)
        }
        for (i, s) in project.stickers.enumerated() where subject != .sticker(i) {
            t.append(s.start)
            t.append(s.end)
        }
        for (i, x) in project.titles.enumerated() where subject != .title(i) {
            t.append(x.start)
            t.append(x.end)
        }
        t.append(contentsOf: beats)
        return Snapper(t)
    }
}

extension Editor {
    func snapTargets(excluding subject: SnapSubject, playhead: Bool) -> Snapper {
        Snapper.targets(of: project, excluding: subject, playhead: playhead ? pos : nil, beats: beatTimes())
    }

    /// Beats of the music tracks on the timeline (when the beat marks are on and the analysis is ready;
    /// asking queues the analysis).
    func beatTimes() -> [Double] {
        guard prefs.layers.beats else { return [] }
        var out: [Double] = []
        for a in project.audios where !a.voice {
            if let b = BeatStore.shared.beats(file: a.file, url: a.url) { out += a.timelineBeats(b, total: total) }
        }
        return out.sorted()
    }
}
