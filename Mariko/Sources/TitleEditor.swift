import SwiftUI
import UIKit

/// A text that is being written in its window: a new title or one of the project.
struct TitleDraft: Identifiable {
    let id = UUID()
    /// Nil for a new title.
    let titleID: UUID?
    let text: RichText
    /// The zoom at which `text` looks as the title does now.
    let scale: Double
}

extension Editor {
    /// Opens the window for a new title.
    func startTitle() {
        guard !project.clips.isEmpty else {
            showToast(localized("Add a video first"))
            return
        }
        pause()
        titleDraft = TitleDraft(titleID: nil, text: RichText(""), scale: 1)
    }

    /// Opens the window with the text of the selected title.
    func editTitle() {
        guard let i = titleIndex else { return }
        pause()
        let t = project.titles[i]
        if let rich = t.rich {
            titleDraft = TitleDraft(titleID: t.id, text: rich, scale: t.style.scale)
        } else {
            let (text, scale) = RichText.converted(from: t, canvas: fitCanvas)
            titleDraft = TitleDraft(titleID: t.id, text: text, scale: scale)
        }
    }

    /// Puts the written text on the video. One step of undo.
    func finish(_ draft: TitleDraft, with written: RichText) {
        titleDraft = nil
        let text = written.trimmed
        guard !text.isBlank, text != draft.text else { return }
        guard let id = draft.titleID else {
            addTitle(text)
            return
        }
        selectedTitle = id
        updateTitle { t in
            t.setScale(draft.scale)
            t.write(text)
        }
    }
}

/// The text view of the window with the look of what is selected in it.
@MainActor
final class TitleWriter: NSObject, ObservableObject, UITextViewDelegate {
    let view: UITextView
    /// The look of the selected letters, or of the next one.
    @Published private(set) var look: RichText.Look
    @Published private(set) var alignment: RichText.Alignment
    @Published private(set) var list: TextList?
    @Published private(set) var isBlank: Bool
    @Published private(set) var isChanged = false

    init(_ text: RichText) {
        look = text.runs.last?.look ?? RichText.Look()
        alignment = text.alignment
        isBlank = text.isBlank
        // The same layout as on the video, see `RichText.Sheet`.
        let storage = NSTextStorage(attributedString: text.attributed), manager = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: RichText.width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        container.widthTracksTextView = false
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        view = UITextView(frame: CGRect(x: 0, y: 0, width: RichText.width, height: 200), textContainer: container)
        super.init()
        view.delegate = self
        view.backgroundColor = .clear
        view.textContainerInset = .zero
        view.contentInset = .zero
        view.isScrollEnabled = true
        view.alwaysBounceVertical = true
        view.allowsEditingTextAttributes = false
        view.smartInsertDeleteType = .no
        view.keyboardAppearance = .dark
        view.accessibilityLabel = localized("Title text")
        view.accessibilityIdentifier = "title.text"
        view.selectedRange = NSRange(location: storage.length, length: 0)
        typeWithLook()
        list = TextList.kind(in: view.text, at: view.selectedRange)
    }

    var text: RichText { RichText(view.attributedText, alignment: alignment) }

    // MARK: Look

    /// Changes the selected letters; without a selection, the whole text and what is typed next.
    func change(_ change: (inout RichText.Look) -> Void) {
        let storage = view.textStorage, all = NSRange(location: 0, length: storage.length)
        let range = view.selectedRange.length > 0 ? view.selectedRange : all
        storage.beginEditing()
        storage.enumerateAttribute(.look, in: range) { value, part, _ in
            var look = (value as? LookBox)?.look ?? self.look
            change(&look)
            write(look, to: part)
        }
        storage.endEditing()
        change(&look)
        typeWithLook()
        finishChange()
    }

    func align(_ alignment: RichText.Alignment) {
        self.alignment = alignment
        view.textStorage.addAttribute(.paragraphStyle, value: alignment.paragraph, range: NSRange(location: 0, length: view.textStorage.length))
        typeWithLook()
        finishChange()
    }

    private func write(_ look: RichText.Look, to range: NSRange) {
        var a = look.attributes
        a[.paragraphStyle] = alignment.paragraph
        view.textStorage.setAttributes(a, range: range)
    }

    private func typeWithLook() {
        var a = look.attributes
        a[.paragraphStyle] = alignment.paragraph
        view.typingAttributes = a
    }

    // MARK: Lists

    func toggle(_ list: TextList) {
        make(list.toggled(in: view.text, at: view.selectedRange))
        finishChange()
    }

    /// Makes edits given from the last to the first; the selection stays on the same letters.
    private func make(_ edits: [TextList.Edit]) {
        guard !edits.isEmpty else { return }
        var selection = view.selectedRange
        let storage = view.textStorage
        for e in edits {
            let at = min(e.range.location, max(0, storage.length - 1))
            let near = storage.length > 0 ? (storage.attribute(.look, at: at, effectiveRange: nil) as? LookBox)?.look : nil
            var a = (near ?? look).attributes
            a[.paragraphStyle] = alignment.paragraph
            storage.replaceCharacters(in: e.range, with: NSAttributedString(string: e.text, attributes: a))
            let grown = (e.text as NSString).length - e.range.length
            if e.range.location <= selection.location {
                selection.location = max(e.range.location, selection.location + grown)
            } else if e.range.location < NSMaxRange(selection) {
                selection.length = max(0, selection.length + grown)
            }
        }
        view.selectedRange = selection
        typeWithLook()
    }

    // MARK: UITextViewDelegate

    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        if text == "\n", let edit = TextList.afterReturn(in: textView.text, at: range) {
            make([edit])
            // The new line is where typing goes on.
            view.selectedRange = NSRange(location: edit.range.location + (edit.text as NSString).length, length: 0)
            make(TextList.renumbered(view.text))
            finishChange()
            return false
        }
        if text.isEmpty, let edit = TextList.deletingMark(in: textView.text, range: range) {
            make([edit])
            make(TextList.renumbered(view.text))
            finishChange()
            return false
        }
        return true
    }

    func textViewDidChange(_ textView: UITextView) {
        // Not while a letter of another keyboard is being composed.
        guard textView.markedTextRange == nil else { return }
        let storage = textView.textStorage
        var bare: [NSRange] = []
        storage.enumerateAttribute(.look, in: NSRange(location: 0, length: storage.length)) { value, part, _ in if value == nil { bare.append(part) } }
        // Pasted and dictated words come with a look of their own.
        for part in bare { write(look, to: part) }
        finishChange(byTyping: true)
    }

    func textViewDidChangeSelection(_ textView: UITextView) {
        let range = textView.selectedRange, storage = textView.textStorage
        if storage.length > 0 {
            let at = min(storage.length - 1, range.length > 0 ? range.location : max(0, range.location - 1))
            if let box = storage.attribute(.look, at: at, effectiveRange: nil) as? LookBox, box.look != look { look = box.look }
        }
        if textView.markedTextRange == nil { typeWithLook() }
        let list = TextList.kind(in: textView.text, at: range)
        if list != self.list { self.list = list }
    }

    private func finishChange(byTyping: Bool = false) {
        // The steps of the text view point at places that these edits have moved.
        if !byTyping { view.undoManager?.removeAllActions() }
        isChanged = true
        isBlank = view.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        list = TextList.kind(in: view.text, at: view.selectedRange)
    }
}

private struct WritingArea: UIViewRepresentable {
    let writer: TitleWriter

    func makeUIView(context: Context) -> UITextView {
        // The keyboard comes with the window.
        Task { @MainActor in writer.view.becomeFirstResponder() }
        return writer.view
    }

    func updateUIView(_ uiView: UITextView, context: Context) {}
}

/// The window where a title is written: the text as it will be on the video, and the buttons that change its look.
struct TitleEditorWindow: View {
    @ObservedObject var ed: Editor
    let draft: TitleDraft
    @StateObject private var writer: TitleWriter

    init(ed: Editor, draft: TitleDraft) {
        _ed = ObservedObject(wrappedValue: ed)
        self.draft = draft
        _writer = StateObject(wrappedValue: TitleWriter(draft.text))
    }

    /// Dark letters are written on a light sheet.
    private var isSheetLight: Bool { Theme.contrast(writer.look.color, Theme.surface2ARGB) < 2 }

    var body: some View {
        GeometryReader { geo in
            VStack(alignment: .leading, spacing: 8) {
                WindowTitle(title: draft.titleID == nil ? localized("New text") : localized("Text"), onClose: { ed.titleDraft = nil })
                WritingArea(writer: writer)
                    .frame(width: RichText.width)
                    .frame(maxWidth: .infinity, minHeight: 60, maxHeight: .infinity)
                    .padding(.vertical, 10)
                    .writingSheetLook(isLight: isSheetLight)
                if geo.size.height > 430 {
                    MText(localized("Select a word to change only it. Without a selection the whole text changes."), size: TextSize.secondary, color: Theme.text2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                marks
                ChipRow {
                    ForEach(Presets.fonts.indices, id: \.self) { k in
                        let f = Presets.fonts[k]
                        Chip(label: localized(f.0), selected: writer.look.family == f.1) { writer.change { $0.family = f.1 } }
                    }
                }
                sizeAndColor
                PrimaryButton(label: localized("Done"), fullWidth: true) { ed.finish(draft, with: writer.text) }
                    .disabled(writer.isBlank)
                    .opacity(writer.isBlank ? Metrics.disabledOpacity : 1)
                    .accessibilityIdentifier("title.done")
            }
            .padding(.horizontal, Metrics.padding)
            .padding(.top, 6)
            .padding(.bottom, 8)
        }
        .background(Theme.surface.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .presentationDetents([.large])
        .presentationBackground(Theme.surface)
        // A pull down must not throw the text away.
        .interactiveDismissDisabled(writer.isChanged)
    }

    private var marks: some View {
        HStack(spacing: 0) {
            mark("list.bullet", localized("List"), id: "bullets", isOn: writer.list == .bullets) { writer.toggle(.bullets) }
            mark("list.number", localized("Numbered list"), id: "numbers", isOn: writer.list == .numbers) { writer.toggle(.numbers) }
            mark("bold", localized("Bold"), id: "bold", isOn: writer.look.isBold) {
                let on = !writer.look.isBold
                writer.change { $0.isBold = on }
            }
            mark("italic", localized("Italic"), id: "italic", isOn: writer.look.isItalic) {
                let on = !writer.look.isItalic
                writer.change { $0.isItalic = on }
            }
            mark("underline", localized("Underlined"), id: "underline", isOn: writer.look.isUnderlined) {
                let on = !writer.look.isUnderlined
                writer.change { $0.isUnderlined = on }
            }
            mark(alignmentSymbol, alignmentName, id: "align", isOn: false) {
                let all = RichText.Alignment.allCases
                writer.align(all[(writer.alignment.rawValue + 1) % all.count])
            }
        }
    }

    private var alignmentSymbol: String {
        switch writer.alignment {
        case .leading: return "text.alignleft"
        case .center: return "text.aligncenter"
        case .trailing: return "text.alignright"
        }
    }

    private var alignmentName: String {
        switch writer.alignment {
        case .leading: return localized("Alignment: left")
        case .center: return localized("Alignment: center")
        case .trailing: return localized("Alignment: right")
        }
    }

    private func mark(_ symbol: String, _ label: String, id: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        SymbolButton(symbol: symbol, label: label, isOn: isOn, action: action)
            .frame(maxWidth: .infinity)
            .accessibilityIdentifier("title." + id)
    }

    private var sizeAndColor: some View {
        HStack(spacing: 6) {
            SymbolButton(symbol: "textformat.size.smaller", label: localized("Smaller letters")) { resize(by: -2) }
                .accessibilityIdentifier("title.smaller")
            MText("\(Int(writer.look.size.rounded()))", bold: true).monospacedDigit().frame(minWidth: 26)
                .accessibilityLabel(localized("Size") + " \(Int(writer.look.size.rounded()))")
            SymbolButton(symbol: "textformat.size.larger", label: localized("Larger letters")) { resize(by: 2) }
                .accessibilityIdentifier("title.larger")
            ColorRow(colors: TitleLookControls.colors, selected: writer.look.color) { c in writer.change { $0.color = c } }
        }
    }

    private func resize(by step: Double) {
        writer.change { $0.size = min(RichText.Look.sizes.upperBound, max(RichText.Look.sizes.lowerBound, $0.size.rounded() + step)) }
    }
}
