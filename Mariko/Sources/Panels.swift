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
        case .layers: return localized("Layers")
        default: return localized("Subtitles")
        }
    }

    /// Overlay, text and stickers are opened from the page of layers.
    private var layerPanel: Bool { [.overlay, .titles, .stickers].contains(panel) }

    var body: some View {
        // The panel itself stays alive under an open tool, so its scroll is the same after returning.
        let contentHeight = max(120, maxHeight - Metrics.touch - 9)
        VStack(spacing: 0) {
            header
            if let tool = ed.adjust {
                ToolControls(maxHeight: contentHeight) { AdjustContent(ed: ed, tool: tool) }.id(tool.title)
            }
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
                    case .layers: LayersPanel(ed: ed)
                    }
                }
                .padding(.bottom, 12)
            }
            .scrollIndicators(.automatic)
            .scrollDismissesKeyboard(.interactively)
            // The same height for every tool, so switching tools does not move the preview or the timeline.
            .frame(minHeight: isAside ? 0 : 80, maxHeight: contentHeight)
            .stepsAside(isAside)
        }
        .padding(.horizontal, Metrics.padding)
        .padding(.top, 2)
        .panelLook()
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    private var isAside: Bool { ed.adjust != nil || ed.isPanelFolded }

    @ViewBuilder private var header: some View {
        if let tool = ed.adjust {
            PanelHeader(title: tool.title, onBack: { ed.closeAdjust(.discard) }) { ed.closeAdjust(.keep) }
        } else {
            PanelHeader(title: title, isFolded: ed.isPanelFolded, onFold: { ed.setPanelFolded($0) },
                        onBack: layerPanel ? { withAnimation(ModeMotion.change) { ed.panel = .layers } } : nil) { close() }
        }
    }

    private func close() {
        withAnimation(ModeMotion.change) { ed.closePanel() }
    }
}

/// The controls of the tool that is open in the panel.
struct AdjustContent: View {
    @ObservedObject var ed: Editor
    let tool: AdjustTool

    var body: some View {
        switch tool {
        case .color(let target): ColorControls(ed: ed, target: target)
        case .chroma(let i): ChromaControls(ed: ed, index: i)
        case .backdrop: BackdropControls(ed: ed)
        case .stabilize: StabilizeControls(ed: ed)
        case .reframe: ReframeControls(ed: ed)
        case .volume: ClipVolumeControls(ed: ed)
        case .speedCurve: SpeedCurveControls(ed: ed)
        case .videoProcessing: SoundProcessingChoices(current: ed.project.videoFx) { ed.setVideoFx($0) }
        case .videoSound: VideoSoundControls(ed: ed)
        case .trackProcessing(let i):
            if let track = ed.project.audios[safe: i] { SoundProcessingChoices(current: track.fx) { k in ed.updateTrack(i) { $0.fx = k } } }
        case .trackSound(let i): TrackSoundControls(ed: ed, index: i)
        }
    }
}

extension Editor {
    /// The tab the open panel belongs to.
    var openTab: Panel? {
        switch panel {
        case .style: return .captions
        case .overlay, .titles, .stickers: return .layers
        default: return panel
        }
    }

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
        if openTab != p {
            panel = p
        } else if isPanelFolded {
            isPanelFolded = false
        } else {
            closePanel()
        }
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
                MText(localized("No subtitles yet. The app recognizes speech right on the phone."), size: TextSize.secondary, color: Theme.text2)
                PrimaryButton(label: localized("Create subtitles from speech"), fullWidth: true) { askRecognize() }
            }
            TextField("", text: $draft, prompt: Text(verbatim: localized("No subtitle here — tap \"Add\"")).foregroundColor(Theme.text2), axis: .vertical)
                .lineLimit(1...3)
                .focused($editing)
                .disabled(ed.activeCue == nil)
                .fieldLook()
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
                    MText(localized("Subtitle timing — drag the edges on the track or adjust with the buttons"), size: TextSize.caption, color: Theme.text2)
                    timingRow(localized("Start"), q.start, start: true)
                    timingRow(localized("End"), q.end, start: false)
                }
                .card()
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
        .dialog(localized("Word highlight shift"), isPresented: $shiftOpen,
                message: localized("If the highlighted word runs ahead of the voice, shift it later. If it lags, shift it earlier."), actions: [
                    DialogAction(label: localized("Earlier by 100 ms")) { ed.shiftWords(ms: -100) },
                    DialogAction(label: localized("Later by 100 ms")) { ed.shiftWords(ms: 100) },
                    .cancel(),
                ])
        .dialog(localized("Delete all subtitles?"), isPresented: $confirmClear, actions: [
            DialogAction(label: localized("Delete"), kind: .danger) { ed.clearAllCues(); syncDraft() },
            .cancel(),
        ])
        .dialog(localized("Subtitles already exist"), isPresented: $confirmRecognize,
                message: localized("Current subtitles (and your edits) will be created again. You can undo with the arrow at the top."),
                actions: recognizeAnswers)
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

    private var recognizeAnswers: [DialogAction] {
        let hasNew = ed.project.clips.contains { $0.cues.isEmpty }
        return (hasNew ? [DialogAction(label: localized("Only new parts")) { ed.recognize(replaceAll: false) }] : [])
            + [DialogAction(label: localized("Replace all")) { ed.recognize(replaceAll: true) }, .cancel()]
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
            MText(label, size: TextSize.secondary, color: Theme.text2).frame(width: 52, alignment: .leading)
            MText(TimeFmt.precise(value), bold: true).monospacedDigit()
            Spacer(minLength: 0)
            Chip(label: localized("−0.1 s")) { ed.nudge(start: start, delta: -0.1) }
            Chip(label: localized("+0.1 s")) { ed.nudge(start: start, delta: 0.1) }
        }
    }

    private func askRecognize() {
        if ed.cueCount == 0 { ed.recognize(replaceAll: true) } else { confirmRecognize = true }
    }

    private var allTextEditor: some View {
        VStack(alignment: .leading, spacing: 8) {
            WindowTitle(title: localized("All subtitle text"), closeLabel: localized("Cancel"), onClose: { editAll = false })
            MText(localized("One line is one subtitle. Lines can be changed, but not added or removed."), size: TextSize.secondary, color: Theme.text2)
            TextEditor(text: $allText)
                .scrollContentBackground(.hidden)
                .fieldLook()
            PrimaryButton(label: localized("Save"), fullWidth: true) {
                ed.replaceAllTexts(allText.components(separatedBy: "\n"))
                editAll = false
                syncDraft()
            }
        }
        .padding(Metrics.padding)
        .background(Theme.bg.ignoresSafeArea())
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
        VStack(alignment: .leading, spacing: 8) {
            WindowTitle(title: localized("All subtitles"), onClose: { dismiss() })
            ScrollView {
                LazyVStack(spacing: Metrics.gap) {
                    ForEach(Array(ed.project.globalCues().enumerated()), id: \.offset) { _, q in
                        ListRow(title: q.text, subtitle: TimeFmt.tenths(q.start), fill: Theme.surface) {
                            ed.seek(to: q.start + 0.001)
                            dismiss()
                        }
                    }
                }
            }
        }
        .padding(.horizontal, Metrics.padding)
        .padding(.top, 8)
        .background(Theme.bg.ignoresSafeArea())
        .preferredColorScheme(.dark)
    }
}

// MARK: - Style

/// Template card: drawn with the same renderer as the video.
struct PresetCard: View {
    let style: StyleSettings
    var text: String = localized("Hello")
    var active: Int = -1
    @Environment(\.displayScale) private var scale

    static let size = CGSize(width: 104, height: 64)

    var body: some View {
        let w = Self.size.width, h = Self.size.height
        var s = style
        s.sizePct = active >= 0 ? 17 : 20
        s.posPct = 50
        s.posXPct = 50
        s.rotDeg = 0
        s.maxWidthPct = 96
        return ZStack {
            LinearGradient(colors: [Color(argb: 0xFF5B7BA8), Color(argb: 0xFF2B3550)], startPoint: .topLeading, endPoint: .bottomTrailing)
            if let r = SubtitleRenderer.render(text, style: s, canvas: CGSize(width: w * scale, height: h * scale), active: active) {
                Image(decorative: r.image, scale: scale)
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
    @State private var deletingFont: FontStore.Installed?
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
        .dialog(localized("Style name"), isPresented: $naming, placeholder: localized("My style"), text: $newName, actions: [
            DialogAction(label: localized("Save")) {
                let n = newName.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !n.isEmpty else { return }
                mine.removeAll { $0.name == n }
                mine.append(.init(name: n, style: ed.style))
                StyleSettings.saveMine(mine)
            },
            .cancel(),
        ])
        .dialog(localized("Delete this style?"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                message: deleting?.name ?? "", actions: [
                    DialogAction(label: localized("Delete"), kind: .danger) { [deleting = deleting] in
                        mine.removeAll { $0.name == deleting?.name }
                        StyleSettings.saveMine(mine)
                    },
                    .cancel(),
                ])
    }

    private func card(_ style: StyleSettings, _ name: String, active: Int = -1, text: String = localized("Hello"), selected: Bool = false,
                      action: @escaping () -> Void) -> some View {
        PictureTile(label: name, width: PresetCard.size.width, height: PresetCard.size.height, selected: selected, action: action) {
            PresetCard(style: style, text: text, active: active)
        }
    }

    @ViewBuilder private var templates: some View {
        HStack(spacing: 8) {
            Chip(label: localized("No background"), selected: ed.style.boxOpacity == 0) {
                ed.changeStyle { $0.boxOpacity = $0.boxOpacity == 0 ? 60 : 0 }
            }
            Chip(label: localized("Outline"), selected: ed.style.outline) { ed.changeStyle { $0.outline.toggle() } }
        }
        MText(localized("Templates: font, colors and word highlight at once"), size: TextSize.secondary, color: Theme.text2)
        FlowLayout(spacing: 8) {
            ForEach(Presets.templateNames.indices, id: \.self) { i in
                card(Presets.template(ed.style, i), localized(Presets.templateNames[i]), active: 1, text: localized("This word")) {
                    ed.changeStyle { $0.applyFull(Presets.template($0, i)) }
                }
            }
        }
        MText(localized("My styles"), size: TextSize.secondary, color: Theme.text2)
        FlowLayout(spacing: 6) {
            SecondaryButton(icon: "ic_add", label: localized("Save current")) {
                newName = ""
                naming = true
            }
            .fixedSize()
            ForEach(mine) { m in
                Chip(label: m.name) { ed.changeStyle { $0.applyFull(m.style) } }
                    .simultaneousGesture(LongPressGesture().onEnded { _ in deleting = m })
            }
        }
        MText(localized("Ready-made looks (appearance only)"), size: TextSize.secondary, color: Theme.text2)
        FlowLayout(spacing: 8) {
            ForEach(Presets.names.indices, id: \.self) { i in
                card(Presets.look(ed.style, i), localized(Presets.names[i])) {
                    ed.changeStyle { $0.applyLook(Presets.look($0, i)) }
                }
            }
        }
    }

    @ViewBuilder private var highlight: some View {
        MText(localized("The word being spoken is highlighted in the subtitle:"), size: TextSize.secondary, color: Theme.text2)
        FlowLayout(spacing: 8) {
            ForEach(Presets.highlightNames.indices, id: \.self) { i in
                let demo: StyleSettings = { var d = ed.style; d.hlMode = i; return d }()
                card(demo, localized(Presets.highlightNames[i]), active: 1, text: localized("This word"), selected: i == ed.style.hlMode) {
                    ed.changeStyle { $0.hlMode = i }
                }
            }
        }
        if ed.style.hlMode != 0 && ed.style.hlMode != 5 {
            MText(localized("Highlight color"), size: TextSize.secondary, color: Theme.text2).padding(.top, 6)
            Swatches(selected: ed.style.hlColor) { c in ed.changeStyle { $0.hlColor = c } }
        }
        KeywordStyle(ed: ed)
    }

    @ViewBuilder private var font: some View {
        TileLayout(labels: Presets.fonts.map { localized($0.0) }) {
            ForEach(Presets.fonts, id: \.1) { f in
                ActionTile(glyph: localized("Aa"), glyphFont: Font(SubtitleRenderer.font(probeStyle(f.1), size: 22) as CTFont),
                     label: localized(f.0), selected: f.1 == ed.style.family) {
                    ed.changeStyle { $0.family = f.1 }
                }
            }
        }
        MText(localized("Own fonts"), size: TextSize.secondary, color: Theme.text2).padding(.top, 6)
        TileLayout(labels: userFonts.map(\.name) + [localized("Own font")]) {
            ForEach(userFonts) { f in
                ActionTile(glyph: localized("Aa"), glyphFont: Font(SubtitleRenderer.font(probeStyle(f.family), size: 22) as CTFont),
                     label: f.name, selected: f.family == ed.style.family) {
                    ed.changeStyle { $0.family = f.family }
                }
                .simultaneousGesture(LongPressGesture().onEnded { _ in deletingFont = f })
                .accessibilityAction(named: localized("Delete")) { deletingFont = f }
            }
            ActionTile(icon: "ic_add", label: localized("Own font")) { fontImport = true }
        }
        .onAppear { userFonts = FontStore.installed() }
        .dialog(localized("Delete this font?"), isPresented: Binding(get: { deletingFont != nil }, set: { if !$0 { deletingFont = nil } }),
                message: deletingFont?.name ?? "", actions: [
                    DialogAction(label: localized("Delete"), kind: .danger) { [deletingFont = deletingFont] in
                        guard let f = deletingFont else { return }
                        FontStore.remove(f)
                        if ed.style.family == f.family { ed.changeStyle { $0.family = "sans-serif" } }
                        userFonts = FontStore.installed()
                    },
                    .cancel(),
                ])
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
        TileLayout(labels: [localized("Bold"), localized("Italic")]) {
            ActionTile(glyph: localized("B"), glyphFont: AppFont.extraBold(22), label: localized("Bold"), selected: ed.style.bold) { ed.changeStyle { $0.bold.toggle() } }
            ActionTile(glyph: localized("I"), glyphFont: AppFont.regular(22).italic(), label: localized("Italic"), selected: ed.style.italic) { ed.changeStyle { $0.italic.toggle() } }
        }
        .padding(.top, 2)
        // One slider move or one -/+ press is one Undo step.
        FineSliderRow(title: localized("Text size (% of frame height)"), range: 2...16, step: 0.1, value: ed.style.sizePct,
                      format: { TimeFmt.decimal($0, places: 1) + "%" },
                      onChange: { v in ed.adjustStyle { $0.sizePct = v } },
                      onStep: { v in ed.changeStyle { $0.sizePct = v } },
                      onEnd: { ed.endStyleAdjustment() })
        // Scale enlarges the laid-out subtitle without changing its line breaks, like two fingers on the video.
        FineSliderRow(title: localized("Scale"), range: 20...800, step: 1, value: ed.style.scale * 100,
                      format: { TimeFmt.decimal($0, places: 0) + "%" },
                      onChange: { v in ed.adjustStyle { $0.scale = v / 100 } },
                      onStep: { v in ed.changeStyle { $0.scale = v / 100 } },
                      onEnd: { ed.endStyleAdjustment() })
    }

    @ViewBuilder private var color: some View {
        MText(localized("Text color"), size: TextSize.secondary, color: Theme.text2)
        Swatches(selected: ed.style.textColor) { c in ed.changeStyle { $0.textColor = c } }
    }

    @ViewBuilder private var background: some View {
        MText(localized("Box color under the text (crossed out means no background)"), size: TextSize.secondary, color: Theme.text2)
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
        MText(localized("Outline color (crossed out means no outline)"), size: TextSize.secondary, color: Theme.text2)
        Swatches(selected: ed.style.outline ? ed.style.outlineColor : nil, withNone: true,
                 onNone: { ed.changeStyle { $0.outline = false } }) { c in
            ed.changeStyle {
                $0.outlineColor = c
                $0.outline = true
            }
        }
    }

    @ViewBuilder private var position: some View {
        MText(localized("Drag the subtitle on the video with a finger. With two fingers, change size and rotation, like in stories."), size: TextSize.secondary, color: Theme.text2)
        TileLayout(labels: [localized("Top"), localized("Center"), localized("Bottom"), localized("Reset")]) {
            posTile("ic_up", localized("Top"), 12)
            posTile("ic_record", localized("Center"), 50)
            posTile("ic_down", localized("Bottom"), 80)
            ActionTile(icon: "ic_undo", label: localized("Reset")) {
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
        ActionTile(icon: icon, label: label, selected: abs(ed.style.posPct - v) < 3 && ed.style.posXPct == 50) {
            ed.changeStyle {
                $0.posPct = v
                $0.posXPct = 50
            }
        }
    }
}
