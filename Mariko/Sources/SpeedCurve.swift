import Foundation
import SwiftUI

/// Variable speed inside a part. The curve is a list of relative speeds at evenly spaced points of the
/// source range, joined by straight lines; the actual speed is `base × r(x)`. The part keeps `speed` as its
/// average speed (source length / timeline length), so code that only needs lengths does not change.
enum SpeedCurve {
    static let nodes = 5
    static let range = 0.25...4.0

    static let presets: [(name: String, curve: [Double])] = [
        ("Montage", [2, 1.5, 0.5, 1.5, 2]),
        ("Hero", [1, 1, 0.3, 1, 1]),
        ("Bullet", [1.8, 0.3, 0.3, 0.3, 1.8]),
        ("Jump cut", [0.5, 0.5, 2.5, 0.5, 0.5]),
        ("Flash in", [3, 2, 1, 1, 1]),
        ("Flash out", [1, 1, 1, 2, 3]),
    ]

    /// Relative speed at `x` (0...1).
    static func value(_ curve: [Double], at x: Double) -> Double {
        guard curve.count >= 2 else { return curve.first ?? 1 }
        let p = max(0, min(1, x)) * Double(curve.count - 1)
        let i = min(curve.count - 2, Int(p))
        let f = p - Double(i)
        return max(0.05, curve[i] + (curve[i + 1] - curve[i]) * f)
    }

    private static let steps = 512

    /// Cumulative timeline share at the step edges: `table[k]` is the time to play x in 0...k/steps,
    /// relative to a base speed of 1.
    static func table(_ curve: [Double]) -> [Double] {
        var t = [Double](repeating: 0, count: steps + 1)
        for k in 0..<steps {
            // Midpoint rule over one step.
            let x = (Double(k) + 0.5) / Double(steps)
            t[k + 1] = t[k] + 1 / Double(steps) / value(curve, at: x)
        }
        return t
    }

    /// Timeline length of the whole range at base speed 1, as a multiple of the source length.
    static func lengthFactor(_ curve: [Double]) -> Double {
        curve.count < 2 ? 1 / max(0.05, curve.first ?? 1) : table(curve)[steps]
    }

    /// Share of the timeline length played when the source position is `x` (0...1).
    static func timeShare(_ curve: [Double], at x: Double) -> Double {
        let t = table(curve)
        return share(t, at: x)
    }

    static func share(_ t: [Double], at x: Double) -> Double {
        let total = t[steps]
        let p = max(0, min(1, x)) * Double(steps)
        let k = min(steps - 1, Int(p))
        let v = t[k] + (t[k + 1] - t[k]) * (p - Double(k))
        return total > 0 ? v / total : x
    }

    /// The source position (0...1) reached at timeline share `s` (0...1).
    static func position(_ t: [Double], atShare s: Double) -> Double {
        let total = t[steps]
        let target = max(0, min(1, s)) * total
        var lo = 0, hi = steps
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if t[mid] <= target { lo = mid } else { hi = mid }
        }
        let seg = t[hi] - t[lo]
        let f = seg > 0 ? (target - t[lo]) / seg : 0
        return (Double(lo) + f) / Double(steps)
    }

    /// The curve between source positions `a` and `b`, resampled to `count` points (more points than the
    /// editor shows, so a split part keeps the timing closely; the editor resamples to `nodes`).
    static func slice(_ curve: [Double], from a: Double, to b: Double, count: Int = 17) -> [Double] {
        guard curve.count >= 2 else { return curve }
        return (0..<count).map { k in value(curve, at: a + (b - a) * Double(k) / Double(count - 1)) }
    }

    static func isConstant(_ curve: [Double]) -> Bool {
        guard let f = curve.first else { return true }
        return curve.allSatisfy { abs($0 - f) < 1e-6 }
    }
}

/// Timeline ↔ source time inside one part (constant speed or a curve).
struct TimeMap: Sendable, Equatable {
    let srcStart: Double
    let span: Double
    let duration: Double
    let speed: Double
    let curve: [Double]
    private let table: [Double]

    init(srcStart: Double, span: Double, duration: Double, speed: Double, curve: [Double]) {
        self.srcStart = srcStart
        self.span = span
        self.duration = duration
        self.speed = speed
        self.curve = curve.count >= 2 ? curve : []
        self.table = self.curve.isEmpty ? [] : SpeedCurve.table(self.curve)
    }

    /// Seconds into the source range (from `srcStart`) at `local` timeline seconds of the part.
    func sourceOffset(local t: Double) -> Double {
        guard !curve.isEmpty, duration > 0 else { return t * speed }
        return span * SpeedCurve.position(table, atShare: t / duration)
    }

    /// Source time (file seconds) at `local` timeline seconds.
    func source(local t: Double) -> Double { srcStart + sourceOffset(local: max(0, min(duration, t))) }

    /// Timeline seconds of the part at `offset` seconds into the source range.
    func local(sourceOffset u: Double) -> Double {
        guard !curve.isEmpty, span > 0 else { return u / max(0.0001, speed) }
        return duration * SpeedCurve.share(table, at: u / span)
    }
}

extension Clip {
    var timeMap: TimeMap {
        TimeMap(srcStart: srcStart, span: srcSpan, duration: duration, speed: speed, curve: speedCurve)
    }

    /// Speed the curve is scaled by: the part plays at `baseSpeed × r(x)`.
    var baseSpeed: Double { speedCurve.count >= 2 ? speed * SpeedCurve.lengthFactor(speedCurve) : speed }

    /// Sets a speed curve (empty: constant `base` speed). Subtitles stay on their words.
    mutating func setSpeedCurve(_ curve: [Double], base: Double) {
        if isPhoto { return }
        let old = timeMap
        let span = srcSpan
        let b = max(0.25, min(4, base))
        let c = curve.count >= 2 && !SpeedCurve.isConstant(curve) ? curve.map { max(0.1, min(10, $0)) } : []
        let newDuration = span / b * (c.isEmpty ? 1 : SpeedCurve.lengthFactor(c))
        duration = max(0.05, newDuration)
        speed = span / duration
        speedCurve = c
        let new = timeMap
        func remap(_ t: Double) -> Double { new.local(sourceOffset: old.sourceOffset(local: t)) }
        for i in cues.indices {
            cues[i].start = remap(cues[i].start)
            cues[i].end = remap(cues[i].end)
            if let ws = cues[i].wordStarts { cues[i].wordStarts = ws.map(remap) }
        }
    }
}

/// Speed curve editor: presets first, then five points to drag up (faster) or down (slower).
/// Changes apply when a finger is lifted, so the preview plays the new timing.
struct SpeedCurveSheet: View {
    @ObservedObject var ed: Editor
    @Environment(\.dismiss) private var dismiss
    @State private var curve: [Double] = Array(repeating: 1, count: SpeedCurve.nodes)
    @State private var dragging: Int?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    MText(localized("Speed curve"), size: 18, bold: true)
                    Spacer()
                    IconButton(icon: "ic_close", label: localized("Close")) { dismiss() }
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        Chip(label: localized("Constant"), selected: currentCurve.isEmpty) { ed.setSpeedCurve([]); sync() }
                        ForEach(SpeedCurve.presets.indices, id: \.self) { k in
                            let p = SpeedCurve.presets[k]
                            Chip(label: localized(p.name), selected: currentCurve == p.curve) { ed.setSpeedCurve(p.curve); sync() }
                        }
                    }
                }
                graph
                    .frame(height: 180)
                MText(localized("Drag a point up to speed up, down to slow down. The part gets longer or shorter."),
                      size: 12, color: Theme.text2)
                if let i = ed.selectedClipIndex {
                    MText(localized("Length: %@", TimeFmt.clock(ed.project.clips[i].duration)), size: 13, color: Theme.text2)
                }
                SwitchRow(title: localized("Keep the voice pitch"), subtitle: localized("Otherwise the pitch follows the speed"),
                          isOn: Binding(get: { ed.project.preservePitch }, set: { v in
                              ed.pushUndo()
                              ed.project.preservePitch = v
                              ed.clipsChanged()
                          }))
            }
            .padding(18)
        }
        .background(Theme.bg.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .presentationDetents([.large])
        .onAppear(perform: sync)
    }

    private var currentCurve: [Double] {
        ed.selectedClipIndex.map { ed.project.clips[$0].speedCurve } ?? []
    }

    private func sync() {
        let c = currentCurve
        curve = c.count == SpeedCurve.nodes ? c : (c.count >= 2 ? SpeedCurve.slice(c, from: 0, to: 1, count: SpeedCurve.nodes) : Array(repeating: 1, count: SpeedCurve.nodes))
    }

    /// Height fraction (0 bottom ... 1 top) of a speed on a log scale from 0.25× to 4×.
    private func y(_ v: Double) -> Double { (log2(max(0.25, min(4, v))) + 2) / 4 }
    private func speed(_ y: Double) -> Double { pow(2, max(0, min(1, y)) * 4 - 2) }

    private var graph: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let pts = curve.indices.map { k in
                CGPoint(x: w * CGFloat(k) / CGFloat(curve.count - 1), y: h * CGFloat(1 - y(curve[k])))
            }
            ZStack {
                RoundedRectangle(cornerRadius: Metrics.radiusSmall + 2).fill(Theme.surface2)
                // 1× line.
                Path { p in
                    p.move(to: CGPoint(x: 0, y: h / 2))
                    p.addLine(to: CGPoint(x: w, y: h / 2))
                }
                .stroke(Theme.text2.opacity(0.4), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                Path { p in
                    p.move(to: pts[0])
                    for q in pts.dropFirst() { p.addLine(to: q) }
                }
                .stroke(Theme.accent, lineWidth: 3)
                ForEach(curve.indices, id: \.self) { k in
                    Circle()
                        .fill(dragging == k ? Theme.accent : Theme.text)
                        .frame(width: 22, height: 22)
                        .overlay(Circle().stroke(Theme.accent, lineWidth: 3))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                        .position(pts[k])
                        .gesture(DragGesture(minimumDistance: 0)
                            .onChanged { v in
                                dragging = k
                                curve[k] = (speed(1 - Double(v.location.y / h)) * 20).rounded() / 20
                            }
                            .onEnded { _ in
                                dragging = nil
                                ed.setSpeedCurve(curve)
                            })
                        .accessibilityElement()
                        .accessibilityLabel(localized("Point %d", k + 1))
                        .accessibilityValue(SpeedFmt.label(curve[k]))
                        .accessibilityAdjustableAction { d in
                            curve[k] = max(0.25, min(4, curve[k] * (d == .increment ? 1.25 : 0.8)))
                            ed.setSpeedCurve(curve)
                        }
                }
                VStack {
                    HStack { MText("4×", size: 11, color: Theme.text2); Spacer() }
                    Spacer()
                    HStack { MText("0,25×", size: 11, color: Theme.text2); Spacer() }
                }
                .padding(6)
                .allowsHitTesting(false)
            }
        }
    }
}
