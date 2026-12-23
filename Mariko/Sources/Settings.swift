import SwiftUI
import UIKit

extension Editor {
    /// "Start over": removes videos, sounds, windows, stickers and titles from the current project (can be
    /// undone). The empty project is saved over the old one, so the old edit does not come back on the next
    /// launch.
    func clearProjectContent() {
        pause()
        pushUndo()
        project.clips = []
        project.audios = []
        project.overlays = []
        project.stickers = []
        project.titles = []
        // The cover shows the old first video; a new one is made when a video is added again.
        ProjectStore.removeThumbnail(of: project.id)
        resetSelection()
        pos = 0
        clipsChanged()
        showToast(localized("The project is cleared"))
    }

    func resetSelection() {
        selectedAudio = nil
        selectedOverlay = nil
        selectedSticker = nil
        selectedTitle = nil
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

    static func mb(_ b: Int64) -> String { localized("%@ MB", String(format: "%.1f", Double(b) / 1_000_000)) }

    static func clearTemp() {
        let tmp = FileManager.default.temporaryDirectory
        for u in (try? FileManager.default.contentsOfDirectory(at: tmp, includingPropertiesForKeys: nil)) ?? [] {
            try? FileManager.default.removeItem(at: u)
        }
        ExportJobStore.shared.clear()
    }

    /// Temporary files and the finished part of an interrupted export.
    static var temporaryBytes: Int64 {
        size(of: FileManager.default.temporaryDirectory) + size(of: ExportJobStore.shared.directory)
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
                header(localized("Settings"), back: false)
                ScrollView {
                    VStack(spacing: 8) {
                        row(.speech, localized("Speech recognition"), ed.prefs.engine == .giga
                            ? (ed.modelInstalled ? localized("GigaAM, accurate model") : localized("GigaAM is not downloaded, Apple recognition works"))
                            : localized("Apple (built-in)"))
                        row(.export, localized("Video export"), "\(qualityName(ed.prefs.quality)) · " + localized("%d fps", ed.prefs.fps))
                        row(.look, localized("App appearance"), localized(Theme.themeNames[Theme.index]))
                        row(.style, localized("Subtitle style"), localized("Reset the style to the standard one"))
                        row(.storage, localized("Memory and project"), localized("Temporary files: %@", AppInfo.mb(AppInfo.temporaryBytes)))
                        row(.about, localized("About"), localized("Version, how to use, license"))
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
            .background(RoundedRectangle(cornerRadius: Metrics.radius).fill(Theme.surface))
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
        case .guide: return localized("How to use")
        case .speech: return localized("Speech recognition")
        case .export: return localized("Video export")
        case .look: return localized("App appearance")
        case .style: return localized("Subtitle style")
        case .storage: return localized("Memory and project")
        case .about: return localized("About")
        case .license: return localized("License")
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
                .background(RoundedRectangle(cornerRadius: Metrics.radius).fill(Theme.surface))
        }
    }

    private func card<C: View>(_ title: String, @ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(text: title)
            VStack(alignment: .leading, spacing: 10) { c() }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: Metrics.radius).fill(Theme.surface))
        }
    }

    // MARK: Sections

    private var guide: some View {
        VStack(alignment: .leading, spacing: 8) {
            MText(localized("Tap a section to open it."), size: 12, color: Theme.text2)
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
                    .background(RoundedRectangle(cornerRadius: Metrics.radius).fill(Theme.surface))
                }
                .buttonStyle(PressStyle())
            }
        }
    }

    private var speech: some View {
        VStack(alignment: .leading, spacing: 10) {
            card(localized("Main")) {
                MText(ed.prefs.engine == .giga
                      ? (ed.modelInstalled ? localized("Accurate recognition is on") : localized("The accurate model is selected but not downloaded"))
                      : localized("Built-in Apple recognition is on"), size: 17, bold: true)
                MText(ed.prefs.engine == .giga
                      ? (ed.modelInstalled ? localized("GigaAM recognizes Russian with punctuation, right on the phone, without internet.")
                         : localized("Until it is downloaded, Apple recognizes speech. It is downloaded once (about 225 MB), then internet is not needed."))
                      : localized("The built-in recognizer needs no download but makes more mistakes."), size: 13, color: Theme.text2)
            }
            card(localized("Recognition engine")) {
                FlowLayout(spacing: 8) {
                    Chip(label: localized("GigaAM (accurate)"), selected: ed.prefs.engine == .giga) { ed.prefs.engine = .giga }
                    Chip(label: localized("Apple (built-in)"), selected: ed.prefs.engine == .apple) { ed.prefs.engine = .apple }
                }
                modelCard
                SwitchRow(title: localized("Recognize right after adding"),
                          subtitle: localized("Subtitles are created as soon as you choose a video"),
                          isOn: $ed.prefs.autoRecognize)
                MText(localized("Speech language"), size: 13, color: Theme.text2)
                FlowLayout(spacing: 8) {
                    ForEach(locales, id: \.0) { l in
                        Chip(label: localized(l.1), selected: ed.prefs.speechLocale == l.0) { ed.prefs.speechLocale = l.0 }
                    }
                }
                MText(localized("GigaAM recognizes Russian. For other languages the built-in recognizer is used."), size: 12, color: Theme.text2)
                SliderRow(title: localized("Subtitle line length"), range: 16...70,
                          value: Binding(get: { Double(ed.prefs.maxChars) }, set: { ed.prefs.maxChars = Int($0) }),
                          format: { localized("%d chars", Int($0)) })
            }
        }
    }

    private var modelCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                MIcon(name: "ic_download", size: 24, tint: ed.modelInstalled ? Theme.accent : Theme.text2)
                VStack(alignment: .leading, spacing: 2) {
                    MText(localized("GigaAM model"), size: 15, bold: true)
                    MText(ed.modelInstalled
                          ? localized("Downloaded · %d MB", Int(ModelStore.installedBytes / 1_000_000))
                          : localized("Not downloaded · about 225 MB, once"), size: 12, color: Theme.text2)
                }
                Spacer(minLength: 0)
            }
            if ed.modelInstalled {
                ActionChip(icon: "ic_delete", label: localized("Delete the model"), danger: true) { confirmDelete = true }
                    .fixedSize()
            } else {
                PrimaryButton(label: localized("Download the model"), height: 46) {
                    dismissSheet()
                    ed.downloadModel()
                }
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: Metrics.radius).fill(Theme.surface2))
        .alert(localized("Delete the GigaAM model?"), isPresented: $confirmDelete) {
            Button(localized("Delete"), role: .destructive) { ed.deleteModel() }
            Button(localized("Cancel"), role: .cancel) {}
        } message: {
            Text(verbatim: localized("It can be downloaded again at any time."))
        }
    }

    private var export: some View {
        card(localized("For new projects")) {
            MText(localized("Quality"), size: 13, color: Theme.text2)
            FlowLayout(spacing: 8) {
                ForEach([(720, "720p"), (1080, "1080p"), (1440, "2K"), (2160, "4K")], id: \.0) { v in
                    Chip(label: v.1, selected: ed.prefs.quality == v.0) { ed.prefs.quality = v.0 }
                }
            }
            MText(localized("Frames per second"), size: 13, color: Theme.text2)
            FlowLayout(spacing: 8) {
                ForEach([24, 30, 60], id: \.self) { f in
                    Chip(label: "\(f)", selected: ed.prefs.fps == f) { ed.prefs.fps = f }
                }
            }
            MText(localized("Frame format"), size: 13, color: Theme.text2)
            FlowLayout(spacing: 6) {
                ForEach(OutputSpec.aspectLabels.indices, id: \.self) { i in
                    Chip(label: localized(OutputSpec.aspectLabels[i]), selected: ed.prefs.aspectIdx == i) { ed.prefs.aspectIdx = i }
                }
            }
            MText(localized("The current project keeps its own settings: they are chosen in the export window."), size: 12, color: Theme.text2)
        }
    }

    private var look: some View {
        VStack(alignment: .leading, spacing: 8) {
            MText(localized("Choose the look. It applies right away."), size: 12, color: Theme.text2)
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
                        .clipShape(RoundedRectangle(cornerRadius: Metrics.radiusSmall))
                        VStack(alignment: .leading, spacing: 2) {
                            MText(localized(Theme.themeNames[i]), size: 15, bold: true)
                            MText(localized(Theme.themeDescriptions[i]), size: 12, color: Theme.text2)
                        }
                        Spacer(minLength: 0)
                        if i == themeIndex { MIcon(name: "ic_check", size: 22, tint: Theme.accent) }
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: Metrics.radius).fill(Theme.surface))
                }
                .buttonStyle(PressStyle())
            }
        }
    }

    private var style: some View {
        card(localized("Subtitle style")) {
            MText(localized("The look, position and rotation are set in the editor: the \"Subtitles\" tab → \"Style\", or with gestures right on the video."),
                  size: 13, color: Theme.text2)
            ActionChip(icon: "ic_style", label: localized("Reset the style to the standard one")) {
                ed.resetStyle()
                ed.showToast(localized("The style is reset"))
            }
            .fixedSize()
        }
    }

    private var storage: some View {
        VStack(alignment: .leading, spacing: 10) {
            card(localized("Memory and data")) {
                MText(localized("Temporary files: %@", AppInfo.mb(tempSize)), size: 14)
                MText(localized("Videos and sounds of projects: %@", AppInfo.mb(mediaSize)), size: 14)
                ActionChip(icon: "ic_delete", label: localized("Clear temporary files")) {
                    AppInfo.clearTemp()
                    let used = ProjectStore.usedMedia(extra: ed.project).union(ed.mediaInUse)
                    MediaStore.cleanUnused(keeping: used)
                    WaveformStore.shared.removeDiskCopies(except: used)
                    BeatStore.shared.removeDiskCopies(except: used)
                    measure()
                    ed.showToast(localized("Cleared"))
                }
                .fixedSize()
                MText(localized("Files that no project uses are removed too."), size: 12, color: Theme.text2)
            }
            card(localized("Project")) {
                ActionChip(icon: "ic_delete", label: localized("Start over (remove everything)"), danger: true) { confirmClear = true }
                    .fixedSize()
            }
        }
        .onAppear(perform: measure)
        .alert(localized("Remove videos and music from the project?"), isPresented: $confirmClear) {
            Button(localized("Remove"), role: .destructive) {
                ed.clearProjectContent()
                dismissSheet()
            }
            Button(localized("Cancel"), role: .cancel) {}
        }
    }

    private func measure() {
        tempSize = AppInfo.temporaryBytes
        mediaSize = AppInfo.size(of: MediaStore.dir)
    }

    private var about: some View {
        card(localized("About")) {
            HStack(spacing: 12) {
                Image("Logo").resizable().scaledToFit().frame(width: 56, height: 56)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: "Mariko").font(AppFont.brand(20)).foregroundStyle(Theme.text)
                    MText(localized("Version %@ (build %@)", AppInfo.version, AppInfo.build), size: 13, color: Theme.text2)
                    MText(localized("Converting rare formats: FFmpeg (ffmpeg.org) via FFmpegKit, LGPL 3.0 license."), size: 11, color: Theme.text2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            MText(localized("Voice subtitles, editing and music. Everything works on the phone, without internet."), size: 13, color: Theme.text2)
            MText(localized("© 1917–%d Mariko. Property of the author.", Calendar.current.component(.year, from: Date())) + "\n" + localized("Do what I want."), size: 14)
            HStack(spacing: 8) {
                ActionChip(icon: "ic_text", label: localized("How to use")) { path.append(.guide) }
                    .fixedSize()
                ActionChip(icon: "ic_list", label: localized("License")) { path.append(.license) }
                    .fixedSize()
            }
            ActionChip(icon: "ic_play", label: localized("Show the introduction")) { ed.tourRequested = true }
            .fixedSize()
        }
    }
}
