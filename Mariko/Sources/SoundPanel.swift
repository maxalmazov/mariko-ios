import SwiftUI
import UniformTypeIdentifiers

struct SoundPanel: View {
    @ObservedObject var ed: Editor
    @State private var importing = false
    @State private var origVol: Double = 100
    @State private var trackVol: Double = 100
    @State private var trackSoundOpen = false
    @State private var videoSoundOpen = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if ed.isRecording {
                recording
            } else {
                content
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.audio]) { r in
            if case .success(let url) = r { ed.addMusic(from: url) }
        }
        .onAppear {
            origVol = ed.project.origVolPct
            syncTrackVol()
        }
        .onChange(of: ed.selectedAudio) { _, _ in syncTrackVol() }
        // Undo moves the slider back too.
        .onChange(of: ed.project.origVolPct) { _, v in origVol = v }
        .sheet(isPresented: $trackSoundOpen) {
            if let i = ed.selectedAudio { TrackSoundSheet(ed: ed, index: i) }
        }
        .sheet(isPresented: $videoSoundOpen) { VideoSoundSheet(ed: ed) }
    }

    private func syncTrackVol() {
        if let i = ed.selectedAudio, ed.project.audios.indices.contains(i) { trackVol = ed.project.audios[i].volPct }
    }

    // MARK: - Recording

    private var recording: some View {
        VStack(alignment: .leading, spacing: 6) {
            MText(ed.recordingPaused ? localized("Recording paused") : localized("Recording the voice…"), size: 13,
                  color: ed.recordingPaused ? Theme.text2 : Theme.accent, bold: true)
            SwiftUI.TimelineView(.periodic(from: .now, by: 0.1)) { _ in
                Text(verbatim: TimeFmt.precise(ed.recordingTime))
                    .font(AppFont.brand(30))
                    .foregroundStyle(Theme.text)
                    .monospacedDigit()
            }
            FlowLayout(spacing: 8) {
                ActionChip(icon: ed.recordingPaused ? "ic_record" : "ic_pause",
                           label: ed.recordingPaused ? localized("Continue") : localized("Pause")) {
                    if ed.recordingPaused { ed.resumeRecording() } else { ed.pauseRecording() }
                }
                .fixedSize()
                ActionChip(icon: "ic_stop", label: localized("Done")) { ed.stopRecording() }.fixedSize()
                ActionChip(icon: "ic_close", label: localized("Cancel"), danger: true) { ed.abortRecording() }.fixedSize()
            }
            MText(localized("The video plays without sound so the microphone does not record it. Recording starts where the playhead was."),
                  size: 11, color: Theme.text2)
                .padding(.top, 4)
        }
    }

    // MARK: - Main content

    @ViewBuilder private var content: some View {
        SectionLabel(text: localized("Add"))
        HStack(spacing: 8) {
            BigAction(icon: "ic_music", label: localized("Music from a file")) {
                #if DEBUG
                if let url = DebugMedia.files(.audio)?.first {
                    ed.addMusic(from: url)
                    return
                }
                #endif
                importing = true
            }
            BigAction(icon: "ic_mic", label: localized("Record voice")) { ed.startRecording() }
        }
        SectionLabel(text: localized("The video's own sound"))
        SliderRow(title: localized("Volume"), range: 0...200, value: $origVol, format: { "\(Int($0))%" }) {
            ed.setOrigVolume(origVol)
            ed.rebuild()
        }
        FxButton(title: localized("Video sound processing"), current: ed.project.videoFx) { k in ed.setVideoFx(k) }
            .padding(.top, 4)
        ActionChip(icon: "ic_volume", label: localized("Equalizer and noise")) { videoSoundOpen = true }
        ActionChip(icon: "ic_check", label: localized("Check the sound")) { ed.checkSound() }
            .accessibilityHint(localized("Looks for noise, quiet speech, distortion and uneven loudness"))
        if ed.project.audios.isEmpty {
            MText(localized("Added tracks appear on the timeline under the video. To move a track, select it and drag it."),
                  size: 12, color: Theme.text2)
                .padding(.top, 8)
        } else {
            SectionLabel(text: localized("Tracks"))
            ForEach(ed.project.audios.indices, id: \.self) { i in trackCard(i) }
            if let i = ed.selectedAudio, ed.project.audios.indices.contains(i) {
                selectedTrack(i)
            } else {
                MText(localized("Select a track to set it up."), size: 12, color: Theme.text2).padding(.top, 6)
            }
        }
    }

    /// Track card: the selected one is framed and checked.
    private func trackCard(_ i: Int) -> some View {
        let a = ed.project.audios[i]
        let sel = ed.selectedAudio == i
        return Button {
            ed.selectedAudio = sel ? nil : i
        } label: {
            HStack(spacing: 12) {
                MIcon(name: a.voice ? "ic_mic" : "ic_music", size: 22, tint: sel ? Theme.accent : Theme.text)
                VStack(alignment: .leading, spacing: 2) {
                    MText(a.name, size: 15, bold: true).lineLimit(1)
                    MText(localized("from %@ · %@ · %d%%", TimeFmt.tenths(a.start), TimeFmt.clock(a.duration), Int(a.volPct))
                          + (a.loop ? " · " + localized("repeat") : ""), size: 12, color: Theme.text2)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                if sel { MIcon(name: "ic_check", size: 22, tint: Theme.accent) }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: Metrics.radius).fill(Theme.surface2))
            .overlay(RoundedRectangle(cornerRadius: Metrics.radius).stroke(sel ? Theme.accent : .clear, lineWidth: 2))
        }
        .buttonStyle(PressStyle())
        .padding(.top, 4)
    }

    @ViewBuilder private func selectedTrack(_ i: Int) -> some View {
        let a = ed.project.audios[i]
        SectionLabel(text: localized("Selected: %@", a.name.count > 18 ? String(a.name.prefix(17)) + "…" : a.name))
        ContextBar(title: a.name, actions: [
            ContextAction(id: "split", icon: "ic_cut", label: localized("Split")) { ed.splitTrack(i) },
            ContextAction(id: "start", icon: "ic_back", label: localized("Start here")) {
                ed.updateTrack(i) { $0.start = min(ed.pos, max(0, ed.total - 0.2)) }
            },
            ContextAction(id: "duplicate", icon: "ic_overlay", label: localized("Duplicate")) { ed.duplicateTrack(i) },
            ContextAction(id: "delete", icon: "ic_delete", label: localized("Delete"), danger: true) { ed.deleteTrack(i) },
        ])
        SliderRow(title: localized("Track volume"), range: 0...200, value: $trackVol, format: { "\(Int($0))%" }) {
            ed.updateTrack(i) { $0.volPct = trackVol }
        }
        FadeSliders(ed: ed, index: i, track: a)
        FxButton(title: localized("Track sound processing"), current: a.fx) { k in ed.updateTrack(i) { $0.fx = k } }
            .padding(.top, 4)
        ActionChip(icon: "ic_volume", label: localized("Equalizer, noise, volume keys")) { trackSoundOpen = true }
        SwitchRow(title: localized("Mute the video sound"), subtitle: localized("While this track plays"),
                  isOn: Binding(get: { a.muteVideo }, set: { v in ed.updateTrack(i) { $0.muteVideo = v } }))
            .padding(.top, 4)
        SwitchRow(title: localized("Repeat until the end of the video"), subtitle: localized("After the track ends"),
                  isOn: Binding(get: { a.loop }, set: { v in ed.updateTrack(i) { $0.loop = v } }))
        MText(a.loop ? localized("The track loops until the end of the video.")
              : (a.muteVideo ? localized("While the track plays, the video sound is off; when it ends, the video sound comes back.")
                 : localized("The track plays over the video sound, once.")), size: 11, color: Theme.text2)
        if !a.voice { duckingControls(i, a) }

        SectionLabel(text: localized("Track subtitles"))
        HStack(spacing: 8) {
            BigAction(icon: "ic_mic", label: a.cues.isEmpty ? localized("Create from speech") : localized("Create again")) { ed.recognizeTrack(i) }
            if !a.cues.isEmpty {
                BigAction(icon: "ic_close", label: localized("Remove"), danger: true) {
                    ed.updateTrack(i, rebuildPlayer: false) { $0.cues.removeAll(); $0.subs = false }
                }
            }
        }
        if !a.cues.isEmpty {
            MText(localized("Where this track plays, show the subtitles of:"), size: 12, color: Theme.text2).padding(.top, 6)
            Segmented(names: [localized("Track"), localized("Video")], selected: a.subs ? 0 : 1) { k in
                ed.updateTrack(i, rebuildPlayer: false) { $0.subs = k == 0 }
            }
            MText(a.subs ? localized("The video subtitles are hidden in these places. Edit the text in the \"Subtitles\" tab.")
                  : localized("The track subtitles are kept, but the video subtitles are shown now."), size: 11, color: Theme.text2)
        }
    }
}

/// Sound processing button: shows the current mode, opens a sheet on tap.
extension SoundPanel {
    /// Ducking settings of a music track.
    @ViewBuilder func duckingControls(_ i: Int, _ a: AudioTrack) -> some View {
        SwitchRow(title: localized("Quieter under speech"), subtitle: localized("Lowers the music while someone speaks"),
                  isOn: Binding(get: { a.duck }, set: { v in ed.updateTrack(i) { $0.duck = v } }))
            .padding(.top, 4)
        if a.duck {
            DuckingSliders(ed: ed, index: i, track: a)
            MText(Ducking.speechIntervals(in: ed.project).isEmpty
                  ? localized("No speech yet: create subtitles first. Without subtitles the music is not changed.")
                  : localized("Speech is taken from the video subtitles and voice recordings; edit the subtitles and the music follows."),
                  size: 11, color: Theme.text2)
        }
    }
}

/// Level, attack and release of ducking; the change is applied when the slider is released.
struct DuckingSliders: View {
    @ObservedObject var ed: Editor
    let index: Int
    let track: AudioTrack
    @State private var level: Double = 25
    @State private var attack: Double = 0.25
    @State private var release: Double = 0.6
    @State private var sensitivity: Double = 50
    @State private var fine = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(DuckingPreset.all.indices, id: \.self) { k in
                        let p = DuckingPreset.all[k]
                        Chip(label: localized(p.name), selected: p.matches(track)) { ed.updateTrack(index) { p.apply(to: &$0) } }
                    }
                }
            }
            Button { withAnimation { fine.toggle() } } label: {
                MText((fine ? "▾ " : "▸ ") + localized("Fine-tune"), size: 13, color: Theme.accent, bold: true)
                    .frame(minHeight: 44)
            }
            .accessibilityLabel(localized("Fine-tune ducking"))
            if fine { sliders }
        }
        .onAppear(perform: sync)
        .onChange(of: track) { _, _ in sync() }
    }

    @ViewBuilder private var sliders: some View {
        VStack(alignment: .leading, spacing: 4) {
            SliderRow(title: localized("Speech sensitivity"), range: 0...100, step: 5, value: $sensitivity, format: { "\(Int($0))%" }) {
                ed.updateTrack(index) { $0.duckSensitivity = sensitivity / 100 }
            }
            SliderRow(title: localized("Music during speech"), range: 0...90, step: 5, value: $level, format: { "\(Int($0))%" }) {
                ed.updateTrack(index) { $0.duckLevelPct = level }
            }
            SliderRow(title: localized("Fade down"), range: 0.05...1.5, step: 0.05, value: $attack,
                      format: { localized("%@ s", String(format: "%.2f", $0)) }) {
                ed.updateTrack(index) { $0.duckAttack = attack }
            }
            SliderRow(title: localized("Fade back"), range: 0.1...3, step: 0.05, value: $release,
                      format: { localized("%@ s", String(format: "%.2f", $0)) }) {
                ed.updateTrack(index) { $0.duckRelease = release }
            }
        }
    }

    private func sync() {
        sensitivity = track.duckSensitivity * 100
        level = track.duckLevelPct
        attack = track.duckAttack
        release = track.duckRelease
    }
}

struct FxButton: View {
    let title: String
    let current: Int
    let onPick: (Int) -> Void
    @State private var open = false

    private let icons = ["ic_close", "ic_mic", "ic_volume", "ic_music", "ic_style"]

    var body: some View {
        Button {
            open = true
        } label: {
            HStack(spacing: 14) {
                MIcon(name: "ic_volume", size: 24, tint: Theme.accent)
                VStack(alignment: .leading, spacing: 2) {
                    MText(title, size: 15, bold: true)
                    MText(localized(AudioFxKind.names[current]), size: 12, color: Theme.text2)
                }
                Spacer(minLength: 0)
                MIcon(name: "ic_forward", size: 20, tint: Theme.text2)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .frame(minHeight: 60)
            .background(RoundedRectangle(cornerRadius: Metrics.radius).fill(Theme.surface2))
        }
        .buttonStyle(PressStyle())
        .sheet(isPresented: $open) {
            ActionSheetView(content: ActionSheetContent(title: localized("Sound processing"), actions: AudioFxKind.names.indices.map { k in
                SheetAction(icon: icons[k], title: localized(AudioFxKind.names[k]), subtitle: localized(AudioFxKind.descriptions[k]),
                            selected: k == current) { onPick(k) }
            }))
        }
    }
}
