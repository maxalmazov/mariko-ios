import SwiftUI
import UniformTypeIdentifiers

struct SoundPanel: View {
    @ObservedObject var ed: Editor
    @State private var importing = false
    @State private var origVol: Double = 100
    @State private var trackVol: Double = 100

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
    }

    private func syncTrackVol() {
        if let i = ed.selectedAudio, ed.project.audios.indices.contains(i) { trackVol = ed.project.audios[i].volPct }
    }

    // MARK: - Recording

    private var recording: some View {
        VStack(alignment: .leading, spacing: 6) {
            MText(ed.recordingPaused ? L("Recording paused") : L("Recording the voice…"), size: 13,
                  color: ed.recordingPaused ? Theme.text2 : Theme.accent, bold: true)
            SwiftUI.TimelineView(.periodic(from: .now, by: 0.1)) { _ in
                Text(verbatim: TimeFmt.precise(ed.recordingTime))
                    .font(AppFont.brand(30))
                    .foregroundStyle(Theme.text)
                    .monospacedDigit()
            }
            FlowLayout(spacing: 8) {
                ActionChip(icon: ed.recordingPaused ? "ic_record" : "ic_pause",
                           label: ed.recordingPaused ? L("Continue") : L("Pause")) {
                    if ed.recordingPaused { ed.resumeRecording() } else { ed.pauseRecording() }
                }
                .fixedSize()
                ActionChip(icon: "ic_stop", label: L("Done")) { ed.stopRecording() }.fixedSize()
                ActionChip(icon: "ic_close", label: L("Cancel"), danger: true) { ed.abortRecording() }.fixedSize()
            }
            MText(L("The video plays without sound so the microphone does not record it. Recording starts where the playhead was."),
                  size: 11, color: Theme.text2)
                .padding(.top, 4)
        }
    }

    // MARK: - Main content

    @ViewBuilder private var content: some View {
        SectionLabel(text: L("Add"))
        HStack(spacing: 8) {
            BigAction(icon: "ic_music", label: L("Music from a file")) { importing = true }
            BigAction(icon: "ic_mic", label: L("Record voice")) { ed.startRecording() }
        }
        SectionLabel(text: L("The video's own sound"))
        SliderRow(title: L("Volume"), range: 0...200, value: $origVol, format: { "\(Int($0))%" }) {
            ed.setOrigVolume(origVol)
            ed.rebuild()
        }
        FxButton(title: L("Video sound processing"), current: ed.project.videoFx) { k in ed.setVideoFx(k) }
            .padding(.top, 4)
        if ed.project.audios.isEmpty {
            MText(L("Added tracks appear on the timeline under the video. To move a track, select it and drag it."),
                  size: 12, color: Theme.text2)
                .padding(.top, 8)
        } else {
            SectionLabel(text: L("Tracks"))
            ForEach(ed.project.audios.indices, id: \.self) { i in trackCard(i) }
            if let i = ed.selectedAudio, ed.project.audios.indices.contains(i) {
                selectedTrack(i)
            } else {
                MText(L("Select a track to set it up."), size: 12, color: Theme.text2).padding(.top, 6)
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
                    MText(L("from %@ · %@ · %d%%", TimeFmt.tenths(a.start), TimeFmt.clock(a.duration), Int(a.volPct))
                          + (a.loop ? " · " + L("repeat") : ""), size: 12, color: Theme.text2)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                if sel { MIcon(name: "ic_check", size: 22, tint: Theme.accent) }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: 16).fill(Theme.surface2))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(sel ? Theme.accent : .clear, lineWidth: 2))
        }
        .buttonStyle(PressStyle())
        .padding(.top, 4)
    }

    @ViewBuilder private func selectedTrack(_ i: Int) -> some View {
        let a = ed.project.audios[i]
        SectionLabel(text: L("Selected: %@", a.name.count > 18 ? String(a.name.prefix(17)) + "…" : a.name))
        SliderRow(title: L("Track volume"), range: 0...200, value: $trackVol, format: { "\(Int($0))%" }) {
            ed.updateTrack(i) { $0.volPct = trackVol }
        }
        FxButton(title: L("Track sound processing"), current: a.fx) { k in ed.updateTrack(i) { $0.fx = k } }
            .padding(.top, 4)
        SwitchRow(title: L("Mute the video sound"), subtitle: L("While this track plays"),
                  isOn: Binding(get: { a.muteVideo }, set: { v in ed.updateTrack(i) { $0.muteVideo = v } }))
            .padding(.top, 4)
        SwitchRow(title: L("Repeat until the end of the video"), subtitle: L("After the track ends"),
                  isOn: Binding(get: { a.loop }, set: { v in ed.updateTrack(i) { $0.loop = v } }))
        MText(a.loop ? L("The track loops until the end of the video.")
              : (a.muteVideo ? L("While the track plays, the video sound is off; when it ends, the video sound comes back.")
                 : L("The track plays over the video sound, once.")), size: 11, color: Theme.text2)
        HStack(spacing: 8) {
            BigAction(icon: "ic_back", label: L("Start at the playhead")) {
                ed.updateTrack(i) { $0.start = min(ed.pos, max(0, ed.total - 0.2)) }
            }
            BigAction(icon: "ic_delete", label: L("Delete track"), danger: true) { ed.deleteTrack(i) }
        }
        .padding(.top, 6)

        SectionLabel(text: L("Track subtitles"))
        HStack(spacing: 8) {
            BigAction(icon: "ic_mic", label: a.cues.isEmpty ? L("Create from speech") : L("Create again")) { ed.recognizeTrack(i) }
            if !a.cues.isEmpty {
                BigAction(icon: "ic_close", label: L("Remove"), danger: true) {
                    ed.updateTrack(i, rebuildPlayer: false) { $0.cues.removeAll(); $0.subs = false }
                }
            }
        }
        if !a.cues.isEmpty {
            MText(L("Where this track plays, show the subtitles of:"), size: 12, color: Theme.text2).padding(.top, 6)
            Segmented(names: [L("Track"), L("Video")], selected: a.subs ? 0 : 1) { k in
                ed.updateTrack(i, rebuildPlayer: false) { $0.subs = k == 0 }
            }
            MText(a.subs ? L("The video subtitles are hidden in these places. Edit the text in the \"Subtitles\" tab.")
                  : L("The track subtitles are kept, but the video subtitles are shown now."), size: 11, color: Theme.text2)
        }
    }
}

/// Sound processing button: shows the current mode, opens a sheet on tap.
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
                    MText(L(AudioFxKind.names[current]), size: 12, color: Theme.text2)
                }
                Spacer(minLength: 0)
                MIcon(name: "ic_forward", size: 20, tint: Theme.text2)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .frame(minHeight: 60)
            .background(RoundedRectangle(cornerRadius: 16).fill(Theme.surface2))
        }
        .buttonStyle(PressStyle())
        .sheet(isPresented: $open) {
            ActionSheetView(content: ActionSheetContent(title: L("Sound processing"), actions: AudioFxKind.names.indices.map { k in
                SheetAction(icon: icons[k], title: L(AudioFxKind.names[k]), subtitle: L(AudioFxKind.descriptions[k]),
                            selected: k == current) { onPick(k) }
            }))
        }
    }
}
