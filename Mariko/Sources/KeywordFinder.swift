import Foundation
import NaturalLanguage

/// Word lists for keywords and emoji (`keywords_ru.json`, shared with Android).
///
/// A pattern is a stem that may be followed by one of `endings`, or an exact word after "=".
struct KeywordLexicon: Decodable, Sendable {
    struct Entry: Decodable, Sendable {
        let emoji: String
        let words: [String]
    }

    private let endings: Set<String>
    private let functionWords: Set<String>
    private let numbers: [String]
    let emoji: [Entry]

    static let shared: KeywordLexicon = {
        guard let url = Bundle.main.url(forResource: "keywords_ru", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let lexicon = try? JSONDecoder().decode(KeywordLexicon.self, from: data) else {
            return KeywordLexicon(endings: [], functionWords: [], numbers: [], emoji: [])
        }
        return lexicon
    }()

    private func matches(_ key: String, _ pattern: String) -> Bool {
        if pattern.hasPrefix("=") { return key == pattern.dropFirst() }
        guard key.hasPrefix(pattern) else { return false }
        let ending = String(key.dropFirst(pattern.count))
        return ending.isEmpty || endings.contains(ending)
    }

    func isFunctionWord(_ key: String) -> Bool { functionWords.contains(key) }

    /// A number in digits or in words.
    func isNumber(_ key: String) -> Bool {
        key.contains { $0.isNumber } || numbers.contains { matches(key, $0) }
    }

    /// The word without its ending: about the same for all forms of a word. At least three letters stay.
    func root(_ key: String) -> String {
        for n in stride(from: min(5, key.count - 3), to: 0, by: -1) where endings.contains(String(key.suffix(n))) {
            return String(key.dropLast(n))
        }
        return key
    }

    /// Emoji that fit a word in any form, the best known first.
    func suggestions(for word: String) -> [String] {
        let key = WordMatching.key(word)
        guard !key.isEmpty else { return [] }
        return emoji.filter { e in e.words.contains { matches(key, $0) } }.map(\.emoji)
    }
}

/// Picks at most one key word in each line by simple rules, without any network: a number, else a name, else
/// a long word that is rare in this video. Function words are never picked. The rules are described in
/// docs/keywords-and-zoom.md.
struct KeywordFinder: Sendable {
    var lexicon = KeywordLexicon.shared
    /// Names found by the system, as word keys; may be empty.
    var knownNames: Set<String> = []

    static let longWord = 7
    static let rareCount = 2

    private struct Word {
        let key: String
        let root: String
        /// First in its sentence (or line): its capital letter says nothing.
        let isFirst: Bool
        let isCapitalized: Bool
        /// A capital letter after the first letter, as in abbreviations and product names.
        let hasInnerCapital: Bool
    }

    private func parse(_ line: String) -> [Word] {
        let words = Cue.words(in: line)
        let spelled = words.filter { $0.contains(where: \.isLetter) }
        // A line in capitals has no names to see.
        let isShouted = spelled.count > 1 && spelled.allSatisfy { $0 == $0.uppercased() }
        var isFirst = true
        return words.map { word in
            let key = WordMatching.key(word)
            let letters = word.filter(\.isLetter)
            let out = Word(key: key, root: lexicon.root(key), isFirst: isFirst,
                           isCapitalized: !isShouted && (letters.first?.isUppercase ?? false),
                           hasInnerCapital: !isShouted && letters.dropFirst().contains(where: \.isUppercase))
            let end = word.last { !"\u{00BB}\"\u{201D})'".contains($0) }
            if let end, ".!?\u{2026}".contains(end) {
                isFirst = true
            } else if !key.isEmpty {
                isFirst = false
            }
            return out
        }
    }

    /// Index of the key word of each line, or nil.
    func keywords(in lines: [String]) throws -> [Int?] {
        let parsed = lines.map(parse)
        var counts: [String: Int] = [:]
        var names: Set<String> = []
        for word in parsed.joined() where !word.key.isEmpty {
            counts[word.root, default: 0] += 1
            if word.isCapitalized, !word.isFirst, !lexicon.isFunctionWord(word.key) { names.insert(word.root) }
        }
        return try parsed.map { line in
            try Task.checkCancellation()
            var best: (index: Int, score: (Int, Int, Int))?
            for (i, word) in line.enumerated() where !word.key.isEmpty && !lexicon.isFunctionWord(word.key) {
                let count = counts[word.root] ?? 0
                let score: (Int, Int, Int)
                if lexicon.isNumber(word.key) {
                    score = (3, 0, 0)
                } else if word.hasInnerCapital || (word.isCapitalized && (names.contains(word.root) || knownNames.contains(word.key))) {
                    score = (2, 0, 0)
                } else if word.key.count >= Self.longWord, word.key.allSatisfy({ $0.isLetter || $0 == "-" }), count <= Self.rareCount {
                    score = (1, -count, word.key.count)
                } else {
                    continue
                }
                // Of equal words the first one stays.
                if best.map({ score > $0.score }) ?? true { best = (i, score) }
            }
            return best?.index
        }
    }

    /// The lines with new automatic marks. Lines with a mark set by hand stay as they are.
    func marking(_ cues: [Cue], addingEmoji: Bool) throws -> [Cue] {
        let found = try keywords(in: cues.map(\.text))
        return zip(cues, found).map { cue, index in
            guard cue.marks.allSatisfy(\.isAutomatic) else { return cue }
            var out = cue
            out.marks = index.map { i in
                let emoji = addingEmoji ? lexicon.suggestions(for: Cue.words(in: cue.text)[i]).first : nil
                return [WordMark(word: i, emoji: emoji, isAutomatic: true)]
            } ?? []
            return out
        }
    }
}

/// Names found by the system's language tools. What they support depends on the language and the system, so
/// this only adds to the rules of `KeywordFinder`, which work without it.
enum SystemNames {
    /// Whether this system can tell names in Russian text.
    static var supportsRussian: Bool {
        NLTagger.availableTagSchemes(for: .word, language: .russian).contains(.nameType)
    }

    static func keys(in lines: [String]) throws -> Set<String> {
        guard supportsRussian else { return [] }
        let tagger = NLTagger(tagSchemes: [.nameType])
        var out: Set<String> = []
        for line in lines where !line.isEmpty {
            try Task.checkCancellation()
            tagger.string = line
            let whole = line.startIndex..<line.endIndex
            tagger.setLanguage(.russian, range: whole)
            tagger.enumerateTags(in: whole, unit: .word, scheme: .nameType, options: [.omitPunctuation, .omitWhitespace]) { tag, range in
                if tag == .personalName || tag == .placeName || tag == .organizationName { out.insert(WordMatching.key(String(line[range]))) }
                return true
            }
        }
        return out
    }
}

extension Character {
    /// Shown as a colored picture (digits and signs that only may become one do not count).
    var isEmojiPicture: Bool {
        guard let first = unicodeScalars.first, first.properties.isEmoji else { return false }
        return first.properties.isEmojiPresentation || unicodeScalars.contains { $0.value == 0xFE0F }
    }
}

// MARK: - Editing

extension Editor {
    /// Every subtitle line in editing order: clips first, then audio tracks (as `allTexts`).
    var allCues: [Cue] { project.clips.flatMap(\.cues) + project.audios.flatMap(\.cues) }

    /// Changes the line under the playhead as one Undo step; an unchanged line adds none.
    private func updateActiveCue(_ change: (inout Cue) -> Void) {
        guard let r = activeCue else { return }
        var changed = cue(r)
        change(&changed)
        guard changed != cue(r) else { return }
        pushUndo()
        setCue(r, changed)
        scheduleAutosave()
    }

    func markKeyword(_ word: Int) { updateActiveCue { if $0.mark(ofWord: word) == nil { $0.setMark(WordMark(word: word)) } } }

    func unmarkKeyword(_ word: Int) { updateActiveCue { $0.removeMark(ofWord: word) } }

    /// The emoji after a key word (nil: none). A mark changed by hand is not replaced by a search.
    func setKeywordEmoji(_ emoji: String?, word: Int) {
        updateActiveCue { cue in
            guard let mark = cue.mark(ofWord: word), mark.emoji != emoji else { return }
            cue.setMark(WordMark(word: word, emoji: emoji))
        }
    }

    /// Marks the key words of all lines (see `KeywordFinder`) as one Undo step.
    func findKeywords() {
        let cues = allCues
        guard !cues.isEmpty else {
            showToast(localized("Create subtitles first"))
            return
        }
        pause()
        let addingEmoji = prefs.autoEmoji
        runWork(WorkProgress(title: localized("Looking for keywords"))) { [weak self] _ in
            let texts = cues.map(\.text)
            let finder = KeywordFinder(knownNames: try SystemNames.keys(in: texts))
            let marked = try finder.marking(cues, addingEmoji: addingEmoji)
            await MainActor.run { self?.applyKeywords(marked, over: cues) }
        }
    }

    /// Puts the lines back in the order of `allCues`, unless they were edited meanwhile.
    func applyKeywords(_ marked: [Cue], over original: [Cue]) {
        guard allCues == original, marked.count == original.count else { return }
        let count = marked.reduce(0) { $0 + $1.marks.count }
        guard marked != original else {
            showToast(count == 0 ? localized("No keywords found") : localized("The keywords are already marked"))
            return
        }
        pushUndo()
        var next = marked[...]
        for i in project.clips.indices {
            let n = project.clips[i].cues.count
            project.clips[i].cues = Array(next.prefix(n))
            next = next.dropFirst(n)
        }
        for i in project.audios.indices {
            let n = project.audios[i].cues.count
            project.audios[i].cues = Array(next.prefix(n))
            next = next.dropFirst(n)
        }
        scheduleAutosave()
        showToast(count == 0 ? localized("No keywords found") : localized("Keywords marked: %d. Tap a word to change it.", count))
    }
}
