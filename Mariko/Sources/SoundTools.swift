import SwiftUI

// MARK: - Editing

extension Editor {
    /// Sets (or replaces) a volume key of track `i` at the playhead.
    func setVolumeKey(track i: Int, pct: Double) {
        guard project.audios.indices.contains(i) else { return }
        let local = pos - project.audios[i].start
        guard local >= 0, local <= project.audios[i].duration + 0.001 || project.audios[i].loop else {
            showToast(localized("Put the playhead over the track"))
            return
        }
        updateTrack(i) { a in a.volumeKeys = VolumeKeys.setting(a.volumeKeys, at: local, pct: pct) }
    }

    func removeVolumeKey(track i: Int) {
        guard project.audios.indices.contains(i) else { return }
        let local = pos - project.audios[i].start
        let keys = project.audios[i].volumeKeys
        guard let k = VolumeKeys.index(near: local, in: keys, within: 0.25) else {
            showToast(localized("No key at the playhead"))
            return
        }
        updateTrack(i) { $0.volumeKeys.remove(at: k) }
    }

    /// Volume of the part under the playhead, % of the video sound.
    func setClipVolume(_ pct: Double) {
        guard let i = selectedClipIndex else { return }
        pushUndo()
        project.clips[i].volPct = max(0, min(100, pct))
        clipsChanged()
    }
}

enum VolumeKeys {
    /// Keys sorted by time with one at `t` (an existing key within 0.1 s is replaced).
    static func setting(_ keys: [VolumeKey], at t: Double, pct: Double) -> [VolumeKey] {
        var out = keys.filter { abs($0.t - t) > 0.1 }
        out.append(VolumeKey(t: max(0, t), pct: max(0, min(100, pct))))
        return out.sorted { $0.t < $1.t }
    }

    static func index(near t: Double, in keys: [VolumeKey], within d: Double) -> Int? {
        keys.indices.min { abs(keys[$0].t - t) < abs(keys[$1].t - t) }.flatMap { abs(keys[$0].t - t) <= d ? $0 : nil }
    }
}

// MARK: - Views

/// Fade in and fade out of a track (seconds), applied when the slider is released.
struct FadeSliders: View {
    @ObservedObject var ed: Editor
    let index: Int
    let track: AudioTrack
    @State private var fadeIn: Double = 0
    @State private var fadeOut: Double = 0

    var body: some View {
        VStack(spacing: 4) {
            SliderRow(title: localized("Fade in"), range: 0...5, step: 0.1, value: $fadeIn,
                      format: { localized("%@ s", String(format: "%.1f", $0)) }) {
                ed.updateTrack(index) { $0.fadeIn = fadeIn }
            }
            .accessibilityLabel(localized("Fade in length"))
            SliderRow(title: localized("Fade out"), range: 0...5, step: 0.1, value: $fadeOut,
                      format: { localized("%@ s", String(format: "%.1f", $0)) }) {
                ed.updateTrack(index) { $0.fadeOut = fadeOut }
            }
            .accessibilityLabel(localized("Fade out length"))
        }
        .onAppear(perform: sync)
        .onChange(of: track) { _, _ in sync() }
    }

    private func sync() {
        fadeIn = track.fadeIn
        fadeOut = track.fadeOut
    }
}

/// Equalizer: presets first, three sliders under "Fine-tune".
struct EQControls: View {
    let eq: EQ
    let onChange: (EQ) -> Void
    @State private var low: Double = 0
    @State private var mid: Double = 0
    @State private var high: Double = 0
    @State private var fine = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(EQ.presets.indices, id: \.self) { k in
                        Chip(label: localized(EQ.presets[k].name), selected: EQ.presets[k].eq == eq) { onChange(EQ.presets[k].eq) }
                    }
                }
            }
            Button { withAnimation { fine.toggle() } } label: {
                MText((fine ? "▾ " : "▸ ") + localized("Fine-tune"), size: 13, color: Theme.accent, bold: true)
                    .frame(minHeight: 44)
            }
            .accessibilityLabel(localized("Fine-tune the equalizer"))
            if fine {
                band(localized("Low"), $low)
                band(localized("Mid"), $mid)
                band(localized("High"), $high)
            }
        }
        .onAppear(perform: sync)
        .onChange(of: eq) { _, _ in sync() }
    }

    private func band(_ title: String, _ v: Binding<Double>) -> some View {
        SliderRow(title: title, range: EQ.range, step: 1, value: v, format: { (($0 > 0) ? "+" : "") + "\(Int($0)) dB" }) {
            onChange(EQ(low: low, mid: mid, high: high))
        }
        .accessibilityLabel(localized("%@ band", title))
    }

    private func sync() {
        low = eq.low
        mid = eq.mid
        high = eq.high
    }
}

/// Noise reduction strength, 0...100 %.
struct NoiseControl: View {
    let value: Double
    let onChange: (Double) -> Void
    @State private var v: Double = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            SliderRow(title: localized("Noise reduction"), range: 0...100, step: 5, value: $v, format: { "\(Int($0))%" }) {
                onChange(v / 100)
            }
            .accessibilityLabel(localized("Noise reduction strength"))
            MText(localized("Lowers steady background noise between sounds. Strong values can cut quiet words."), size: 11, color: Theme.text2)
        }
        .onAppear { v = value * 100 }
        .onChange(of: value) { _, n in v = n * 100 }
    }
}

/// Advanced sound of a track: equalizer, noise reduction, volume keys.
struct TrackSoundSheet: View {
    @ObservedObject var ed: Editor
    let index: Int
    @Environment(\.dismiss) private var dismiss
    @State private var keyPct: Double = 100

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    MText(localized("Advanced sound"), size: 18, bold: true)
                    Spacer()
                    IconButton(icon: "ic_close", label: localized("Close")) { dismiss() }
                }
                if ed.project.audios.indices.contains(index) {
                    let a = ed.project.audios[index]
                    SectionLabel(text: localized("Equalizer"))
                    EQControls(eq: a.eq) { e in ed.updateTrack(index) { $0.eq = e } }
                    SectionLabel(text: localized("Noise"))
                    NoiseControl(value: a.noiseReduction) { v in ed.updateTrack(index) { $0.noiseReduction = v } }
                    SectionLabel(text: localized("Volume keys"))
                    MText(a.volumeKeys.isEmpty ? localized("No keys: the volume is the same everywhere.")
                          : localized("Keys: %d. The volume changes smoothly between them.", a.volumeKeys.count),
                          size: 12, color: Theme.text2)
                    SliderRow(title: localized("Volume at the playhead"), range: 0...100, step: 5, value: $keyPct, format: { "\(Int($0))%" }) {}
                    HStack(spacing: 8) {
                        ActionChip(icon: "ic_add", label: localized("Key here")) { ed.setVolumeKey(track: index, pct: keyPct) }
                        ActionChip(icon: "ic_close", label: localized("Remove key"), danger: true) { ed.removeVolumeKey(track: index) }
                    }
                    if !a.volumeKeys.isEmpty {
                        ActionChip(icon: "ic_delete", label: localized("Remove all keys"), danger: true) {
                            ed.updateTrack(index) { $0.volumeKeys.removeAll() }
                        }
                    }
                }
            }
            .padding(18)
        }
        .background(Theme.bg.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .presentationDetents([.medium, .large])
        .onAppear {
            if ed.project.audios.indices.contains(index) {
                let a = ed.project.audios[index]
                keyPct = (AudioEnvelope.keyGain(a.volumeKeys, at: ed.pos - a.start) * 100).rounded()
            }
        }
    }
}

/// Advanced sound of the video's own track.
struct VideoSoundSheet: View {
    @ObservedObject var ed: Editor
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    MText(localized("Video sound: advanced"), size: 18, bold: true)
                    Spacer()
                    IconButton(icon: "ic_close", label: localized("Close")) { dismiss() }
                }
                SectionLabel(text: localized("Equalizer"))
                EQControls(eq: ed.project.videoEq) { e in
                    ed.pushUndo()
                    ed.project.videoEq = e
                    ed.clipsChanged()
                }
                SectionLabel(text: localized("Noise"))
                NoiseControl(value: ed.project.videoNoiseReduction) { v in
                    ed.pushUndo()
                    ed.project.videoNoiseReduction = v
                    ed.clipsChanged()
                }
            }
            .padding(18)
        }
        .background(Theme.bg.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .presentationDetents([.medium, .large])
    }
}

/// Volume of one video part.
struct ClipVolumeSheet: View {
    @ObservedObject var ed: Editor
    @Environment(\.dismiss) private var dismiss
    @State private var v: Double = 100

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                MText(localized("Part volume"), size: 18, bold: true)
                Spacer()
                IconButton(icon: "ic_close", label: localized("Close")) { dismiss() }
            }
            SliderRow(title: localized("Volume"), range: 0...100, step: 5, value: $v, format: { "\(Int($0))%" }) { ed.setClipVolume(v) }
                .accessibilityLabel(localized("Part volume"))
            MText(localized("Of the video sound volume set in Sound. Other parts keep theirs."), size: 12, color: Theme.text2)
            Spacer(minLength: 0)
        }
        .padding(18)
        .background(Theme.bg.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .presentationDetents([.height(240)])
        .onAppear { if let i = ed.selectedClipIndex { v = ed.project.clips[i].volPct } }
    }
}
