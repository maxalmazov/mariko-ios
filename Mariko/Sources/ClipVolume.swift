import Foundation
import SwiftUI

/// Volume points of the video's own sound.
///
/// A part keeps its points in seconds of its source file, not of the timeline. So they stay on the sound
/// they were set for whatever happens to the part: cutting gives both halves the same curve, trimming hides
/// and brings back points, and moving, copying or changing the speed needs nothing. (Android moves the points
/// together with the cut sound; the result is the same.)
extension Clip {
    /// Gain (0...1) of the points at `local` timeline seconds of the part.
    func volumeKeyGain(at local: Double) -> Double {
        volumeKeys.isEmpty ? 1 : AudioEnvelope.keyGain(volumeKeys, at: timeMap.source(local: local))
    }

    /// The points inside the part, with their timeline seconds from its start.
    var visibleVolumeKeys: [VolumeKey] {
        let map = timeMap
        return volumeKeys.filter { $0.t >= srcStart - 0.001 && $0.t <= srcStart + srcSpan + 0.001 }
            .map { VolumeKey(t: map.local(sourceOffset: $0.t - srcStart), pct: $0.pct) }
    }

    /// Sets a point at `local` seconds; one closer than 0.1 s is replaced.
    mutating func setVolumeKey(at local: Double, pct: Double) {
        removeVolumeKeys(near: local, within: 0.1)
        volumeKeys.append(VolumeKey(t: timeMap.source(local: local), pct: max(0, min(100, pct))))
        volumeKeys.sort { $0.t < $1.t }
    }

    /// Removes the point nearest to `local`; false when there is none within `distance` seconds.
    mutating func removeVolumeKey(near local: Double, within distance: Double) -> Bool {
        let shown = visibleVolumeKeys
        guard let i = VolumeKeys.index(near: local, in: shown, within: distance) else { return false }
        if shown.count == 1 {
            // Points left outside the part would go on changing it without being seen.
            volumeKeys.removeAll()
        } else {
            removeVolumeKeys(near: shown[i].t, within: 0.0001)
        }
        return true
    }

    private mutating func removeVolumeKeys(near local: Double, within distance: Double) {
        let map = timeMap, start = srcStart, end = srcStart + srcSpan
        volumeKeys.removeAll {
            $0.t >= start - 0.001 && $0.t <= end + 0.001 && abs(map.local(sourceOffset: $0.t - start) - local) <= distance
        }
    }
}

/// One part of the video sound for the audio mix.
struct VideoSoundPart {
    var start: Double
    var end: Double
    /// Part volume, 0...1.
    var volume: Double
    /// Points in timeline seconds and the gain between them; none: constant volume.
    var breaks: [Double] = []
    var keyGain: ((Double) -> Double)?
    /// A speed curve bends the straight lines between points, so they are followed in short pieces.
    var bends = false

    init(start: Double, end: Double, volume: Double) {
        self.start = start
        self.end = end
        self.volume = volume
    }

    init(clip: Clip, start: Double, end: Double) {
        self.init(start: start, end: end, volume: clip.volPct / 100)
        guard !clip.volumeKeys.isEmpty else { return }
        breaks = clip.visibleVolumeKeys.map { start + $0.t }
        bends = clip.speedCurve.count >= 2
        let keys = clip.volumeKeys, map = clip.timeMap
        keyGain = { AudioEnvelope.keyGain(keys, at: map.source(local: $0 - start)) }
    }

    func gain(at t: Double) -> Double { volume * (keyGain?(t) ?? 1) }
}

extension AudioEnvelope {
    /// Volume of the video's own sound: part volume × its points × overall volume (`base`), silent where
    /// tracks or windows ask. Changes at edges take 20 ms so there are no clicks.
    static func videoRamps(parts: [VideoSoundPart], muted: [(Double, Double)], base: Double, step: Double = 0.1) -> [Ducking.Ramp] {
        func gain(_ t: Double, _ part: VideoSoundPart?) -> Double { max(0, min(1, base * (part?.gain(at: t) ?? 1))) }
        var cuts = Set<Double>()
        for p in parts { cuts.insert(p.start); cuts.insert(p.end) }
        for m in muted { cuts.insert(m.0); cuts.insert(m.1) }
        let edges = cuts.sorted()
        guard let first = edges.first, let last = edges.last, last > first else { return [] }
        var out: [Ducking.Ramp] = []
        var current = 0.0
        for (n, pair) in zip(edges, edges.dropFirst()).enumerated() {
            let (a, b) = pair
            let mid = (a + b) / 2
            let part = parts.first { mid >= $0.start && mid < $0.end }
            let silent = muted.contains { mid >= $0.0 && mid < $0.1 }
            func value(_ t: Double) -> Double { silent ? 0 : gain(t, part) }
            var from = a
            if n == 0 {
                current = value(a)
                out.append(Ducking.Ramp(start: a, end: a, from: current, to: current))
            } else {
                let settled = min(b, a + 0.02)
                let next = value(settled)
                if abs(next - current) > 1e-4 {
                    out.append(Ducking.Ramp(start: a, end: settled, from: current, to: next))
                    current = next
                    from = settled
                }
            }
            guard !silent, let part, part.keyGain != nil, b > from else { continue }
            let points = [from] + part.breaks.filter { $0 > from + 1e-4 && $0 < b - 1e-4 }.sorted() + [b]
            for (x, y) in zip(points, points.dropFirst()) {
                let pieces = part.bends ? min(400, max(1, Int(((y - x) / step).rounded(.up)))) : 1
                for k in 0..<pieces {
                    let s = x + (y - x) * Double(k) / Double(pieces), e = x + (y - x) * Double(k + 1) / Double(pieces)
                    let to = value(e - 1e-6)
                    if abs(to - current) < 1e-4 { continue }
                    out.append(Ducking.Ramp(start: s, end: e, from: current, to: to))
                    current = to
                }
            }
        }
        return out
    }
}

/// The volume points of a part or a track: a value for the playhead, set, remove, remove all.
struct VolumeKeyControls: View {
    /// Points inside the part or track, and whether the volume is changed at all (points may lie outside).
    let count: Int
    let isActive: Bool
    let onSet: (Double) -> Void
    let onRemove: () -> Void
    let onClear: () -> Void
    @State private var pct: Double

    init(count: Int, isActive: Bool, current: Double, onSet: @escaping (Double) -> Void, onRemove: @escaping () -> Void,
         onClear: @escaping () -> Void) {
        self.count = count
        self.isActive = isActive
        self.onSet = onSet
        self.onRemove = onRemove
        self.onClear = onClear
        _pct = State(initialValue: (current * 100).rounded())
    }

    private var status: String {
        if !isActive { return localized("No keys: the volume is the same everywhere.") }
        if count == 0 { return localized("The volume here still follows the keys that stayed in the cut-off sound.") }
        return localized("Keys: %d. The volume changes smoothly between them.", count)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(text: localized("Volume points")).accessibilityAddTraits(.isHeader)
            MText(status, size: TextSize.secondary, color: Theme.text2).fixedSize(horizontal: false, vertical: true)
            SliderRow(title: localized("Volume at the playhead"), range: 0...100, step: 5, value: $pct, format: { "\(Int($0))%" }) {}
            HStack(spacing: 8) {
                SecondaryButton(icon: "ic_add", label: localized("Point here")) { onSet(pct) }
                SecondaryButton(icon: "ic_close", label: localized("Remove point"), danger: true, action: onRemove)
            }
            if isActive {
                SecondaryButton(icon: "ic_delete", label: localized("Remove all points"), danger: true, action: onClear)
            }
        }
    }
}

extension Editor {
    /// Sets a volume point of the part under the playhead.
    func setClipVolumeKey(pct: Double) {
        guard let i = selectedClipIndex else { return }
        let local = pos - offset(of: i)
        updateClip { $0.setVolumeKey(at: local, pct: pct) }
    }

    func removeClipVolumeKey() {
        guard let i = selectedClipIndex else { return }
        let local = pos - offset(of: i)
        var copy = project.clips[i]
        guard copy.removeVolumeKey(near: local, within: 0.25) else {
            showToast(localized("No key at the playhead"))
            return
        }
        let changed = copy
        updateClip { $0 = changed }
    }
}
