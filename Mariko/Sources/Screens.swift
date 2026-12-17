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
                MText(L("Projects"), size: 20, bold: true)
                Spacer()
            }
            .padding(.leading, 4)
            .padding(.trailing, 14)
            .frame(height: 56)
            HStack(spacing: 8) {
                PrimaryButton(label: L("New project"), fullWidth: true) {
                    ed.newProject()
                    dismiss()
                }
                ActionChip(icon: "ic_save", label: L("Save")) {
                    ed.saveNow()
                    ed.showToast(ed.project.clips.isEmpty ? L("Nothing to save: the project is empty") : L("Project saved"))
                    reload()
                }
                .fixedSize()
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
            ScrollView {
                VStack(spacing: 8) {
                    if items.isEmpty {
                        MText(L("No saved projects yet. A project saves itself as soon as you add a video."), size: 13, color: Theme.text2)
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
        .alert(L("Project name"), isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField(L("Name"), text: $newName)
            Button(L("Save")) {
                if let r = renaming { ed.renameProject(r.id, to: newName) }
                renaming = nil
                reload()
            }
            Button(L("Cancel"), role: .cancel) { renaming = nil }
        }
        .alert(L("Delete this project?"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button(L("Delete"), role: .destructive) {
                if let d = deleting { ed.deleteProject(d.id) }
                deleting = nil
                reload()
            }
            Button(L("Cancel"), role: .cancel) { deleting = nil }
        } message: {
            Text(verbatim: L("The video files on the phone are not deleted, only the editing is lost."))
        }
    }

    private func reload() {
        items = ProjectStore.list()
    }

    private func row(_ i: ProjectStore.Info) -> some View {
        let isCur = i.id == ed.project.id
        let parts = i.clips == 1 ? L("1 part") : L("%d parts", i.clips)
        let sub = (isCur ? L("Open") + " · " : "") + parts + " · " + TimeFmt.clock(i.total) + " · " + Self.dateFmt.string(from: i.savedAt)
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

    private let qualities = [720, 1080, 1440, 2160]
    private let qualityNames = ["720p", "1080p", "2K", "4K"]
    private let fpsValues = [24, 30, 60]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            MText(L("Save video"), size: 20, bold: true).padding(.bottom, 14)
            MText(L("Quality"), size: 13, color: Theme.text2)
            FlowLayout(spacing: 8) {
                ForEach(qualityNames.indices, id: \.self) { i in Chip(label: qualityNames[i], selected: q == i) { q = i } }
            }
            .padding(.top, 6)
            .padding(.bottom, 12)
            MText(L("Frames per second"), size: 13, color: Theme.text2)
            FlowLayout(spacing: 8) {
                ForEach(fpsValues.indices, id: \.self) { i in Chip(label: L("%d fps", fpsValues[i]), selected: f == i) { f = i } }
            }
            .padding(.top, 6)
            .padding(.bottom, 12)
            MText(L("Frame format"), size: 13, color: Theme.text2)
            FlowLayout(spacing: 6) {
                ForEach(OutputSpec.aspectLabels.indices, id: \.self) { i in
                    Chip(label: L(OutputSpec.aspectLabels[i]), selected: a == i) { a = i }
                }
            }
            .padding(.top, 6)
            .padding(.bottom, 10)
            if let first = ed.project.clips.first {
                let s = OutputSpec.size(dispW: first.effW, dispH: first.effH, index: a, quality: qualities[q])
                MText(L("Result: %d×%d, %d fps, %@", Int(s.width), Int(s.height), fpsValues[f], TimeFmt.clock(ed.total))
                      + (q >= 2 ? "\n" + L("This is heavy for a phone: slower and a bigger file.") : ""),
                      size: 12, color: Theme.text2)
            }
            Spacer(minLength: 16)
            HStack(spacing: 10) {
                Chip(label: L("Cancel")) { dismiss() }
                PrimaryButton(label: L("Save"), fullWidth: true) {
                    dismiss()
                    ed.export(quality: qualities[q], fps: fpsValues[f], aspect: a)
                }
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface)
        .presentationDetents([.medium, .large])
        .presentationBackground(Theme.surface)
        .presentationDragIndicator(.visible)
        .preferredColorScheme(.dark)
        .onAppear {
            q = qualities.firstIndex(of: ed.project.quality) ?? 1
            f = fpsValues.firstIndex(of: ed.project.fps) ?? 1
            a = ed.project.aspectIdx
        }
    }
}

// MARK: - Settings

struct SettingsView: View {
    @ObservedObject var ed: Editor
    @Environment(\.dismiss) private var dismiss
    @State private var confirmDelete = false
    @AppStorage(Theme.themeKey) private var themeIndex = 0

    private var modelCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                MIcon(name: "ic_download", size: 24, tint: ed.modelInstalled ? Theme.accent : Theme.text2)
                VStack(alignment: .leading, spacing: 2) {
                    MText(L("GigaAM model"), size: 15, bold: true)
                    MText(ed.modelInstalled
                          ? L("Downloaded · %d MB", Int(ModelStore.installedBytes / 1_000_000))
                          : L("Not downloaded · about 225 MB, once"), size: 12, color: Theme.text2)
                }
                Spacer(minLength: 0)
            }
            if ed.modelInstalled {
                ActionChip(icon: "ic_delete", label: L("Delete the model"), danger: true) { confirmDelete = true }
                    .fixedSize()
            } else {
                PrimaryButton(label: L("Download the model"), height: 46) {
                    dismiss()
                    ed.downloadModel()
                }
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 16).fill(Theme.surface2))
        .alert(L("Delete the GigaAM model?"), isPresented: $confirmDelete) {
            Button(L("Delete"), role: .destructive) { ed.deleteModel() }
            Button(L("Cancel"), role: .cancel) {}
        } message: {
            Text(verbatim: L("It can be downloaded again at any time."))
        }
    }

    private let locales = [("ru-RU", "Russian"), ("uk-UA", "Ukrainian"), ("en-US", "English"), ("de-DE", "German")]

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                IconButton(icon: "ic_close") { dismiss() }
                MText(L("Settings"), size: 20, bold: true)
                Spacer()
            }
            .padding(.leading, 4)
            .frame(height: 56)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    SectionLabel(text: L("Speech recognition"))
                    MText(L("Recognition engine"), size: 13, color: Theme.text2)
                    FlowLayout(spacing: 8) {
                        Chip(label: L("GigaAM (accurate)"), selected: ed.prefs.engine == .giga) { ed.prefs.engine = .giga }
                        Chip(label: L("Apple (built-in)"), selected: ed.prefs.engine == .apple) { ed.prefs.engine = .apple }
                    }
                    MText(ed.prefs.engine == .giga
                          ? L("GigaAM v3 recognizes Russian with punctuation, right on the phone, without internet. Other languages use the built-in recognizer.")
                          : L("The built-in recognizer needs no download but makes more mistakes."),
                          size: 12, color: Theme.text2)
                    modelCard
                    SwitchRow(title: L("Recognize right after adding"),
                              subtitle: L("Subtitles are created as soon as you choose a video"),
                              isOn: $ed.prefs.autoRecognize)
                    MText(L("Speech language"), size: 13, color: Theme.text2)
                    FlowLayout(spacing: 8) {
                        ForEach(locales, id: \.0) { l in
                            Chip(label: L(l.1), selected: ed.prefs.speechLocale == l.0) { ed.prefs.speechLocale = l.0 }
                        }
                    }
                    SliderRow(title: L("Subtitle line length"), range: 16...60,
                              value: Binding(get: { Double(ed.prefs.maxChars) }, set: { ed.prefs.maxChars = Int($0) }),
                              format: { L("%d chars", Int($0)) })
                    SectionLabel(text: L("Theme"))
                    ForEach(Theme.themes.indices, id: \.self) { i in
                        Button {
                            themeIndex = i
                        } label: {
                            HStack(spacing: 12) {
                                HStack(spacing: 0) {
                                    Color(argb: Theme.themes[i][0])
                                    Color(argb: Theme.themes[i][2])
                                    Color(argb: Theme.themes[i][3])
                                }
                                .frame(width: 54, height: 36)
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                                VStack(alignment: .leading, spacing: 2) {
                                    MText(L(Theme.themeNames[i]), size: 15, bold: true)
                                    MText(L(Theme.themeDescriptions[i]), size: 12, color: Theme.text2)
                                }
                                Spacer(minLength: 0)
                                if i == themeIndex { MIcon(name: "ic_check", size: 22, tint: Theme.accent) }
                            }
                            .padding(10)
                            .background(RoundedRectangle(cornerRadius: 16).fill(Theme.surface2))
                        }
                        .buttonStyle(PressStyle())
                    }
                    SectionLabel(text: L("New projects"))
                    MText(L("Default quality"), size: 13, color: Theme.text2)
                    FlowLayout(spacing: 8) {
                        ForEach([(720, "720p"), (1080, "1080p"), (1440, "2K"), (2160, "4K")], id: \.0) { v in
                            Chip(label: v.1, selected: ed.prefs.quality == v.0) { ed.prefs.quality = v.0 }
                        }
                    }
                    MText(L("Default frame format"), size: 13, color: Theme.text2)
                    FlowLayout(spacing: 6) {
                        ForEach(OutputSpec.aspectLabels.indices, id: \.self) { i in
                            Chip(label: L(OutputSpec.aspectLabels[i]), selected: ed.prefs.aspectIdx == i) { ed.prefs.aspectIdx = i }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
            }
        }
        .background(Theme.bg.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .id(themeIndex)
    }
}
