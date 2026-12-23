import SwiftUI

// MARK: - Projects

struct ProjectsView: View {
    @ObservedObject var ed: Editor
    @Environment(\.dismiss) private var dismiss
    @State private var items: [ProjectStore.Info] = []
    @State private var renaming: ProjectStore.Info?
    @State private var newName = ""
    @State private var deleting: ProjectStore.Info?

    private static let dateFmt: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ru_RU")
        f.dateFormat = "d MMM, HH:mm"
        return f
    }()

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                IconButton(icon: "ic_close") { dismiss() }
                MText(localized("Projects"), size: 20, bold: true)
                Spacer()
            }
            .padding(.leading, 4)
            .padding(.trailing, 14)
            .frame(height: 56)
            HStack(spacing: 8) {
                PrimaryButton(label: localized("New project"), fullWidth: true) {
                    ed.newProject()
                    dismiss()
                }
                ActionChip(icon: "ic_save", label: localized("Save")) {
                    ed.saveNow()
                    ed.showToast(ed.project.clips.isEmpty ? localized("Nothing to save: the project is empty") : localized("Project saved"))
                    reload()
                }
                .fixedSize()
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
            ScrollView {
                VStack(spacing: Metrics.gap) {
                    if items.isEmpty {
                        emptyState
                    }
                    ForEach(items) { i in row(i) }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
            }
        }
        .background(Theme.bg.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .onAppear(perform: reload)
        .alert(localized("Project name"), isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField(localized("Name"), text: $newName)
            Button(localized("Save")) {
                if let r = renaming { ed.renameProject(r.id, to: newName) }
                renaming = nil
                reload()
            }
            Button(localized("Cancel"), role: .cancel) { renaming = nil }
        }
        .alert(deleting.map { localized("Delete «%@»?", $0.name) } ?? localized("Delete this project?"),
               isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button(localized("Delete"), role: .destructive) {
                if let d = deleting { ed.deleteProject(d.id) }
                deleting = nil
                reload()
            }
            Button(localized("Cancel"), role: .cancel) { deleting = nil }
        } message: {
            Text(verbatim: localized("The editing of this project is deleted and cannot be undone. Videos in Photos and already saved results stay.")
                 + (deleting?.id == ed.project.id ? "\n" + localized("It is open now: an empty project opens instead.") : ""))
        }
    }

    private func reload() {
        items = ProjectStore.list()
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image("Logo").resizable().scaledToFit().frame(width: 64, height: 64).opacity(0.9)
                .accessibilityHidden(true)
            MText(localized("No projects yet"), size: 17, bold: true)
            MText(localized("A project saves itself as soon as you add a video. Start with \"New project\"."), size: 13, color: Theme.text2)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
        .padding(.horizontal, 20)
    }

    /// One card per project: a large preview with its length, the name, parts and the save time;
    /// the open project is marked by an outline and a badge; rename and delete live in the "…" menu.
    private func row(_ i: ProjectStore.Info) -> some View {
        let isCur = i.id == ed.project.id
        let parts = i.clips == 1 ? localized("1 part") : localized("%d parts", i.clips)
        return HStack(spacing: 12) {
            ZStack(alignment: .bottomTrailing) {
                Group {
                    if let img = UIImage(contentsOfFile: i.thumb.path) {
                        Image(uiImage: img).resizable().scaledToFill()
                    } else {
                        ZStack {
                            Theme.surface2
                            MIcon(name: "ic_video", size: 26, tint: Theme.text2)
                        }
                    }
                }
                .frame(width: 104, height: 66)
                .clipShape(RoundedRectangle(cornerRadius: Metrics.radiusSmall))
                Text(verbatim: TimeFmt.clock(i.total))
                    .font(AppFont.semibold(11))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(.black.opacity(0.6)))
                    .padding(4)
            }
            VStack(alignment: .leading, spacing: 4) {
                MText(i.name, size: 15, bold: true).lineLimit(2)
                MText(parts + " · " + Self.dateFmt.string(from: i.savedAt), size: 12, color: Theme.text2).lineLimit(1)
                if isCur {
                    Text(verbatim: localized("Open now"))
                        .font(AppFont.semibold(11))
                        .foregroundStyle(Theme.onAccent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Theme.accent))
                }
            }
            Spacer(minLength: 0)
            Menu {
                Button {
                    newName = i.name
                    renaming = i
                } label: { Label(localized("Rename"), systemImage: "pencil") }
                Button(role: .destructive) { deleting = i } label: { Label(localized("Delete"), systemImage: "trash") }
            } label: {
                MIcon(name: "ic_more", size: 22, tint: Theme.text2)
                    .frame(width: Metrics.touch, height: Metrics.touch)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(localized("Project actions: %@", i.name))
        }
        .padding(.leading, 10)
        .padding(.trailing, 2)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: Metrics.radius + 2).fill(isCur ? Theme.surface2 : Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: Metrics.radius + 2).stroke(isCur ? Theme.accent : .clear, lineWidth: 1.5))
        .contentShape(Rectangle())
        .onTapGesture {
            if !isCur { ed.openProject(i.id) }
            dismiss()
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(i.name + ", " + parts + ", " + TimeFmt.clock(i.total) + (isCur ? ", " + localized("Open now") : ""))
        .accessibilityHint(isCur ? localized("Double tap to go back to the editor") : localized("Double tap to open"))
        .accessibilityAddTraits(.isButton)
        .contextMenu {
            Button {
                newName = i.name
                renaming = i
            } label: { Label(localized("Rename"), systemImage: "pencil") }
            Button(role: .destructive) { deleting = i } label: { Label(localized("Delete"), systemImage: "trash") }
        }
    }
}

// MARK: - Export

/// Ready-made export settings. Each maps to existing options only; anything can be changed afterwards.
struct ExportPreset: Equatable {
    let name: String
    let note: String
    /// Indexes into the sheet's quality, fps and compression lists.
    let quality: Int
    let fps: Int
    let compression: Int
    let prefersHEVC: Bool

    static let all = [
        ExportPreset(name: "Social", note: "1080p, 30 fps, H.264: opens everywhere", quality: 1, fps: 1, compression: 1, prefersHEVC: false),
        ExportPreset(name: "High quality", note: "4K, 30 fps, best picture", quality: 3, fps: 1, compression: 2, prefersHEVC: true),
        ExportPreset(name: "Small size", note: "720p, 30 fps, smaller file", quality: 0, fps: 1, compression: 0, prefersHEVC: true),
    ]
}

struct ExportSheet: View {
    @ObservedObject var ed: Editor
    @Environment(\.dismiss) private var dismiss
    @State private var q = 1
    @State private var f = 1
    @State private var a = 0
    @State private var c = 1
    @State private var codec = ExportOptions.Codec.h264
    @State private var subtitles = ExportOptions.Subtitles.burned
    @State private var language = "ru-RU"

    private let languages = [("ru-RU", "Russian"), ("uk-UA", "Ukrainian"), ("en-US", "English"), ("de-DE", "German")]
    private let subtitleNames = ["No subtitles", "Burned into the picture", "Separate track", "Both"]

    private let qualities = [720, 1080, 1440, 2160]
    private let qualityNames = ["720p", "1080p", "2K", "4K"]
    private let fpsValues = [24, 30, 60]

    /// The preset the current settings match, if any.
    private var currentPreset: Int? {
        ExportPreset.all.firstIndex { p in
            p.quality == q && p.fps == f && p.compression == c && codec == (p.prefersHEVC && Exporter.isHEVCSupported ? .hevc : .h264)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                MText(localized("Save video"), size: TextSize.screenTitle, bold: true)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                IconButton(icon: "ic_close", label: localized("Cancel")) { dismiss() }
            }
            .padding(.horizontal, 20)
            .padding(.top, 14)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    presets
                    section(localized("Basic settings")) {
                        label(localized("Quality"))
                        chips(qualityNames.indices.map { (qualityNames[$0], $0) }, selected: q) { q = $0 }
                        label(localized("Frames per second"))
                        chips(fpsValues.indices.map { (localized("%d fps", fpsValues[$0]), $0) }, selected: f) { f = $0 }
                        label(localized("Frame format"))
                        chips(OutputSpec.aspectLabels.indices.map { (localized(OutputSpec.aspectLabels[$0]), $0) }, selected: a) { a = $0 }
                    }
                    section(localized("Quality and size")) {
                        label(localized("Compression"))
                        chips(Exporter.compressionNames.indices.map { (localized(Exporter.compressionNames[$0]), $0) }, selected: c) { c = $0 }
                        label(localized("Codec"))
                        FlowLayout(spacing: 8) {
                            Chip(label: "H.264", selected: codec == .h264, size: 14, height: 40) { codec = .h264 }
                            Chip(label: "HEVC (H.265)", selected: codec == .hevc, size: 14, height: 40) { codec = .hevc }
                                .disabled(!Exporter.isHEVCSupported)
                        }
                        note(Exporter.isHEVCSupported
                             ? localized("HEVC: usually a smaller file at the same quality; some older players and sites do not open it.")
                             : localized("This iPhone cannot encode HEVC."))
                    }
                    section(localized("Subtitles")) {
                        chips(ExportOptions.Subtitles.allCases.map { (localized(subtitleNames[$0.rawValue]), $0.rawValue) },
                              selected: subtitles.rawValue) { subtitles = ExportOptions.Subtitles(rawValue: $0) ?? .burned }
                        if subtitles.addsTrack {
                            note(localized("A separate track can be turned on and off in the player (Photos, QuickTime, VLC). Language of the track:"))
                            chips(languages.indices.map { (localized(languages[$0].1), $0) },
                                  selected: languages.firstIndex { $0.0 == language } ?? 0) { language = languages[$0].0 }
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 12)
            }
            summaryBar
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface)
        .presentationDetents([.large])
        .presentationBackground(Theme.surface)
        .presentationDragIndicator(.visible)
        .preferredColorScheme(.dark)
        .onAppear {
            q = qualities.firstIndex(of: ed.project.quality) ?? 1
            f = fpsValues.firstIndex(of: ed.project.fps) ?? 1
            a = ed.project.aspectIdx
            c = ed.prefs.compression
            codec = Exporter.isHEVCSupported ? ed.prefs.codec : .h264
            subtitles = ed.project.subtitleExport
            language = languages.contains { $0.0 == ed.prefs.speechLocale } ? ed.prefs.speechLocale : "ru-RU"
        }
    }

    /// Three presets as equal cards; the one matching the settings is marked.
    private var presets: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionLabel(text: localized("Presets"))
            HStack(spacing: 8) {
                ForEach(ExportPreset.all.indices, id: \.self) { k in
                    let p = ExportPreset.all[k]
                    let on = currentPreset == k
                    Button {
                        withAnimation(.easeOut(duration: 0.15)) {
                            q = p.quality
                            f = p.fps
                            c = p.compression
                            codec = p.prefersHEVC && Exporter.isHEVCSupported ? .hevc : .h264
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            MText(localized(p.name), size: 14, color: on ? Theme.onAccent : Theme.text, bold: true)
                                .lineLimit(1)
                            MText(localized(p.note), size: 11, color: on ? Theme.onAccent.opacity(0.85) : Theme.text2)
                                .lineLimit(3)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, minHeight: 84, alignment: .topLeading)
                        .background(RoundedRectangle(cornerRadius: Metrics.radius).fill(on ? Theme.accent : Theme.surface2))
                    }
                    .buttonStyle(PressStyle())
                    .accessibilityAddTraits(on ? .isSelected : [])
                    .accessibilityHint(localized(p.note))
                }
            }
            note(localized("A preset fills in the settings below; you can change any of them."))
        }
    }

    /// Size, resolution and the Save button stay at the bottom while the settings scroll.
    private var summaryBar: some View {
        VStack(spacing: 10) {
            if let first = ed.project.clips.first {
                let s = OutputSpec.size(dispW: first.effW, dispH: first.effH, index: a, quality: qualities[q])
                let bytes = Exporter.estimatedBytes(size: s, fps: fpsValues[f], compression: c, duration: ed.total) * (codec == .hevc ? 65 : 100) / 100
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        MText(localized("About %@", VideoImporter.byteString(bytes)), size: 17, bold: true)
                        MText(localized("%d×%d · %d fps · %@", Int(s.width), Int(s.height), fpsValues[f], TimeFmt.clock(ed.total)),
                              size: 12, color: Theme.text2)
                    }
                    Spacer()
                }
                .accessibilityElement(children: .combine)
                if q >= 2 {
                    note(localized("This is heavy for a phone: slower and a bigger file."))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            ActionChip(icon: "ic_play", label: localized("Quick check in 480p")) {
                dismiss()
                let aspect = a, burned = subtitles.burns
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { ed.checkResult(aspect: aspect, burnsSubtitles: burned) }
            }
            .accessibilityHint(localized("Makes a small draft to watch before saving"))
            .accessibilityIdentifier("export.check")
            PrimaryButton(label: localized("Save"), fullWidth: true) {
                dismiss()
                ed.export(options: ExportOptions(quality: qualities[q], fps: fpsValues[f], compression: c, codec: codec,
                                                 subtitles: subtitles, subtitleLanguage: language), aspect: a)
            }
            .accessibilityIdentifier("export.save")
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 8)
        .background(Theme.surface.shadow(.drop(color: .black.opacity(0.35), radius: 8, y: -2)))
    }

    private func section<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionLabel(text: title).padding(.top, 8)
                .accessibilityAddTraits(.isHeader)
            content()
        }
    }

    private func label(_ t: String) -> some View {
        MText(t, size: TextSize.secondary, color: Theme.text2).padding(.top, 4)
    }

    private func note(_ t: String) -> some View {
        MText(t, size: TextSize.caption, color: Theme.text2).fixedSize(horizontal: false, vertical: true)
    }

    private func chips(_ items: [(String, Int)], selected: Int, _ pick: @escaping (Int) -> Void) -> some View {
        FlowLayout(spacing: 8) {
            ForEach(items.indices, id: \.self) { k in
                Chip(label: items[k].0, selected: selected == items[k].1, size: 14, height: 40) { pick(items[k].1) }
            }
        }
    }
}
