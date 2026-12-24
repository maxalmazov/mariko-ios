import Foundation

/// A key word of a subtitle line: drawn in its own color for as long as the line is shown.
struct WordMark: Codable, Equatable, Sendable {
    /// Index of the word in the line.
    var word: Int
    /// Drawn after the word; it is not part of the text.
    var emoji: String?
    /// Set by "Find keywords", not by hand: another search may replace it.
    var isAutomatic = false

    init(word: Int, emoji: String? = nil, isAutomatic: Bool = false) {
        self.word = word
        self.emoji = emoji
        self.isAutomatic = isAutomatic
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        word = try c.decode(Int.self, forKey: .word)
        emoji = try c.decodeIfPresent(String.self, forKey: .emoji)
        isAutomatic = try c.decodeIfPresent(Bool.self, forKey: .isAutomatic) ?? false
    }

    fileprivate func moved(to index: Int) -> WordMark { WordMark(word: index, emoji: emoji, isAutomatic: isAutomatic) }
}

/// Finds the words of one text in another, so marks stay on their words when the text changes.
/// The same rules are used on Android; the shared cases are in `MarikoTests/Cases/keywords.json`.
enum WordMatching {
    /// A word without case, punctuation around it and the difference between the two Russian letters "ye".
    static func key(_ word: String) -> String {
        let lower = word.lowercased().replacingOccurrences(of: "\u{0451}", with: "\u{0435}")
        guard let first = lower.firstIndex(where: { $0.isLetter || $0.isNumber }),
              let last = lower.lastIndex(where: { $0.isLetter || $0.isNumber }) else { return "" }
        return String(lower[first...last])
    }

    /// For each word of `old`, its index in `new`, or nil when it is gone. Equal words are matched first, in
    /// order; between them, a word with at most half of its letters changed is the same word corrected.
    static func indices(of old: [String], in new: [String]) -> [Int?] {
        func keys(_ words: [String]) -> [String] { words.map { let k = key($0); return k.isEmpty ? $0 : k } }
        let a = keys(old), b = keys(new)
        // common[i][j]: the most equal words in order from i and j on.
        var common = Array(repeating: Array(repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in a.indices.reversed() {
            for j in b.indices.reversed() {
                common[i][j] = a[i] == b[j] ? common[i + 1][j + 1] + 1 : max(common[i + 1][j], common[i][j + 1])
            }
        }
        var out = [Int?](repeating: nil, count: a.count)
        var lost: [Int] = [], added: [Int] = []
        func matchCorrected() {
            var from = 0
            for x in lost {
                let candidates = (from..<max(from, added.count)).map { (distance: editDistance(a[x], b[added[$0]]), place: $0) }
                    .filter { $0.distance * 2 <= max(a[x].count, b[added[$0.place]].count) }
                if let best = candidates.min(by: { ($0.distance, $0.place) < ($1.distance, $1.place) }) {
                    out[x] = added[best.place]
                    from = best.place + 1
                }
            }
            lost = []
            added = []
        }
        var i = 0, j = 0
        while i < a.count || j < b.count {
            if i < a.count, j < b.count, a[i] == b[j] {
                matchCorrected()
                out[i] = j
                i += 1
                j += 1
            } else if j >= b.count || (i < a.count && common[i + 1][j] >= common[i][j + 1]) {
                lost.append(i)
                i += 1
            } else {
                added.append(j)
                j += 1
            }
        }
        matchCorrected()
        return out
    }

    /// Letters to insert, remove or replace to turn `a` into `b`.
    static func editDistance(_ a: String, _ b: String) -> Int {
        let x = Array(a), y = Array(b)
        var previous = Array(0...y.count)
        for i in x.indices {
            var row = [i + 1]
            for j in y.indices {
                row.append(min(previous[j + 1] + 1, row[j] + 1, previous[j] + (x[i] == y[j] ? 0 : 1)))
            }
            previous = row
        }
        return previous[y.count]
    }
}

extension Cue {
    func mark(ofWord index: Int) -> WordMark? { marks.first { $0.word == index } }

    /// Marks a word, or changes its mark.
    mutating func setMark(_ mark: WordMark) {
        marks.removeAll { $0.word == mark.word }
        marks.append(mark)
        marks.sort { $0.word < $1.word }
    }

    mutating func removeMark(ofWord index: Int) { marks.removeAll { $0.word == index } }

    /// Changes the text; the marks stay on their words.
    mutating func setText(_ newText: String) {
        guard newText != text else { return }
        if !marks.isEmpty {
            let places = WordMatching.indices(of: Cue.words(in: text), in: Cue.words(in: newText))
            marks = marks.compactMap { m in
                guard places.indices.contains(m.word), let place = places[m.word] else { return nil }
                return m.moved(to: place)
            }
        }
        text = newText
    }

    /// The marks after the words `range` left the line.
    func marks(removing range: Range<Int>) -> [WordMark] {
        marks.compactMap { m in
            if range.contains(m.word) { return nil }
            return m.word < range.lowerBound ? m : m.moved(to: m.word - range.count)
        }
    }

    /// The marks of the words up to `count` and those after it, counted from there.
    func marksSplit(afterWord count: Int) -> (head: [WordMark], tail: [WordMark]) {
        (marks.filter { $0.word < count }, marks.filter { $0.word >= count }.map { $0.moved(to: $0.word - count) })
    }

    /// The marks of this line followed by those of `next`.
    func marksJoined(with next: Cue) -> [WordMark] {
        let count = Cue.words(in: text).count
        return marks + next.marks.map { $0.moved(to: $0.word + count) }
    }
}

/// Where a word stands in a list of lines, and when it is said.
private struct WordPlace {
    let cue: Int
    let word: Int
    let start: Double
}

extension Array where Element == Cue {
    /// How far apart the same word may be in two recognitions of the same sound, seconds.
    private static var sameWordTolerance: Double { 2 }

    /// These newly recognized lines with the marks of `old` on the same words said at about the same time.
    func keepingMarks(of old: [Cue]) -> [Cue] {
        guard old.contains(where: { !$0.marks.isEmpty }) else { return self }
        var places: [String: [WordPlace]] = [:]
        for (n, cue) in enumerated() {
            let starts = cue.resolvedWordStarts()
            for (k, word) in Cue.words(in: cue.text).enumerated() {
                places[WordMatching.key(word), default: []].append(WordPlace(cue: n, word: k, start: starts[k]))
            }
        }
        var out = self
        for cue in old where !cue.marks.isEmpty {
            let words = Cue.words(in: cue.text), starts = cue.resolvedWordStarts()
            for mark in cue.marks where words.indices.contains(mark.word) {
                let key = WordMatching.key(words[mark.word]), start = starts[mark.word]
                let near = (places[key] ?? []).filter { abs($0.start - start) <= Self.sameWordTolerance && out[$0.cue].mark(ofWord: $0.word) == nil }
                guard let place = near.min(by: { abs($0.start - start) < abs($1.start - start) }) else { continue }
                out[place.cue].setMark(mark.moved(to: place.word))
            }
        }
        return out
    }
}
