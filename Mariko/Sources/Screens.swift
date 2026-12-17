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
                VStack(spacing: 8) {
                    if items.isEmpty {
                        MText(localized("No saved projects yet. A project saves itself as soon as you add a video."), size: 13, color: Theme.text2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 12)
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
        .alert(localized("Delete this project?"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button(localized("Delete"), role: .destructive) {
                if let d = deleting { ed.deleteProject(d.id) }
                deleting = nil
                reload()
            }
            Button(localized("Cancel"), role: .cancel) { deleting = nil }
        } message: {
            Text(verbatim: localized("The video files on the phone are not deleted, only the editing is lost."))
        }
    }

    private func reload() {
        items = ProjectStore.list()
    }

    private func row(_ i: ProjectStore.Info) -> some View {
        let isCur = i.id == ed.project.id
        let parts = i.clips == 1 ? localized("1 part") : localized("%d parts", i.clips)
        let sub = (isCur ? localized("Open") + " · " : "") + parts + " · " + TimeFmt.clock(i.total) + " · " + Self.dateFmt.string(from: i.savedAt)
        return HStack(spacing: 0) {
            Group {
                if let img = UIImage(contentsOfFile: i.thumb.path) {
                    Image(uiImage: img).resizable().scaledToFill()
                } else {
                    Theme.bg
                }
            }
            .frame(width: 84, height: 56)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .padding(.trailing, 12)
            VStack(alignment: .leading, spacing: 2) {
                MText(i.name, size: 15, bold: true).lineLimit(1)
                MText(sub, size: 12, color: isCur ? Theme.accent : Theme.text2).lineLimit(1)
            }
            Spacer(minLength: 0)
            IconButton(icon: "ic_text", tint: Theme.text2) {
                newName = i.name
                renaming = i
            }
            IconButton(icon: "ic_delete", tint: Theme.danger) { deleting = i }
        }
        .padding(.leading, 10)
        .padding(.trailing, 4)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 18).fill(isCur ? Theme.surface2 : Theme.surface))
        .contentShape(Rectangle())
        .onTapGesture {
            if !isCur { ed.openProject(i.id) }
            dismiss()
        }
    }
}

// MARK: - Export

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

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            MText(localized("Save video"), size: 20, bold: true).padding(.bottom, 14)
            MText(localized("Quality"), size: 13, color: Theme.text2)
            FlowLayout(spacing: 8) {
                ForEach(qualityNames.indices, id: \.self) { i in Chip(label: qualityNames[i], selected: q == i) { q = i } }
            }
            .padding(.top, 6)
            .padding(.bottom, 12)
            MText(localized("Frames per second"), size: 13, color: Theme.text2)
            FlowLayout(spacing: 8) {
                ForEach(fpsValues.indices, id: \.self) { i in Chip(label: localized("%d fps", fpsValues[i]), selected: f == i) { f = i } }
            }
            .padding(.top, 6)
            .padding(.bottom, 12)
            MText(localized("Frame format"), size: 13, color: Theme.text2)
            FlowLayout(spacing: 6) {
                ForEach(OutputSpec.aspectLabels.indices, id: \.self) { i in
                    Chip(label: localized(OutputSpec.aspectLabels[i]), selected: a == i) { a = i }
                }
            }
            .padding(.top, 6)
            .padding(.bottom, 12)
            MText(localized("Compression"), size: 13, color: Theme.text2)
            FlowLayout(spacing: 8) {
                ForEach(Exporter.compressionNames.indices, id: \.self) { i in
                    Chip(label: localized(Exporter.compressionNames[i]), selected: c == i) { c = i }
                }
            }
            .padding(.top, 6)
            .padding(.bottom, 12)
            MText(localized("Codec"), size: 13, color: Theme.text2)
            FlowLayout(spacing: 8) {
                Chip(label: "H.264", selected: codec == .h264) { codec = .h264 }
                Chip(label: "HEVC (H.265)", selected: codec == .hevc) { codec = .hevc }
                    .disabled(!Exporter.isHEVCSupported)
                    .opacity(Exporter.isHEVCSupported ? 1 : 0.4)
            }
            .padding(.top, 6)
            MText(Exporter.isHEVCSupported
                  ? localized("HEVC: usually a smaller file at the same quality; some older players and sites do not open it.")
                  : localized("This iPhone cannot encode HEVC."), size: 11, color: Theme.text2)
                .padding(.bottom, 12)
            MText(localized("Subtitles"), size: 13, color: Theme.text2)
            FlowLayout(spacing: 8) {
                ForEach(ExportOptions.Subtitles.allCases, id: \.self) { m in
                    Chip(label: localized(subtitleNames[m.rawValue]), selected: subtitles == m) { subtitles = m }
                }
            }
            .padding(.top, 6)
            if subtitles.addsTrack {
                MText(localized("A separate track can be turned on and off in the player (Photos, QuickTime, VLC). Language of the track:"),
                      size: 11, color: Theme.text2)
                FlowLayout(spacing: 6) {
                    ForEach(languages, id: \.0) { l in
                        Chip(label: localized(l.1), selected: language == l.0, size: 13, height: 34) { language = l.0 }
                    }
                }
                .padding(.top, 4)
            }
            Spacer().frame(height: 10)
            if let first = ed.project.clips.first {
                let s = OutputSpec.size(dispW: first.effW, dispH: first.effH, index: a, quality: qualities[q])
                let bytes = Exporter.estimatedBytes(size: s, fps: fpsValues[f], compression: c, duration: ed.total) * (codec == .hevc ? 65 : 100) / 100
                MText(localized("Result: %d×%d, %d fps, %@", Int(s.width), Int(s.height), fpsValues[f], TimeFmt.clock(ed.total))
                      + "\n" + localized("File: about %@", VideoImporter.byteString(bytes))
                      + (q >= 2 ? "\n" + localized("This is heavy for a phone: slower and a bigger file.") : ""),
                      size: 12, color: Theme.text2)
            }
            Spacer(minLength: 16)
            HStack(spacing: 10) {
                Chip(label: localized("Cancel")) { dismiss() }
                PrimaryButton(label: localized("Save"), fullWidth: true) {
                    dismiss()
                    ed.export(options: ExportOptions(quality: qualities[q], fps: fpsValues[f], compression: c, codec: codec,
                                                     subtitles: subtitles, subtitleLanguage: language), aspect: a)
                }
            }
        }
        .padding(20)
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
}



