import SwiftUI

/// The words of the line under the playhead: tap one to make it a key word, then choose an emoji for it.
struct KeywordEditor: View {
    @ObservedObject var ed: Editor
    let cue: Cue
    @State private var selected: Int?
    @State private var typed = ""

    var body: some View {
        let words = Cue.words(in: cue.text)
        VStack(alignment: .leading, spacing: 8) {
            MText(localized("Keywords — tap a word to mark it"), size: 11, color: Theme.text2)
            FlowLayout(spacing: 6) {
                ForEach(Array(words.enumerated()), id: \.offset) { i, word in
                    let mark = cue.mark(ofWord: i)
                    Chip(label: mark?.emoji.map { word + " " + $0 } ?? word, selected: mark != nil, size: 14, height: 36) {
                        if mark == nil { ed.markKeyword(i) }
                        // A second tap closes the settings of the word.
                        selected = selected == i && mark != nil ? nil : i
                    }
                    .accessibilityLabel(mark == nil ? word : localized("Keyword: %@", word))
                    .accessibilityValue(mark?.emoji ?? "")
                    .accessibilityHint(mark == nil ? localized("Marks the word as a keyword") : localized("Opens the emoji of the keyword"))
                }
            }
            if let i = selected, words.indices.contains(i), let mark = cue.mark(ofWord: i) { options(mark, word: words[i]) }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Metrics.radius).fill(Theme.surface2.opacity(0.5)))
        .onChange(of: cue.id) { _, _ in
            selected = nil
            typed = ""
        }
    }

    @ViewBuilder private func options(_ mark: WordMark, word: String) -> some View {
        let suggested = KeywordLexicon.shared.suggestions(for: word)
        let others = Self.palette.filter { !suggested.contains($0) }
        MText(localized("Emoji for \"%@\"", word), size: 12, color: Theme.text2)
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(suggested + others, id: \.self) { e in
                    Button { ed.setKeywordEmoji(e, word: mark.word) } label: {
                        Text(verbatim: e)
                            .font(.system(size: 26))
                            .frame(width: Metrics.touch, height: Metrics.touch)
                            .background(RoundedRectangle(cornerRadius: Metrics.radiusSmall)
                                .fill(mark.emoji == e ? Theme.accent : suggested.contains(e) ? Theme.surface2 : .clear))
                    }
                    .buttonStyle(PressStyle())
                    .accessibilityAddTraits(mark.emoji == e ? .isSelected : [])
                }
            }
        }
        HStack(spacing: 8) {
            // Any other emoji, from the keyboard.
            TextField("", text: $typed, prompt: Text(verbatim: localized("Other emoji")).foregroundColor(Theme.text2))
                .font(AppFont.regular(15))
                .foregroundStyle(Theme.text)
                .padding(.horizontal, 12)
                .frame(minHeight: Metrics.touch)
                .background(RoundedRectangle(cornerRadius: Metrics.radiusSmall).fill(Theme.surface2))
                .accessibilityLabel(localized("Other emoji"))
                .onChange(of: typed) { _, text in
                    guard !text.isEmpty else { return }
                    if let e = text.last(where: \.isEmojiPicture) {
                        ed.setKeywordEmoji(String(e), word: mark.word)
                        hideKeyboard()
                    }
                    typed = ""
                }
            if mark.emoji != nil {
                Chip(label: localized("No emoji"), size: 14, height: Metrics.touch) { ed.setKeywordEmoji(nil, word: mark.word) }
            }
        }
        ActionChip(icon: "ic_close", label: localized("Not a keyword")) {
            ed.unmarkKeyword(mark.word)
            selected = nil
        }
    }

    /// Every emoji of the word list, once.
    static let palette: [String] = KeywordLexicon.shared.emoji.map(\.emoji).reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
}

/// Finding key words in the whole video.
struct KeywordSearch: View {
    @ObservedObject var ed: Editor

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(text: localized("Keywords")).accessibilityAddTraits(.isHeader)
            ActionChip(icon: "ic_style", label: localized("Find keywords")) { ed.findKeywords() }
            SwitchRow(title: localized("Add emoji automatically"),
                      subtitle: localized("\"Find keywords\" also picks a fitting emoji"),
                      isOn: Binding(get: { ed.prefs.autoEmoji }, set: { ed.prefs.autoEmoji = $0 }))
        }
    }
}

/// Color and size of the key words, part of the subtitle style.
struct KeywordStyle: View {
    @ObservedObject var ed: Editor

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            MText(localized("Keyword color"), size: 13, color: Theme.text2)
            Swatches(selected: ed.style.keywordColor) { c in ed.changeStyle { $0.keywordColor = c } }
            SliderRow(title: localized("Keyword size"), range: StyleSettings.keywordPctRange, step: 5,
                      value: Binding(get: { ed.style.keywordPct }, set: { v in ed.adjustStyle { $0.keywordPct = v } }),
                      format: { "\(Int($0.rounded()))%" }, onEnd: { ed.endStyleAdjustment() })
            MText(localized("Mark keywords in \"Text and timing\": tap a word of the line."), size: 12, color: Theme.text2)
        }
        .padding(.top, 10)
    }
}
