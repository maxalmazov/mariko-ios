import SwiftUI
import UniformTypeIdentifiers

struct SoundPanel: View {
    @ObservedObject var ed: Editor
    @State private var importing = false
    @State private var origVol: Double = 100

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
        .onAppear { origVol = ed.project.origVolPct }
        // Undo moves the slider back too.
        .onChange(of: ed.project.origVolPct) { _, v in origVol = v }
    }

    // MARK: - Recording

    private var recording: some View {
        VStack(alignment: .leading, spacing: 6) {
            MText(ed.recordingPaused ? localized("Recording paused") : localized("Recording the voice…"), size: TextSize.secondary,
                  color: ed.recordingPaused ? Theme.text2 : Theme.accent, bold: true)
            SwiftUI.TimelineView(.periodic(from: .now, by: 0.1)) { _ in
                Text(verbatim: TimeFmt.precise(ed.recordingTime))
                    .font(AppFont.brand(TextSize.logo))
                    .foregroundStyle(Theme.text)
                    .monospacedDigit()
            }
            FlowLayout(spacing: 8) {
                SecondaryButton(icon: ed.recordingPaused ? "ic_record" : "ic_pause",
                           label: ed.recordingPaused ? localized("Continue") : localized("Pause")) {
                    if ed.recordingPaused { ed.resumeRecording() } else { ed.pauseRecording() }
                }
                .fixedSize()
                SecondaryButton(icon: "ic_stop", label: localized("Done")) { ed.stopRecording() }.fixedSize()
                SecondaryButton(icon: "ic_close", label: localized("Cancel"), danger: true) { ed.abortRecording() }.fixedSize()
            }
            MText(localized("The video plays without sound so the microphone does not record it. Recording starts where the playhead was."),
                  size: TextSize.caption, color: Theme.text2)
                .padding(.top, 4)
        }
    }

    // MARK: - Main content

    @ViewBuilder private var content: some View {
        let selected = ed.selectedAudio.flatMap { ed.project.audios.indices.contains($0) ? $0 : nil }
        if let i = selected { TrackActions(ed: ed, index: i) }
        if !ed.project.audios.isEmpty {
            SectionLabel(text: localized("Tracks"))
            ForEach(ed.project.audios.indices, id: \.self) { i in trackRow(i) }
            if selected == nil {
                MText(localized("Select a track to set it up."), size: TextSize.secondary, color: Theme.text2)
            }
        }
        SectionLabel(text: localized("Add"))
        ActionGrid(actions: [
            ContextAction(id: "music", icon: "ic_music", label: localized("Music from a file")) {
                #if DEBUG
                if let url = DebugMedia.files(.audio)?.first {
                    ed.addMusic(from: url)
                    return
                }
                #endif
                importing = true
            },
            ContextAction(id: "voice", icon: "ic_mic", label: localized("Record voice")) { ed.startRecording() },
        ])
        SectionLabel(text: localized("The video's own sound"))
        SliderRow(title: localized("Volume"), range: 0...200, value: $origVol, format: { "\(Int($0))%" }) {
            ed.setOrigVolume(origVol)
            ed.rebuild()
        }
        SoundProcessingRow(title: localized("Video sound processing"), current: ed.project.videoFx) { ed.open(.videoProcessing) }
            .padding(.top, 4)
        SecondaryButton(icon: "ic_volume", label: localized("Equalizer and noise")) { ed.open(.videoSound) }
        SecondaryButton(icon: "ic_check", label: localized("Check the sound")) { ed.checkSound() }
            .accessibilityHint(localized("Looks for noise, quiet speech, distortion and uneven loudness"))
        if ed.project.audios.isEmpty {
            MText(localized("Added tracks appear on the timeline under the video. To move a track, select it and drag it."),
                  size: TextSize.secondary, color: Theme.text2)
                .padding(.top, 8)
        }
    }

    /// The selected track is framed and checked; a second tap leaves it.
    private func trackRow(_ i: Int) -> some View {
        let a = ed.project.audios[i]
        let sel = ed.selectedAudio == i
        return ListRow(icon: a.voice ? "ic_mic" : "ic_music", title: a.name,
                       subtitle: localized("from %@ · %@ · %d%%", TimeFmt.tenths(a.start), TimeFmt.clock(a.duration), Int(a.volPct))
                           + (a.loop ? " · " + localized("repeat") : ""),
                       selected: sel) { ed.selectedAudio = sel ? nil : i }
        .padding(.top, 4)
    }
}

/// The selected music or voice with its actions.
private struct TrackActions: View {
    @ObservedObject var ed: Editor
    let index: Int

    var body: some View {
        let a = ed.project.audios[index]
        SelectedLine(text: localized("%@ · from %@ to %@", a.name, TimeFmt.precise(a.start), TimeFmt.precise(min(ed.total, a.end(total: ed.total)))))
        ObjectActions(kind: a.voice ? .voice : .music) { tile($0, a) }
    }

    private func tile(_ action: ObjectAction, _ a: AudioTrack) -> ContextAction {
        let i = index
        switch action {
        case .split: return action.tile { ed.splitTrack(i) }
        case .start: return action.tile { ed.updateTrack(i) { $0.start = min(ed.pos, max(0, ed.total - 0.2)) } }
        case .duplicate: return action.tile { ed.duplicateTrack(i) }
        case .volume: return action.tile(value: "\(Int(a.volPct))%") { ed.open(.trackVolume(i)) }
        case .processing: return action.tile(isOn: a.fx != 0 || a.eq != EQ() || a.noiseReduction > 0.01) { ed.open(.trackProcessing(i)) }
        case .points: return action.tile(isOn: !a.volumeKeys.isEmpty) { ed.open(.trackPoints(i)) }
        case .delete: return action.tile { ed.deleteTrack(i) }
        case .fades: return action.tile(isOn: a.fadeIn > 0.01 || a.fadeOut > 0.01) { ed.open(.trackFades(i)) }
        case .duck: return action.tile(isOn: a.duck) { ed.open(.trackDucking(i)) }
        case .playback: return action.tile(isOn: a.loop || a.muteVideo) { ed.open(.trackPlayback(i)) }
        case .trackSubtitles: return action.tile(isOn: !a.cues.isEmpty) { ed.open(.trackSubtitles(i)) }
        default:
            assertionFailure("\(action) does not belong to a track")
            return action.tile(isEnabled: false) {}
        }
    }
}

// MARK: - Tools of a track

struct TrackVolumeControls: View {
    @ObservedObject var ed: Editor
    let index: Int
    @State private var volume: Double = 100

    var body: some View {
        if let a = ed.project.audios[safe: index] {
            SliderRow(title: localized("Track volume"), range: 0...200, value: $volume, format: { "\(Int($0))%" }) {
                ed.updateTrack(index) { $0.volPct = volume }
            }
            .onAppear { volume = a.volPct }
            .onChange(of: a.volPct) { _, now in volume = now }
        }
    }
}

struct TrackPlaybackControls: View {
    @ObservedObject var ed: Editor
    let index: Int

    var body: some View {
        if let a = ed.project.audios[safe: index] {
            VStack(alignment: .leading, spacing: 8) {
                SwitchRow(title: localized("Repeat until the end of the video"), subtitle: localized("After the track ends"),
                          isOn: Binding(get: { a.loop }, set: { v in ed.updateTrack(index) { $0.loop = v } }))
                SwitchRow(title: localized("Mute the video sound"), subtitle: localized("While this track plays"),
                          isOn: Binding(get: { a.muteVideo }, set: { v in ed.updateTrack(index) { $0.muteVideo = v } }))
                MText(a.loop ? localized("The track loops until the end of the video.")
                      : (a.muteVideo ? localized("While the track plays, the video sound is off; when it ends, the video sound comes back.")
                         : localized("The track plays over the video sound, once.")), size: TextSize.caption, color: Theme.text2)
            }
        }
    }
}

/// Subtitles made from the speech of a track.
struct TrackSubtitleControls: View {
    @ObservedObject var ed: Editor
    let index: Int

    var body: some View {
        if let a = ed.project.audios[safe: index] {
            VStack(alignment: .leading, spacing: 8) {
                ActionGrid(actions: [
                    ContextAction(id: "tracksubs", icon: "ic_mic", label: localized(a.cues.isEmpty ? "Create from speech" : "Create again")) { ed.recognizeTrack(index) },
                    ContextAction(id: "cleartracksubs", icon: "ic_delete", label: localized("Remove"), danger: true, enabled: !a.cues.isEmpty) {
                        ed.updateTrack(index, rebuildPlayer: false) { $0.cues.removeAll(); $0.subs = false }
                    },
                ])
                if !a.cues.isEmpty {
                    MText(localized("Where this track plays, show the subtitles of:"), size: TextSize.secondary, color: Theme.text2)
                    Segmented(names: [localized("Track"), localized("Video")], selected: a.subs ? 0 : 1) { k in
                        ed.updateTrack(index, rebuildPlayer: false) { $0.subs = k == 0 }
                    }
                    MText(a.subs ? localized("The video subtitles are hidden in these places. Edit the text in the \"Subtitles\" tab.")
                          : localized("The track subtitles are kept, but the video subtitles are shown now."), size: TextSize.caption, color: Theme.text2)
                }
            }
        }
    }
}

/// Ducking settings of a music track.
struct TrackDuckingControls: View {
    @ObservedObject var ed: Editor
    let index: Int

    var body: some View {
        if let a = ed.project.audios[safe: index] {
            VStack(alignment: .leading, spacing: 8) {
                SwitchRow(title: localized("Quieter under speech"), subtitle: localized("Lowers the music while someone speaks"),
                          isOn: Binding(get: { a.duck }, set: { v in ed.updateTrack(index) { $0.duck = v } }))
                if a.duck {
                    DuckingSliders(ed: ed, index: index, track: a)
                    MText(Ducking.speechIntervals(in: ed.project).isEmpty
                          ? localized("No speech yet: create subtitles first. Without subtitles the music is not changed.")
                          : localized("Speech is taken from the video subtitles and voice recordings; edit the subtitles and the music follows."),
                          size: TextSize.caption, color: Theme.text2)
                }
            }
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
            Chip(label: localized("Fine-tune"), selected: fine) { withAnimation { fine.toggle() } }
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
                      format: { localized("%@ s", TimeFmt.decimal($0, places: 2)) }) {
                ed.updateTrack(index) { $0.duckAttack = attack }
            }
            SliderRow(title: localized("Fade back"), range: 0.1...3, step: 0.05, value: $release,
                      format: { localized("%@ s", TimeFmt.decimal($0, places: 2)) }) {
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

/// Shows the current processing and opens the list of them.
struct SoundProcessingRow: View {
    let title: String
    let current: Int
    let onOpen: () -> Void

    var body: some View {
        ListRow(icon: "ic_volume", title: title, subtitle: localized(AudioFxKind.names[current]), trailing: "ic_forward", action: onOpen)
    }
}

/// The kinds of sound processing; the chosen one is heard at once.
struct SoundProcessingChoices: View {
    let current: Int
    let onPick: (Int) -> Void

    private let icons = ["ic_close", "ic_mic", "ic_volume", "ic_music", "ic_style"]

    var body: some View {
        VStack(spacing: Metrics.gap) {
            ForEach(AudioFxKind.names.indices, id: \.self) { k in
                ListRow(icon: icons[k], title: localized(AudioFxKind.names[k]), subtitle: localized(AudioFxKind.descriptions[k]), selected: k == current) { onPick(k) }
            }
        }
    }
}
