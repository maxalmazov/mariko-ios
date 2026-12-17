import SwiftUI
import UIKit

extension Editor {
    /// "Start over": removes videos, sounds, windows and stickers from the current project (can be undone).
    func clearProjectContent() {
        pause()
        pushUndo()
        project.clips = []
        project.audios = []
        project.overlays = []
        project.stickers = []
        resetSelection()
        pos = 0
        clipsChanged()
        showToast(L("The project is cleared"))
    }

    func resetSelection() {
        selectedAudio = nil
        selectedOverlay = nil
        selectedSticker = nil
    }
}

enum AppInfo {
    static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "" }
    static var build: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "" }

    struct GuideItem: Decodable, Identifiable {
        var id: String { title }
        let title: String
        let body: String
    }

    /// Russian guide text, kept in guide_ru.json.
    static let guide: [GuideItem] = {
        struct File: Decodable { let guide: [GuideItem] }
        guard let url = Bundle.main.url(forResource: "guide_ru", withExtension: "json"),
              let d = try? Data(contentsOf: url),
              let f = try? JSONDecoder().decode(File.self, from: d) else { return [] }
        return f.guide
    }()

    static let license: String = {
        guard let url = Bundle.main.url(forResource: "LICENSE_ru", withExtension: "txt"),
              let s = try? String(contentsOf: url, encoding: .utf8) else { return "" }
        return s
    }()

    static func size(of dir: URL) -> Int64 {
        guard let en = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let u as URL in en {
            total += Int64((try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return total
    }

    static func mb(_ b: Int64) -> String { L("%@ MB", String(format: "%.1f", Double(b) / 1_000_000)) }

    static func clearTemp() {
        let tmp = FileManager.default.temporaryDirectory
        for u in (try? FileManager.default.contentsOfDirectory(at: tmp, includingPropertiesForKeys: nil)) ?? [] {
            try? FileManager.default.removeItem(at: u)
        }
    }
}

enum SettingsSection: Hashable {
    case guide, speech, export, look, style, storage, about, license
}

struct SettingsView: View {
    @ObservedObject var ed: Editor
    @Environment(\.dismiss) private var dismiss
    @State private var path: [SettingsSection] = []

    var body: some View {
        NavigationStack(path: $path) {
            VStack(spacing: 0) {
                header(L("Settings"), back: false)
                ScrollView {
                    VStack(spacing: 8) {
                        row(.guide, L("How to use"), L("A detailed guide for every tab"))
                        row(.speech, L("Speech recognition"), ed.prefs.engine == .giga
                            ? (ed.modelInstalled ? L("GigaAM, accurate model") : L("GigaAM is not downloaded, Apple recognition works"))
                            : L("Apple (built-in)"))
                        row(.export, L("Video export"), "\(qualityName(ed.prefs.quality)) · " + L("%d fps", ed.prefs.fps))
                        row(.look, L("App appearance"), L(Theme.themeNames[Theme.index]))
                        row(.style, L("Subtitle style"), L("Reset the style to the standard one"))
                        row(.storage, L("Memory and project"), L("Temporary files: %@", AppInfo.mb(AppInfo.size(of: FileManager.default.temporaryDirectory))))
                        row(.about, L("About"), L("Version, license"))
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 24)
                }
            }
            .background(Theme.bg.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: SettingsSection.self) { s in
                SettingsPage(ed: ed, section: s, path: $path)
            }
        }
        .preferredColorScheme(.dark)
    }

    private func qualityName(_ q: Int) -> String { q >= 2160 ? "4K" : q >= 1440 ? "2K" : "\(q)p" }

    private func header(_ title: String, back: Bool) -> some View {
        HStack(spacing: 0) {
            IconButton(icon: "ic_close") { dismiss() }
            MText(title, size: 20, bold: true)
            Spacer()
        }
        .padding(.leading, 4)
        .frame(height: 56)
    }

    private func row(_ s: SettingsSection, _ title: String, _ sub: String) -> some View {
        Button {
            path.append(s)
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    MText(title, size: 16, bold: true)
                    MText(sub, size: 12, color: Theme.text2).lineLimit(2)
                }
                Spacer(minLength: 0)
                MIcon(name: "ic_forward", size: 20, tint: Theme.text2)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .background(RoundedRectangle(cornerRadius: 18).fill(Theme.surface))
        }
        .buttonStyle(PressStyle())
    }
}

/// One section of the settings.
struct SettingsPage: View {
    @ObservedObject var ed: Editor
    let section: SettingsSection
    @Binding var path: [SettingsSection]
    @Environment(\.dismiss) private var dismissSheet
    @AppStorage(Theme.themeKey) private var themeIndex = 0
    @State private var confirmDelete = false
    @State private var confirmClear = false
    @State private var openGuide: String?
    @State private var tempSize: Int64 = 0
    @State private var mediaSize: Int64 = 0

    private let locales = [("ru-RU", "Russian"), ("uk-UA", "Ukrainian"), ("en-US", "English"), ("de-DE", "German")]

    private var title: String {
        switch section {
        case .guide: return L("How to use")
        case .speech: return L("Speech recognition")
        case .export: return L("Video export")
        case .look: return L("App appearance")
        case .style: return L("Subtitle style")
        case .storage: return L("Memory and project")
        case .about: return L("About")
        case .license: return L("License")
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                IconButton(icon: "ic_back") { path.removeLast() }
                MText(title, size: 20, bold: true)
                Spacer()
            }
            .padding(.leading, 4)
            .frame(height: 56)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    content
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
            }
        }
        .background(Theme.bg.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .id(themeIndex)
    }

    @ViewBuilder private var content: some View {
        switch section {
        case .guide: guide
        case .speech: speech
        case .export: export
        case .look: look
        case .style: style
        case .storage: storage
        case .about: about
        case .license:
            Text(verbatim: AppInfo.license)
                .font(AppFont.regular(14))
                .foregroundStyle(Theme.text)
                .textSelection(.enabled)
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 16).fill(Theme.surface))
        }
    }

    private func card<C: View>(_ title: String, @ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(text: title)
            VStack(alignment: .leading, spacing: 10) { c() }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 20).fill(Theme.surface))
        }
    }

    // MARK: Sections

    private var guide: some View {
        VStack(alignment: .leading, spacing: 8) {
            MText(L("Tap a section to open it."), size: 12, color: Theme.text2)
            ForEach(AppInfo.guide) { g in
                Button {
                    withAnimation(.easeOut(duration: 0.2)) { openGuide = openGuide == g.title ? nil : g.title }
                } label: {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            MText(g.title, size: 16, bold: true)
                            Spacer(minLength: 0)
                            MIcon(name: openGuide == g.title ? "ic_up" : "ic_down", size: 18, tint: Theme.text2)
                        }
                        if openGuide == g.title {
                            MText(g.body, size: 14, color: Theme.text)
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 16).fill(Theme.surface))
                }
                .buttonStyle(PressStyle())
            }
        }
    }

    private var speech: some View {
        VStack(alignment: .leading, spacing: 10) {
            card(L("Main")) {
                MText(ed.prefs.engine == .giga
                      ? (ed.modelInstalled ? L("Accurate recognition is on") : L("The accurate model is selected but not downloaded"))
                      : L("Built-in Apple recognition is on"), size: 17, bold: true)
                MText(ed.prefs.engine == .giga
                      ? (ed.modelInstalled ? L("GigaAM recognizes Russian with punctuation, right on the phone, without internet.")
                         : L("Until it is downloaded, Apple recognizes speech. It is downloaded once (about 225 MB), then internet is not needed."))
                      : L("The built-in recognizer needs no download but makes more mistakes."), size: 13, color: Theme.text2)
            }
            card(L("Recognition engine")) {
                FlowLayout(spacing: 8) {
                    Chip(label: L("GigaAM (accurate)"), selected: ed.prefs.engine == .giga) { ed.prefs.engine = .giga }
                    Chip(label: L("Apple (built-in)"), selected: ed.prefs.engine == .apple) { ed.prefs.engine = .apple }
                }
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
                MText(L("GigaAM recognizes Russian. For other languages the built-in recognizer is used."), size: 12, color: Theme.text2)
                SliderRow(title: L("Subtitle line length"), range: 16...70,
                          value: Binding(get: { Double(ed.prefs.maxChars) }, set: { ed.prefs.maxChars = Int($0) }),
                          format: { L("%d chars", Int($0)) })
            }
        }
    }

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
                    dismissSheet()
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

    private var export: some View {
        card(L("For new projects")) {
            MText(L("Quality"), size: 13, color: Theme.text2)
            FlowLayout(spacing: 8) {
                ForEach([(720, "720p"), (1080, "1080p"), (1440, "2K"), (2160, "4K")], id: \.0) { v in
                    Chip(label: v.1, selected: ed.prefs.quality == v.0) { ed.prefs.quality = v.0 }
                }
            }
            MText(L("Frames per second"), size: 13, color: Theme.text2)
            FlowLayout(spacing: 8) {
                ForEach([24, 30, 60], id: \.self) { f in
                    Chip(label: "\(f)", selected: ed.prefs.fps == f) { ed.prefs.fps = f }
                }
            }
            MText(L("Frame format"), size: 13, color: Theme.text2)
            FlowLayout(spacing: 6) {
                ForEach(OutputSpec.aspectLabels.indices, id: \.self) { i in
                    Chip(label: L(OutputSpec.aspectLabels[i]), selected: ed.prefs.aspectIdx == i) { ed.prefs.aspectIdx = i }
                }
            }
            MText(L("The current project keeps its own settings: they are chosen in the export window."), size: 12, color: Theme.text2)
        }
    }

    private var look: some View {
        VStack(alignment: .leading, spacing: 8) {
            MText(L("Choose the look. It applies right away."), size: 12, color: Theme.text2)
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
                    .background(RoundedRectangle(cornerRadius: 16).fill(Theme.surface))
                }
                .buttonStyle(PressStyle())
            }
        }
    }

    private var style: some View {
        card(L("Subtitle style")) {
            MText(L("The look, position and rotation are set in the editor: the \"Subtitles\" tab → \"Style\", or with gestures right on the video."),
                  size: 13, color: Theme.text2)
            ActionChip(icon: "ic_style", label: L("Reset the style to the standard one")) {
                ed.style = StyleSettings()
                ed.showToast(L("The style is reset"))
            }
            .fixedSize()
        }
    }

    private var storage: some View {
        VStack(alignment: .leading, spacing: 10) {
            card(L("Memory and data")) {
                MText(L("Temporary files: %@", AppInfo.mb(tempSize)), size: 14)
                MText(L("Videos and sounds of projects: %@", AppInfo.mb(mediaSize)), size: 14)
                ActionChip(icon: "ic_delete", label: L("Clear temporary files")) {
                    AppInfo.clearTemp()
                    MediaStore.cleanUnused(keeping: ProjectStore.usedMedia(extra: ed.project))
                    measure()
                    ed.showToast(L("Cleared"))
                }
                .fixedSize()
                MText(L("Files that no project uses are removed too."), size: 12, color: Theme.text2)
            }
            card(L("Project")) {
                ActionChip(icon: "ic_delete", label: L("Start over (remove everything)"), danger: true) { confirmClear = true }
                    .fixedSize()
            }
        }
        .onAppear(perform: measure)
        .alert(L("Remove videos and music from the project?"), isPresented: $confirmClear) {
            Button(L("Remove"), role: .destructive) {
                ed.clearProjectContent()
                dismissSheet()
            }
            Button(L("Cancel"), role: .cancel) {}
        }
    }

    private func measure() {
        tempSize = AppInfo.size(of: FileManager.default.temporaryDirectory)
        mediaSize = AppInfo.size(of: MediaStore.dir)
    }

    private var about: some View {
        card(L("About")) {
            HStack(spacing: 12) {
                Image("Logo").resizable().scaledToFit().frame(width: 56, height: 56)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: "Mariko").font(AppFont.brand(20)).foregroundStyle(Theme.text)
                    MText(L("Version %@ (build %@)", AppInfo.version, AppInfo.build), size: 13, color: Theme.text2)
                    MText(L("Converting rare formats: FFmpeg (ffmpeg.org) via FFmpegKit, LGPL 3.0 license."), size: 11, color: Theme.text2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            MText(L("Voice subtitles, editing and music. Everything works on the phone, without internet."), size: 13, color: Theme.text2)
            MText(L("© 1917–%d Mariko. Property of the author.", Calendar.current.component(.year, from: Date())) + "\n" + L("Do what I want."), size: 14)
            ActionChip(icon: "ic_list", label: L("License")) { path.append(.license) }
                .fixedSize()
        }
    }
}
