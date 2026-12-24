import SwiftUI
import UniformTypeIdentifiers

/// Bottom panel frame: title, a check button that closes it, and content capped at 40% of the screen.
struct PanelHost: View {
    @ObservedObject var ed: Editor
    let panel: Panel
    let maxHeight: CGFloat
    let onPickVideo: () -> Void
    let onPickOverlay: () -> Void

    private var title: String {
        switch panel {
        case .video: return localized("Video")
        case .sound: return localized("Sound")
        case .overlay: return localized("Overlay")
        case .filters: return localized("Filters")
        case .stickers: return localized("Stickers")
        case .titles: return localized("Text")
        default: return localized("Subtitles")
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // One header for every tool: title on the left, "Done" on the right, a hairline under it.
            HStack {
                MText(title, size: TextSize.panelTitle, bold: true)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                IconButton(icon: "ic_check", tint: Theme.accent, label: localized("Done")) { close() }
                    .accessibilityIdentifier("panel.done")
            }
            .frame(height: Metrics.touch)
            Rectangle().fill(Theme.text2.opacity(0.15)).frame(height: 1).padding(.bottom, 8)
            ScrollView {
                Group {
                    switch panel {
                    case .video: VideoPanel(ed: ed, onPickVideo: onPickVideo)
                    case .captions: SubTabs(ed: ed, tab: 0) { CaptionsPanel(ed: ed) }
                    case .style: SubTabs(ed: ed, tab: 1) { StylePanel(ed: ed) }
                    case .sound: SoundPanel(ed: ed)
                    case .overlay: OverlayPanel(ed: ed, onPick: onPickOverlay)
                    case .filters: FiltersPanel(ed: ed)
                    case .stickers: StickersPanel(ed: ed)
                    case .titles: TitlesPanel(ed: ed)
                    }
                }
                .padding(.bottom, 12)
            }
            .scrollIndicators(.automatic)
            .scrollDismissesKeyboard(.interactively)
            // The same height for every tool, so switching tools does not move the preview or the timeline.
            .frame(minHeight: 80, maxHeight: max(120, maxHeight - Metrics.touch - 9))
        }
        .padding(.horizontal, Metrics.padding)
        .padding(.top, 2)
        .background(
            UnevenRoundedRectangle(topLeadingRadius: Metrics.radiusLarge, topTrailingRadius: Metrics.radiusLarge, style: .continuous)
                .fill(Theme.surface)
                .ignoresSafeArea(edges: .bottom)
        )
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    private func close() {
        withAnimation(.easeInOut(duration: 0.22)) { ed.closePanel() }
    }
}

extension Editor {
    /// Closes the bottom panel; leaving the subtitle editor drops empty lines.
    func closePanel() {
        if panel == .captions || panel == .style {
            for i in project.clips.indices {
                project.clips[i].cues.removeAll { $0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            }
            scheduleAutosave()
        }
        hideKeyboard()
        panel = nil
    }

    /// A tool tab: opens its panel, or closes it when it is already open.
    func toggleTool(_ p: Panel) {
        let current: Panel? = panel == .style ? .captions : panel
        if current == p { closePanel() } else { panel = p }
    }
}

@MainActor
func hideKeyboard() {
    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
}

/// Subtitles have two sections: "Text and timing" (what and when) and "Style" (how it looks).
struct SubTabs<Content: View>: View {
    @ObservedObject var ed: Editor
    let tab: Int
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Segmented(names: [localized("Text and timing"), localized("Style")], selected: tab) { k in
                hideKeyboard()
                ed.panel = k == 0 ? .captions : .style
            }
            content()
        }
    }
}

// MARK: - Subtitles: text and timing

struct CaptionsPanel: View {
    @ObservedObject var ed: Editor
    @FocusState private var editing: Bool
    @State private var draft = ""
    @State private var editAll = false
    @State private var transcriptOpen = false
    @State private var allText = ""
    @State private var showList = false
    @State private var shiftOpen = false
    @State private var shiftMs: Double = 0
    @State private var importing = false
    @State private var confirmClear = false
    @State private var confirmRecognize = false
    @State private var srtFile: SrtDocument?

    private var activeID: UUID? {
        guard let r = ed.activeCue else { return nil }
        return ed.cue(r).id
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if ed.cueCount == 0 {
                MText(localized("No subtitles yet. The app recognizes speech right on the phone."), size: 13, color: Theme.text2)
                PrimaryButton(label: localized("Create subtitles from speech"), height: 46, fullWidth: true) { askRecognize() }
            }
            TextField("", text: $draft, prompt: Text(verbatim: localized("No subtitle here — tap \"Add\"")).foregroundColor(Theme.text2), axis: .vertical)
                .font(AppFont.regular(16))
                .foregroundStyle(Theme.text)
                .lineLimit(1...3)
                .focused($editing)
                .disabled(ed.activeCue == nil)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(RoundedRectangle(cornerRadius: Metrics.radiusSmall).fill(Theme.surface2))
                .onChange(of: draft) { _, t in
                    guard let r = ed.activeCue, ed.cue(r).text != t else { return }
                    ed.updateCueText(t)
                }
                .onChange(of: editing) { _, f in if f { ed.pause() } }
                .onChange(of: activeID) { _, _ in syncDraft() }
                .onAppear { syncDraft() }

            ContextBar(title: ed.activeCue == nil ? localized("No subtitle at the playhead") : localized("Subtitle at the playhead"), actions: [
                ContextAction(id: "add", icon: "ic_add", label: localized("Add")) { ed.addCue(); syncDraft(); editing = true },
                ContextAction(id: "split", icon: "ic_cut", label: localized("Split"), enabled: ed.activeCue != nil) { ed.splitCue(); syncDraft() },
                ContextAction(id: "merge", icon: "ic_list", label: localized("Join next"), enabled: ed.activeCue != nil) { ed.mergeCueWithNext(); syncDraft() },
                ContextAction(id: "style", icon: "ic_style", label: localized("Style")) { ed.panel = .style },
                ContextAction(id: "delete", icon: "ic_delete", label: localized("Delete"), danger: true, enabled: ed.activeCue != nil) {
                    ed.deleteCue(); syncDraft()
                },
            ])

            if let r = ed.activeCue {
                let q = ed.cue(r)
                if !Cue.words(in: q.text).isEmpty { KeywordEditor(ed: ed, cue: q) }
                VStack(alignment: .leading, spacing: 6) {
                    MText(localized("Subtitle timing — drag the edges on the track or adjust with the buttons"), size: 11, color: Theme.text2)
                    timingRow(localized("Start"), q.start, start: true)
                    timingRow(localized("End"), q.end, start: false)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(RoundedRectangle(cornerRadius: Metrics.radius).fill(Theme.surface2))
            }

            SwitchRow(title: localized("Show subtitles on the video"),
                      subtitle: ed.project.burn ? localized("They will be burned into the final video") : localized("The final video will have no subtitles"),
                      isOn: Binding(get: { ed.project.burn }, set: { ed.project.burn = $0; ed.scheduleAutosave() }))
            if ed.cueCount > 0 { KeywordSearch(ed: ed) }
            // Former overflow menu, grouped: working with the whole text, timing, files, recognition.
            ToolGroup(title: localized("All subtitles"), actions: [
                ContextAction(id: "list", icon: "ic_list", label: localized("List of all subtitles"), enabled: ed.cueCount > 0) { showList = true },
                ContextAction(id: "alltext", icon: "ic_text", label: localized("Edit all text"), enabled: ed.cueCount > 0) {
                    allText = ed.allTexts.joined(separator: "\n")
                    editAll = true
                },
                ContextAction(id: "transcript", icon: "ic_cut", label: localized("Transcript"), enabled: ed.cueCount > 0) { transcriptOpen = true },
                ContextAction(id: "shift", icon: "ic_forward", label: localized("Word highlight shift"), enabled: ed.cueCount > 0) { shiftOpen = true },
            ])
            ToolGroup(title: localized("File and recognition"), actions: [
                ContextAction(id: "savesrt", icon: "ic_save", label: localized("Save .srt"), enabled: ed.cueCount > 0) {
                    srtFile = SrtDocument(text: ed.srtText())
                },
                ContextAction(id: "loadsrt", icon: "ic_download", label: localized("Load .srt")) {
                    #if DEBUG
                    if let url = DebugMedia.files(.srt)?.first {
                        importSrt(from: url)
                        return
                    }
                    #endif
                    importing = true
                },
                ContextAction(id: "recognize", icon: "ic_mic", label: localized("Recognize speech again"), enabled: ed.cueCount > 0) { askRecognize() },
                ContextAction(id: "clear", icon: "ic_delete", label: localized("Clear all subtitles"), danger: true, enabled: ed.cueCount > 0) {
                    confirmClear = true
                },
            ])
        }
        .sheet(isPresented: $showList) { CueListView(ed: ed) }
        .sheet(isPresented: $transcriptOpen) { TranscriptSheet(ed: ed) }
        .sheet(isPresented: $editAll) { allTextEditor }
        .alert(localized("Word highlight shift"), isPresented: $shiftOpen) {
            Button(localized("Earlier by 100 ms")) { ed.shiftWords(ms: -100) }
            Button(localized("Later by 100 ms")) { ed.shiftWords(ms: 100) }
            Button(localized("Cancel"), role: .cancel) {}
        } message: {
            Text(verbatim: localized("If the highlighted word runs ahead of the voice, shift it later. If it lags, shift it earlier."))
        }
        .alert(localized("Delete all subtitles?"), isPresented: $confirmClear) {
            Button(localized("Delete"), role: .destructive) { ed.clearAllCues(); syncDraft() }
            Button(localized("Cancel"), role: .cancel) {}
        }
        .alert(localized("Subtitles already exist"), isPresented: $confirmRecognize) {
            if ed.project.clips.contains(where: { $0.cues.isEmpty }) {
                Button(localized("Only new parts")) { ed.recognize(replaceAll: false) }
            }
            Button(localized("Replace all")) { ed.recognize(replaceAll: true) }
            Button(localized("Cancel"), role: .cancel) {}
        } message: {
            Text(verbatim: localized("Current subtitles (and your edits) will be created again. You can undo with the arrow at the top."))
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [UTType(filenameExtension: "srt") ?? .plainText, .plainText]) { r in
            if case .success(let url) = r { importSrt(from: url) }
        }
        .fileExporter(isPresented: Binding(get: { srtFile != nil }, set: { if !$0 { srtFile = nil } }),
                      document: srtFile, contentType: UTType(filenameExtension: "srt") ?? .plainText,
                      defaultFilename: "subtitles.srt") { _ in }
    }

    private func importSrt(from url: URL) {
        let ok = url.startAccessingSecurityScopedResource()
        defer { if ok { url.stopAccessingSecurityScopedResource() } }
        do {
            ed.importSrt(try String(contentsOf: url, encoding: .utf8))
        } catch {
            ed.showToast(localized("The file could not be opened: %@", error.localizedDescription))
        }
    }

    private func syncDraft() {
        guard let r = ed.activeCue else {
            draft = ""
            return
        }
        let t = ed.cue(r).text
        if draft != t { draft = t }
    }

    private func timingRow(_ label: String, _ value: Double, start: Bool) -> some View {
        HStack(spacing: 8) {
            MText(label, size: 13, color: Theme.text2).frame(width: 64, alignment: .leading)
            MText(TimeFmt.precise(value), size: 15, bold: true).monospacedDigit()
            Spacer(minLength: 0)
            Chip(label: localized("−0.1 s")) { ed.nudge(start: start, delta: -0.1) }
            Chip(label: localized("+0.1 s")) { ed.nudge(start: start, delta: 0.1) }
        }
    }

    private func askRecognize() {
        if ed.cueCount == 0 { ed.recognize(replaceAll: true) } else { confirmRecognize = true }
    }

    private var allTextEditor: some View {
        NavigationStack {
            TextEditor(text: $allText)
                .font(AppFont.regular(16))
                .scrollContentBackground(.hidden)
                .padding(12)
                .background(Theme.bg)
                .navigationTitle(localized("All subtitle text"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button(localized("Cancel")) { editAll = false } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(localized("Save")) {
                            ed.replaceAllTexts(allText.components(separatedBy: "\n"))
                            editAll = false
                            syncDraft()
                        }
                    }
                }
                .safeAreaInset(edge: .top) {
                    MText(localized("One line is one subtitle. Lines can be changed, but not added or removed."), size: 12, color: Theme.text2)
                        .padding(.horizontal, 16)
                }
        }
        .preferredColorScheme(.dark)
    }
}

struct SrtDocument: FileDocument {
    static var readableContentTypes: [UTType] { [UTType(filenameExtension: "srt") ?? .plainText] }
    var text: String

    init(text: String) { self.text = text }

    init(configuration: ReadConfiguration) throws {
        text = String(decoding: configuration.file.regularFileContents ?? Data(), as: UTF8.self)
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}

struct CueListView: View {
    @ObservedObject var ed: Editor
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(Array(ed.project.globalCues().enumerated()), id: \.offset) { _, q in
                    Button {
                        ed.seek(to: q.start + 0.001)
                        dismiss()
                    } label: {
                        HStack(alignment: .top, spacing: 12) {
                            MText(TimeFmt.tenths(q.start), size: 13, color: Theme.accent, bold: true).monospacedDigit()
                            MText(q.text, size: 15)
                        }
                    }
                    .listRowBackground(Theme.surface)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.bg)
            .navigationTitle(localized("All subtitles"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(localized("Done")) { dismiss() } } }
        }
        .preferredColorScheme(.dark)
    }
}

// MARK: - Style

/// Template card: drawn with the same renderer as the video.
struct PresetCard: View {
    let style: StyleSettings
    var text: String = localized("Hello")
    var active: Int = -1
    var selected = false
    @Environment(\.displayScale) private var scale

    var body: some View {
        let w: CGFloat = 104, h: CGFloat = 64
        var s = style
        s.sizePct = active >= 0 ? 17 : 20
        s.posPct = 50
        s.posXPct = 50
        s.rotDeg = 0
        s.maxWidthPct = 96
        return ZStack {
            RoundedRectangle(cornerRadius: Metrics.radius)
                .fill(LinearGradient(colors: [Color(argb: 0xFF5B7BA8), Color(argb: 0xFF2B3550)], startPoint: .topLeading, endPoint: .bottomTrailing))
            if let r = SubtitleRenderer.render(text, style: s, canvas: CGSize(width: w * scale, height: h * scale), active: active) {
                Image(decorative: r.image, scale: scale)
            }
            if selected {
                RoundedRectangle(cornerRadius: Metrics.radius).stroke(Theme.accent, lineWidth: 2.5)
            }
        }
        .frame(width: w, height: h)
    }
}

struct StylePanel: View {
    @ObservedObject var ed: Editor
    @State private var mine = StyleSettings.mine()
    @State private var naming = false
    @State private var newName = ""
    @State private var deleting: StyleSettings.Named?
    @State private var userFonts: [FontStore.Installed] = []
    @State private var fontImport = false

    private let tabs1 = ["Templates", "Highlight", "Font", "Color"]
    private let tabs2 = ["Background", "Outline", "Position"]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Segmented(names: tabs1.map { localized($0) }, selected: ed.styleTab < 4 ? ed.styleTab : -1) { ed.styleTab = $0 }
            Segmented(names: tabs2.map { localized($0) }, selected: ed.styleTab >= 4 ? ed.styleTab - 4 : -1) { ed.styleTab = 4 + $0 }
            VStack(alignment: .leading, spacing: 8) {
                switch ed.styleTab {
                case 0: templates
                case 1: highlight
                case 2: font
                case 3: color
                case 4: background
                case 5: outline
                default: position
                }
            }
            .padding(.top, 4)
        }
        .alert(localized("Style name"), isPresented: $naming) {
            TextField(localized("My style"), text: $newName)
            Button(localized("Save")) {
                let n = newName.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !n.isEmpty else { return }
                mine.removeAll { $0.name == n }
                mine.append(.init(name: n, style: ed.style))
                StyleSettings.saveMine(mine)
            }
            Button(localized("Cancel"), role: .cancel) {}
        }
        .alert(localized("Delete this style?"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button(localized("Delete"), role: .destructive) {
                if let d = deleting {
                    mine.removeAll { $0.name == d.name }
                    StyleSettings.saveMine(mine)
                }
                deleting = nil
            }
            Button(localized("Cancel"), role: .cancel) { deleting = nil }
        } message: {
            Text(verbatim: deleting?.name ?? "")
        }
    }

    private func card(_ style: StyleSettings, _ name: String, active: Int = -1, text: String = localized("Hello"), selected: Bool = false,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                PresetCard(style: style, text: text, active: active, selected: selected)
                MText(name, size: 12, color: selected ? Theme.text : Theme.text2, bold: selected)
            }
        }
        .buttonStyle(PressStyle())
    }

    @ViewBuilder private var templates: some View {
        HStack(spacing: 8) {
            Chip(label: localized("No background"), selected: ed.style.boxOpacity == 0) {
                ed.changeStyle { $0.boxOpacity = $0.boxOpacity == 0 ? 60 : 0 }
            }
            Chip(label: localized("Outline"), selected: ed.style.outline) { ed.changeStyle { $0.outline.toggle() } }
        }
        MText(localized("Templates: font, colors and word highlight at once"), size: 12, color: Theme.text2)
        FlowLayout(spacing: 8) {
            ForEach(Presets.templateNames.indices, id: \.self) { i in
                card(Presets.template(ed.style, i), localized(Presets.templateNames[i]), active: 1, text: localized("This word")) {
                    ed.changeStyle { $0.applyFull(Presets.template($0, i)) }
                }
            }
        }
        MText(localized("My styles"), size: 12, color: Theme.text2)
        FlowLayout(spacing: 6) {
            ActionChip(icon: "ic_add", label: localized("Save current")) {
                newName = ""
                naming = true
            }
            .fixedSize()
            ForEach(mine) { m in
                Chip(label: m.name) { ed.changeStyle { $0.applyFull(m.style) } }
                    .simultaneousGesture(LongPressGesture().onEnded { _ in deleting = m })
            }
        }
        MText(localized("Ready-made looks (appearance only)"), size: 12, color: Theme.text2)
        FlowLayout(spacing: 8) {
            ForEach(Presets.names.indices, id: \.self) { i in
                card(Presets.look(ed.style, i), localized(Presets.names[i])) {
                    ed.changeStyle { $0.applyLook(Presets.look($0, i)) }
                }
            }
        }
    }

    @ViewBuilder private var highlight: some View {
        MText(localized("The word being spoken is highlighted in the subtitle:"), size: 12, color: Theme.text2)
        FlowLayout(spacing: 8) {
            ForEach(Presets.highlightNames.indices, id: \.self) { i in
                let demo: StyleSettings = { var d = ed.style; d.hlMode = i; return d }()
                card(demo, localized(Presets.highlightNames[i]), active: 1, text: localized("This word"), selected: i == ed.style.hlMode) {
                    ed.changeStyle { $0.hlMode = i }
                }
            }
        }
        if ed.style.hlMode != 0 && ed.style.hlMode != 5 {
            MText(localized("Highlight color"), size: 13, color: Theme.text2).padding(.top, 6)
            Swatches(selected: ed.style.hlColor) { c in ed.changeStyle { $0.hlColor = c } }
        }
        KeywordStyle(ed: ed)
    }

    @ViewBuilder private var font: some View {
        TileGrid(columns: 3) {
            ForEach(Presets.fonts, id: \.1) { f in
                Tile(glyph: localized("Aa"), glyphFont: Font(SubtitleRenderer.font(probeStyle(f.1), size: 22) as CTFont),
                     label: localized(f.0), selected: f.1 == ed.style.family) {
                    ed.changeStyle { $0.family = f.1 }
                }
            }
        }
        MText(localized("Own fonts"), size: 13, color: Theme.text2).padding(.top, 6)
        TileGrid(columns: 3) {
            ForEach(userFonts) { f in
                Tile(glyph: localized("Aa"), glyphFont: Font(SubtitleRenderer.font(probeStyle(f.family), size: 22) as CTFont),
                     label: f.name, selected: f.family == ed.style.family) {
                    ed.changeStyle { $0.family = f.family }
                }
                .contextMenu {
                    Button(localized("Delete"), role: .destructive) {
                        FontStore.remove(f)
                        if ed.style.family == f.family { ed.changeStyle { $0.family = "sans-serif" } }
                        userFonts = FontStore.installed()
                    }
                }
            }
            Tile(glyph: "+", glyphFont: .system(size: 24, weight: .semibold), label: localized("Own font")) { fontImport = true }
        }
        .onAppear { userFonts = FontStore.installed() }
        .fileImporter(isPresented: $fontImport, allowedContentTypes: [.font, UTType(filenameExtension: "ttf") ?? .font, UTType(filenameExtension: "otf") ?? .font]) { r in
            guard case .success(let url) = r else { return }
            let ok = url.startAccessingSecurityScopedResource()
            defer { if ok { url.stopAccessingSecurityScopedResource() } }
            do {
                let f = try FontStore.install(from: url)
                userFonts = FontStore.installed()
                ed.changeStyle { $0.family = f.family }
                ed.showToast(localized("Font added: %@", f.name))
            } catch {
                ed.showToast(error.localizedDescription)
            }
        }
        HStack(spacing: 6) {
            Tile(glyph: localized("B"), glyphFont: .system(size: 22, weight: .bold), label: localized("Bold"), selected: ed.style.bold) { ed.changeStyle { $0.bold.toggle() } }
            Tile(glyph: localized("I"), glyphFont: .system(size: 22).italic(), label: localized("Italic"), selected: ed.style.italic) { ed.changeStyle { $0.italic.toggle() } }
        }
        .padding(.top, 2)
        // One slider move or one -/+ press is one Undo step.
        FineSliderRow(title: localized("Text size (% of frame height)"), range: 2...16, step: 0.1, value: ed.style.sizePct,
                      format: { String(format: "%.1f%%", $0) },
                      onChange: { v in ed.adjustStyle { $0.sizePct = v } },
                      onStep: { v in ed.changeStyle { $0.sizePct = v } },
                      onEnd: { ed.endStyleAdjustment() })
        // Scale enlarges the laid-out subtitle without changing its line breaks, like two fingers on the video.
        FineSliderRow(title: localized("Scale"), range: 20...800, step: 1, value: ed.style.scale * 100,
                      format: { String(format: "%.0f%%", $0) },
                      onChange: { v in ed.adjustStyle { $0.scale = v / 100 } },
                      onStep: { v in ed.changeStyle { $0.scale = v / 100 } },
                      onEnd: { ed.endStyleAdjustment() })
    }

    @ViewBuilder private var color: some View {
        MText(localized("Text color"), size: 13, color: Theme.text2)
        Swatches(selected: ed.style.textColor) { c in ed.changeStyle { $0.textColor = c } }
    }

    @ViewBuilder private var background: some View {
        MText(localized("Box color under the text (crossed out means no background)"), size: 13, color: Theme.text2)
        Swatches(selected: ed.style.boxOpacity == 0 ? nil : ed.style.boxColor, withNone: true,
                 onNone: { ed.changeStyle { $0.boxOpacity = 0 } }) { c in
            ed.changeStyle {
                $0.boxColor = c
                if $0.boxOpacity == 0 { $0.boxOpacity = 60 }
            }
        }
        SliderRow(title: localized("Box opacity (0 means no background)"), range: 0...100,
                  value: styleBinding(\.boxOpacity),
                  format: { "\(Int($0))%" }, onEnd: { ed.endStyleAdjustment() })
            .padding(.top, 4)
    }

    @ViewBuilder private var outline: some View {
        MText(localized("Outline color (crossed out means no outline)"), size: 13, color: Theme.text2)
        Swatches(selected: ed.style.outline ? ed.style.outlineColor : nil, withNone: true,
                 onNone: { ed.changeStyle { $0.outline = false } }) { c in
            ed.changeStyle {
                $0.outlineColor = c
                $0.outline = true
            }
        }
    }

    @ViewBuilder private var position: some View {
        MText(localized("Drag the subtitle on the video with a finger. With two fingers, change size and rotation, like in stories."), size: 12, color: Theme.text2)
        TileGrid(columns: 4) {
            posTile("ic_up", localized("Top"), 12)
            posTile("ic_record", localized("Center"), 50)
            posTile("ic_down", localized("Bottom"), 80)
            Tile(icon: "ic_undo", label: localized("Reset")) {
                ed.changeStyle {
                    $0.posPct = 80
                    $0.posXPct = 50
                    $0.rotDeg = 0
                }
            }
        }
        SliderRow(title: localized("Horizontal"), range: 0...100, value: styleBinding(\.posXPct),
                  format: { "\(Int($0))%" }, onEnd: { ed.endStyleAdjustment() })
        SliderRow(title: localized("Vertical"), range: 0...100, value: styleBinding(\.posPct),
                  format: { "\(Int($0))%" }, onEnd: { ed.endStyleAdjustment() })
        SliderRow(title: localized("Rotation"), range: -180...180, value: styleBinding(\.rotDeg),
                  format: { "\(Int($0))°" }, onEnd: { ed.endStyleAdjustment() })
        SliderRow(title: localized("Maximum width"), range: 40...100, value: styleBinding(\.maxWidthPct),
                  format: { "\(Int($0))%" }, onEnd: { ed.endStyleAdjustment() })
    }

    /// A slider binding to a style value: a move changes the style live and becomes one Undo step when the
    /// finger is lifted (`onEnd` calls `endStyleAdjustment()`).
    private func styleBinding(_ key: WritableKeyPath<StyleSettings, Double>) -> Binding<Double> {
        Binding(get: { ed.style[keyPath: key] }, set: { v in ed.adjustStyle { $0[keyPath: key] = v } })
    }

    private func probeStyle(_ family: String) -> StyleSettings {
        var s = StyleSettings()
        s.family = family
        s.bold = false
        return s
    }

    private func posTile(_ icon: String, _ label: String, _ v: Double) -> some View {
        Tile(icon: icon, label: label, selected: abs(ed.style.posPct - v) < 3 && ed.style.posXPct == 50) {
            ed.changeStyle {
                $0.posPct = v
                $0.posXPct = 50
            }
        }
    }
}
