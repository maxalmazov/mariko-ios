import SwiftUI
import UniformTypeIdentifiers

/// Bottom panel frame: title, a check button that closes it, and content capped at 40% of the screen.
struct PanelHost: View {
    @ObservedObject var ed: Editor
    let panel: Panel
    let maxHeight: CGFloat
    let onPickVideo: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                MText(panel == .video ? L("Video") : L("Subtitles"), size: 15, bold: true)
                Spacer()
                IconButton(icon: "ic_check", tint: Theme.accent) { close() }
            }
            .frame(height: 44)
            ScrollView {
                Group {
                    switch panel {
                    case .video: VideoPanel(ed: ed, onPickVideo: onPickVideo)
                    case .captions: SubTabs(ed: ed, tab: 0) { CaptionsPanel(ed: ed) }
                    case .style: SubTabs(ed: ed, tab: 1) { StylePanel(ed: ed) }
                    }
                }
                .padding(.bottom, 12)
            }
            .scrollIndicators(.hidden)
            .frame(maxHeight: maxHeight)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 14)
        .padding(.top, 4)
    }

    private func close() {
        if panel == .captions || panel == .style {
            // Drop empty subtitles when leaving the editor.
            for i in ed.project.clips.indices {
                ed.project.clips[i].cues.removeAll { $0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            }
            ed.scheduleAutosave()
        }
        hideKeyboard()
        ed.panel = nil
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
            Segmented(names: [L("Text and timing"), L("Style")], selected: tab) { k in
                hideKeyboard()
                ed.panel = k == 0 ? .captions : .style
            }
            content()
        }
    }
}

// MARK: - Video

struct VideoPanel: View {
    @ObservedObject var ed: Editor
    let onPickVideo: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let i = ed.selectedClipIndex {
                let c = ed.project.clips[i]
                MText(L("Part %d of %d", i + 1, ed.project.clips.count) + " · " + TimeFmt.clock(c.duration)
                      + " · \(Int(c.dispW))×\(Int(c.dispH))" + (c.hasAudio ? "" : " · " + L("no sound")),
                      size: 13, color: Theme.text2)
                HStack(spacing: 8) {
                    BigAction(icon: "ic_cut", label: L("Split")) { ed.splitClip() }
                    BigAction(icon: "ic_delete", label: L("Delete part"), danger: true) { ed.deleteClip() }
                    BigAction(icon: "ic_add", label: L("Add video"), action: onPickVideo)
                }
                .padding(.top, 2)
                HStack(spacing: 8) {
                    BigAction(icon: "ic_speed", label: L("Speed %@", SpeedFmt.label(c.speed))) { speedSheet(c.speed) }
                    BigAction(icon: "ic_back", label: L("Move left")) { ed.moveClip(-1) }
                    BigAction(icon: "ic_forward", label: L("Move right")) { ed.moveClip(1) }
                }
                MText(L("Drag the edges of the selected part on the timeline to trim its start and end."), size: 12, color: Theme.text2)
                    .padding(.top, 4)
            } else {
                MText(L("No video yet."), size: 14, color: Theme.text2)
                ActionChip(icon: "ic_add", label: L("Choose from the gallery"), action: onPickVideo)
            }
        }
    }

    private func speedSheet(_ cur: Double) {
        ed.sheet = ActionSheetContent(title: L("Speed"), actions: SpeedFmt.values.map { v in
            SheetAction(icon: "ic_speed", title: SpeedFmt.label(v),
                        subtitle: v < 1 ? L("Slow motion") : v > 1 ? L("Fast forward") : L("Normal"),
                        selected: abs(v - cur) < 0.01) { ed.setSpeed(v) }
        })
    }
}

// MARK: - Subtitles: text and timing

struct CaptionsPanel: View {
    @ObservedObject var ed: Editor
    @FocusState private var editing: Bool
    @State private var draft = ""
    @State private var editAll = false
    @State private var allText = ""
    @State private var showList = false
    @State private var shiftOpen = false
    @State private var shiftMs: Double = 0
    @State private var importing = false
    @State private var confirmClear = false
    @State private var confirmRecognize = false
    @State private var srtFile: SrtDocument?

    private var activeID: UUID? {
        guard let a = ed.activeCue else { return nil }
        return ed.project.clips[a.clip].cues[a.cue].id
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if ed.cueCount == 0 {
                MText(L("No subtitles yet. The app recognizes speech right on the phone."), size: 13, color: Theme.text2)
                PrimaryButton(label: L("Create subtitles from speech"), height: 46, fullWidth: true) { askRecognize() }
            }
            TextField("", text: $draft, prompt: Text(verbatim: L("No subtitle here — tap \"Add\"")).foregroundColor(Theme.text2), axis: .vertical)
                .font(AppFont.regular(16))
                .foregroundStyle(Theme.text)
                .lineLimit(1...3)
                .focused($editing)
                .disabled(ed.activeCue == nil)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(RoundedRectangle(cornerRadius: 10).fill(Theme.surface2))
                .onChange(of: draft) { _, t in
                    guard let a = ed.activeCue, ed.project.clips[a.clip].cues[a.cue].text != t else { return }
                    ed.updateCueText(t)
                }
                .onChange(of: editing) { _, f in if f { ed.pause() } }
                .onChange(of: activeID) { _, _ in syncDraft() }
                .onAppear { syncDraft() }

            HStack(spacing: 8) {
                BigAction(icon: "ic_add", label: L("Add")) { ed.addCue(); syncDraft(); editing = true }
                BigAction(icon: "ic_cut", label: L("Split")) { ed.splitCue(); syncDraft() }
                BigAction(icon: "ic_delete", label: L("Delete"), danger: true) { ed.deleteCue(); syncDraft() }
            }

            if let a = ed.activeCue {
                let q = ed.project.clips[a.clip].cues[a.cue]
                VStack(alignment: .leading, spacing: 6) {
                    MText(L("Subtitle timing — drag the edges on the track or adjust with the buttons"), size: 11, color: Theme.text2)
                    timingRow(L("Start"), q.start, start: true)
                    timingRow(L("End"), q.end, start: false)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(RoundedRectangle(cornerRadius: 16).fill(Theme.surface2))
            }

            SwitchRow(title: L("Show subtitles on the video"),
                      subtitle: ed.project.burn ? L("They will be burned into the final video") : L("The final video will have no subtitles"),
                      isOn: Binding(get: { ed.project.burn }, set: { ed.project.burn = $0; ed.scheduleAutosave() }))
            ActionChip(icon: "ic_list", label: L("More: list, all text, .srt, word shift…")) { moreSheet() }
        }
        .sheet(isPresented: $showList) { CueListView(ed: ed) }
        .sheet(isPresented: $editAll) { allTextEditor }
        .alert(L("Word highlight shift"), isPresented: $shiftOpen) {
            Button(L("Earlier by 100 ms")) { ed.shiftWords(ms: -100) }
            Button(L("Later by 100 ms")) { ed.shiftWords(ms: 100) }
            Button(L("Cancel"), role: .cancel) {}
        } message: {
            Text(verbatim: L("If the highlighted word runs ahead of the voice, shift it later. If it lags, shift it earlier."))
        }
        .alert(L("Delete all subtitles?"), isPresented: $confirmClear) {
            Button(L("Delete"), role: .destructive) { ed.clearAllCues(); syncDraft() }
            Button(L("Cancel"), role: .cancel) {}
        }
        .alert(L("Subtitles already exist"), isPresented: $confirmRecognize) {
            if ed.project.clips.contains(where: { $0.cues.isEmpty }) {
                Button(L("Only new parts")) { ed.recognize(replaceAll: false) }
            }
            Button(L("Replace all")) { ed.recognize(replaceAll: true) }
            Button(L("Cancel"), role: .cancel) {}
        } message: {
            Text(verbatim: L("Current subtitles (and your edits) will be created again. You can undo with the arrow at the top."))
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [UTType(filenameExtension: "srt") ?? .plainText, .plainText]) { r in
            if case .success(let url) = r {
                let ok = url.startAccessingSecurityScopedResource()
                defer { if ok { url.stopAccessingSecurityScopedResource() } }
                if let t = try? String(contentsOf: url, encoding: .utf8) { ed.importSrt(t) }
            }
        }
        .fileExporter(isPresented: Binding(get: { srtFile != nil }, set: { if !$0 { srtFile = nil } }),
                      document: srtFile, contentType: UTType(filenameExtension: "srt") ?? .plainText,
                      defaultFilename: "subtitles.srt") { _ in }
    }

    private func syncDraft() {
        guard let a = ed.activeCue else {
            draft = ""
            return
        }
        let t = ed.project.clips[a.clip].cues[a.cue].text
        if draft != t { draft = t }
    }

    private func timingRow(_ label: String, _ value: Double, start: Bool) -> some View {
        HStack(spacing: 8) {
            MText(label, size: 13, color: Theme.text2).frame(width: 64, alignment: .leading)
            MText(TimeFmt.precise(value), size: 15, bold: true).monospacedDigit()
            Spacer(minLength: 0)
            Chip(label: L("−0.1 s")) { ed.nudge(start: start, delta: -0.1) }
            Chip(label: L("+0.1 s")) { ed.nudge(start: start, delta: 0.1) }
        }
    }

    private func askRecognize() {
        if ed.cueCount == 0 { ed.recognize(replaceAll: true) } else { confirmRecognize = true }
    }

    private func moreSheet() {
        ed.sheet = ActionSheetContent(title: L("Subtitles"), actions: [
            SheetAction(icon: "ic_list", title: L("List of all subtitles"), subtitle: L("Jump to any place")) { showList = true },
            SheetAction(icon: "ic_text", title: L("Edit all text"), subtitle: L("In one field")) {
                allText = ed.project.clips.flatMap { $0.cues.map(\.text) }.joined(separator: "\n")
                editAll = true
            },
            SheetAction(icon: "ic_forward", title: L("Word highlight shift"), subtitle: L("Highlight earlier or later")) { shiftOpen = true },
            SheetAction(icon: "ic_save", title: L("Save .srt"), subtitle: L("Subtitle file")) {
                if ed.cueCount == 0 { ed.showToast(L("No subtitles")) } else { srtFile = SrtDocument(text: ed.srtText()) }
            },
            SheetAction(icon: "ic_download", title: L("Load .srt"), subtitle: L("From an .srt file")) { importing = true },
            SheetAction(icon: "ic_mic", title: L("Recognize speech again"), subtitle: L("From the voice again")) { askRecognize() },
            SheetAction(icon: "ic_delete", title: L("Clear all subtitles"), subtitle: L("Delete everything"), danger: true) { confirmClear = true },
        ])
    }

    private var allTextEditor: some View {
        NavigationStack {
            TextEditor(text: $allText)
                .font(AppFont.regular(16))
                .scrollContentBackground(.hidden)
                .padding(12)
                .background(Theme.bg)
                .navigationTitle(L("All subtitle text"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button(L("Cancel")) { editAll = false } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(L("Save")) {
                            ed.replaceAllTexts(allText.components(separatedBy: "\n"))
                            editAll = false
                            syncDraft()
                        }
                    }
                }
                .safeAreaInset(edge: .top) {
                    MText(L("One line is one subtitle. Lines can be changed, but not added or removed."), size: 12, color: Theme.text2)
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
                ForEach(Array(CompositionBuilder.globalCues(ed.project.clips).enumerated()), id: \.offset) { _, q in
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
            .navigationTitle(L("All subtitles"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L("Done")) { dismiss() } } }
        }
        .preferredColorScheme(.dark)
    }
}

// MARK: - Style

/// Template card: drawn with the same renderer as the video.
struct PresetCard: View {
    let style: StyleSettings
    var text: String = L("Hello")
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
            RoundedRectangle(cornerRadius: 16)
                .fill(LinearGradient(colors: [Color(argb: 0xFF5B7BA8), Color(argb: 0xFF2B3550)], startPoint: .topLeading, endPoint: .bottomTrailing))
            if let r = SubtitleRenderer.render(text, style: s, canvas: CGSize(width: w * scale, height: h * scale), active: active) {
                Image(decorative: r.image, scale: scale)
            }
            if selected {
                RoundedRectangle(cornerRadius: 16).stroke(Theme.accent, lineWidth: 2.5)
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

    private let tabs1 = ["Templates", "Highlight", "Font", "Color"]
    private let tabs2 = ["Background", "Outline", "Position"]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Segmented(names: tabs1.map { L($0) }, selected: ed.styleTab < 4 ? ed.styleTab : -1) { ed.styleTab = $0 }
            Segmented(names: tabs2.map { L($0) }, selected: ed.styleTab >= 4 ? ed.styleTab - 4 : -1) { ed.styleTab = 4 + $0 }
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
        .alert(L("Style name"), isPresented: $naming) {
            TextField(L("My style"), text: $newName)
            Button(L("Save")) {
                let n = newName.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !n.isEmpty else { return }
                mine.removeAll { $0.name == n }
                mine.append(.init(name: n, style: ed.style))
                StyleSettings.saveMine(mine)
            }
            Button(L("Cancel"), role: .cancel) {}
        }
        .alert(L("Delete this style?"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button(L("Delete"), role: .destructive) {
                if let d = deleting {
                    mine.removeAll { $0.name == d.name }
                    StyleSettings.saveMine(mine)
                }
                deleting = nil
            }
            Button(L("Cancel"), role: .cancel) { deleting = nil }
        } message: {
            Text(verbatim: deleting?.name ?? "")
        }
    }

    private func card(_ style: StyleSettings, _ name: String, active: Int = -1, text: String = L("Hello"), selected: Bool = false,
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
            Chip(label: L("No background"), selected: ed.style.boxOpacity == 0) {
                ed.style.boxOpacity = ed.style.boxOpacity == 0 ? 60 : 0
            }
            Chip(label: L("Outline"), selected: ed.style.outline) { ed.style.outline.toggle() }
        }
        MText(L("Templates: font, colors and word highlight at once"), size: 12, color: Theme.text2)
        FlowLayout(spacing: 8) {
            ForEach(Presets.templateNames.indices, id: \.self) { i in
                card(Presets.template(ed.style, i), L(Presets.templateNames[i]), active: 1, text: L("This word")) {
                    ed.style.applyFull(Presets.template(ed.style, i))
                }
            }
        }
        MText(L("My styles"), size: 12, color: Theme.text2)
        FlowLayout(spacing: 6) {
            ActionChip(icon: "ic_add", label: L("Save current")) {
                newName = ""
                naming = true
            }
            .fixedSize()
            ForEach(mine) { m in
                Chip(label: m.name) { ed.style.applyFull(m.style) }
                    .simultaneousGesture(LongPressGesture().onEnded { _ in deleting = m })
            }
        }
        MText(L("Ready-made looks (appearance only)"), size: 12, color: Theme.text2)
        FlowLayout(spacing: 8) {
            ForEach(Presets.names.indices, id: \.self) { i in
                card(Presets.look(ed.style, i), L(Presets.names[i])) {
                    ed.style.applyLook(Presets.look(ed.style, i))
                }
            }
        }
    }

    @ViewBuilder private var highlight: some View {
        MText(L("The word being spoken is highlighted in the subtitle:"), size: 12, color: Theme.text2)
        FlowLayout(spacing: 8) {
            ForEach(Presets.highlightNames.indices, id: \.self) { i in
                let demo: StyleSettings = { var d = ed.style; d.hlMode = i; return d }()
                card(demo, L(Presets.highlightNames[i]), active: 1, text: L("This word"), selected: i == ed.style.hlMode) {
                    ed.style.hlMode = i
                }
            }
        }
        if ed.style.hlMode != 0 && ed.style.hlMode != 5 {
            MText(L("Highlight color"), size: 13, color: Theme.text2).padding(.top, 6)
            Swatches(selected: ed.style.hlColor) { ed.style.hlColor = $0 }
        }
    }

    @ViewBuilder private var font: some View {
        TileGrid(columns: 3) {
            ForEach(Presets.fonts, id: \.1) { f in
                Tile(glyph: L("Aa"), glyphFont: Font(SubtitleRenderer.font(probeStyle(f.1), size: 22) as CTFont),
                     label: L(f.0), selected: f.1 == ed.style.family) {
                    ed.style.family = f.1
                }
            }
        }
        HStack(spacing: 6) {
            Tile(glyph: L("B"), glyphFont: .system(size: 22, weight: .bold), label: L("Bold"), selected: ed.style.bold) { ed.style.bold.toggle() }
            Tile(glyph: L("I"), glyphFont: .system(size: 22).italic(), label: L("Italic"), selected: ed.style.italic) { ed.style.italic.toggle() }
        }
        .padding(.top, 2)
        SliderRow(title: L("Text size (% of frame height)"), range: 2...16, step: 0.5,
                  value: Binding(get: { ed.style.sizePct }, set: { ed.style.sizePct = $0 }),
                  format: { String(format: "%.1f%%", $0) })
    }

    @ViewBuilder private var color: some View {
        MText(L("Text color"), size: 13, color: Theme.text2)
        Swatches(selected: ed.style.textColor) { ed.style.textColor = $0 }
    }

    @ViewBuilder private var background: some View {
        MText(L("Box color under the text (crossed out means no background)"), size: 13, color: Theme.text2)
        Swatches(selected: ed.style.boxOpacity == 0 ? nil : ed.style.boxColor, withNone: true,
                 onNone: { ed.style.boxOpacity = 0 }) { c in
            ed.style.boxColor = c
            if ed.style.boxOpacity == 0 { ed.style.boxOpacity = 60 }
        }
        SliderRow(title: L("Box opacity (0 means no background)"), range: 0...100,
                  value: Binding(get: { ed.style.boxOpacity }, set: { ed.style.boxOpacity = $0 }),
                  format: { "\(Int($0))%" })
            .padding(.top, 4)
    }

    @ViewBuilder private var outline: some View {
        MText(L("Outline color (crossed out means no outline)"), size: 13, color: Theme.text2)
        Swatches(selected: ed.style.outline ? ed.style.outlineColor : nil, withNone: true,
                 onNone: { ed.style.outline = false }) { c in
            ed.style.outlineColor = c
            ed.style.outline = true
        }
    }

    @ViewBuilder private var position: some View {
        MText(L("Drag the subtitle on the video with a finger. With two fingers, change size and rotation, like in stories."), size: 12, color: Theme.text2)
        TileGrid(columns: 4) {
            posTile("ic_up", L("Top"), 12)
            posTile("ic_record", L("Center"), 50)
            posTile("ic_down", L("Bottom"), 80)
            Tile(icon: "ic_undo", label: L("Reset")) {
                ed.style.posPct = 80
                ed.style.posXPct = 50
                ed.style.rotDeg = 0
            }
        }
        SliderRow(title: L("Horizontal"), range: 0...100, value: Binding(get: { ed.style.posXPct }, set: { ed.style.posXPct = $0 }),
                  format: { "\(Int($0))%" })
        SliderRow(title: L("Vertical"), range: 0...100, value: Binding(get: { ed.style.posPct }, set: { ed.style.posPct = $0 }),
                  format: { "\(Int($0))%" })
        SliderRow(title: L("Rotation"), range: -180...180, value: Binding(get: { ed.style.rotDeg }, set: { ed.style.rotDeg = $0 }),
                  format: { "\(Int($0))°" })
        SliderRow(title: L("Maximum width"), range: 40...100, value: Binding(get: { ed.style.maxWidthPct }, set: { ed.style.maxWidthPct = $0 }),
                  format: { "\(Int($0))%" })
    }

    private func probeStyle(_ family: String) -> StyleSettings {
        var s = StyleSettings()
        s.family = family
        s.bold = false
        return s
    }

    private func posTile(_ icon: String, _ label: String, _ v: Double) -> some View {
        Tile(icon: icon, label: label, selected: abs(ed.style.posPct - v) < 3 && ed.style.posXPct == 50) {
            ed.style.posPct = v
            ed.style.posXPct = 50
        }
    }
}
