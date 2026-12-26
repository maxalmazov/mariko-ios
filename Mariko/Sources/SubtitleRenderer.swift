import CoreGraphics
import CoreText
import UIKit

/// The color role of a word: what wins when the spoken word is also a key word.
///
/// Where the highlight is a color of the spoken word (color, pop, accumulate) or text on a box, the highlight
/// wins for that moment; a larger size and the emoji stay. In the other modes nothing competes for the color
/// (focus, underline) or every word is highlighted anyway (word by word), so the key word keeps its own.
enum WordTint: Equatable {
    case text, dimmed, highlight, onBox, keyword

    /// - Parameter mode: `StyleSettings.hlMode`, 0 when no word is spoken.
    static func of(mode: Int, isKeyword: Bool, isSpoken: Bool, wasSpoken: Bool) -> WordTint {
        switch mode {
        case 1, 3: if isSpoken { return .highlight }
        case 2: if isSpoken { return .onBox }
        case 4: if isSpoken || (wasSpoken && !isKeyword) { return .highlight }
        case 5: if !isSpoken && !isKeyword { return .dimmed }
        case 7: if !isKeyword { return .highlight }
        default: break
        }
        return isKeyword ? .keyword : .text
    }
}

/// Draws the subtitle block with the current style. The same code is used for the preview and the export.
enum SubtitleRenderer {
    struct Result {
        let image: CGImage
        /// Block size in canvas pixels (before rotation).
        let size: CGSize
        /// Block center in canvas pixels, origin at the top-left corner.
        let center: CGPoint
        /// Clockwise rotation, degrees.
        let rotation: Double
    }

    private static let fontCache = NSCache<NSString, UIFont>()

    /// Base font for a style. Bundled fonts carry their weight; system families follow bold.
    static func font(_ s: StyleSettings, size: CGFloat) -> UIFont {
        let key = "\(s.family)|\(s.bold)|\(s.italic)|\(size)" as NSString
        if let f = fontCache.object(forKey: key) { return f }
        var f: UIFont
        switch s.family {
        case "sans-serif":
            f = .systemFont(ofSize: size, weight: s.bold ? .bold : .regular)
        case "sans-serif-light":
            f = .systemFont(ofSize: size, weight: s.bold ? .semibold : .light)
        case "sans-serif-medium":
            f = .systemFont(ofSize: size, weight: s.bold ? .bold : .medium)
        case "sans-serif-condensed":
            f = .systemFont(ofSize: size, weight: s.bold ? .bold : .regular, width: .condensed)
        case "serif":
            let base = UIFont.systemFont(ofSize: size, weight: s.bold ? .bold : .regular)
            f = base.fontDescriptor.withDesign(.serif).map { UIFont(descriptor: $0, size: size) } ?? base
        case "monospace":
            f = .monospacedSystemFont(ofSize: size, weight: s.bold ? .bold : .regular)
        case "casual":
            f = UIFont(name: s.bold ? "ChalkboardSE-Bold" : "ChalkboardSE-Regular", size: size)
                ?? .systemFont(ofSize: size, weight: s.bold ? .bold : .regular)
        case "cursive":
            f = UIFont(name: s.bold ? "SnellRoundhand-Bold" : "SnellRoundhand", size: size)
                ?? .italicSystemFont(ofSize: size)
        default:
            let name = s.family.hasPrefix("asset:") ? String(s.family.dropFirst(6)) : s.family
            f = UIFont(name: name, size: size) ?? .systemFont(ofSize: size, weight: s.bold ? .bold : .regular)
        }
        if s.italic {
            if let d = f.fontDescriptor.withSymbolicTraits(f.fontDescriptor.symbolicTraits.union(.traitItalic)) {
                f = UIFont(descriptor: d, size: size)
            } else {
                // No italic face: slant the glyphs.
                let m = CGAffineTransform(a: 1, b: 0, c: 0.2, d: 1, tx: 0, ty: 0)
                f = UIFont(descriptor: f.fontDescriptor.withMatrix(m), size: size)
            }
        }
        fontCache.setObject(f, forKey: key)
        return f
    }

    /// Marks the runs of key word emoji, which have no outline.
    private static let emojiKey = NSAttributedString.Key("MarikoEmoji")

    private static func drawWithoutEmoji(_ line: CTLine, at origin: CGPoint, in ctx: CGContext) {
        for run in CTLineGetGlyphRuns(line) as! [CTRun] {
            if (CTRunGetAttributes(run) as NSDictionary)[emojiKey.rawValue] != nil { continue }
            ctx.textMatrix = CTRunGetTextMatrix(run)
            ctx.textPosition = origin
            CTRunDraw(run, ctx, CFRange(location: 0, length: 0))
        }
        ctx.textMatrix = .identity
    }

    private static func isLight(_ c: UInt32) -> Bool {
        let r = Double((c >> 16) & 0xFF), g = Double((c >> 8) & 0xFF), b = Double(c & 0xFF)
        return (0.299 * r + 0.587 * g + 0.114 * b) / 255 > 0.6
    }

    private struct LineLayout {
        let line: CTLine
        let width: CGFloat
        let ascent: CGFloat
        let descent: CGFloat
        /// Character range of the active word inside this line, if it is here.
        let activeRange: CFRange?
    }

    /// The largest zoom: the block stays within about twice the frame's longer side, which keeps the picture
    /// in memory reasonable. The zoom itself is 0.2...8.
    static func maxScale(lines: Int, style s: StyleSettings, canvas: CGSize) -> Double {
        let W = canvas.width, H = canvas.height
        guard W > 0, H > 0 else { return 8 }
        let ts = max(10, H * CGFloat(s.sizePct) / 100)
        let pad = ts * 0.35
        let blockW = W * CGFloat(s.maxWidthPct) / 100
        let blockH = CGFloat(max(1, lines)) * ts * 1.35 + 2 * pad
        let cap = 2 * max(W, H) / max(blockW, blockH, 1)
        return max(0.2, min(8, Double(cap)))
    }

    /// The largest zoom of a text (see `maxScale(lines:style:canvas:)`), counting its lines as the renderer does.
    static func maxScale(_ text: String, style s: StyleSettings, canvas: CGSize, marks: [WordMark] = []) -> Double {
        maxScale(lines: lineCount(text, style: s, canvas: canvas, marks: marks), style: s, canvas: canvas)
    }

    /// One word with everything that takes room in the line whether it is being spoken or not.
    private struct Token {
        let word: String
        let isKeyword: Bool
        let emoji: String?
        /// Size compared with the other words.
        let scale: CGFloat
        /// The word and its emoji, kept on one line by a no-break space.
        var text: String { emoji.map { word + Token.gap + $0 } ?? word }
        static let gap = "\u{00A0}"
    }

    private static func tokens(_ words: [String], marks: [WordMark], style: StyleSettings) -> [Token] {
        guard !marks.isEmpty else { return words.map { Token(word: $0, isKeyword: false, emoji: nil, scale: 1) } }
        let byWord = Dictionary(marks.map { ($0.word, $0) }, uniquingKeysWith: { first, _ in first })
        return words.enumerated().map { i, word in
            guard let mark = byWord[i] else { return Token(word: word, isKeyword: false, emoji: nil, scale: 1) }
            return Token(word: word, isKeyword: true, emoji: mark.emoji, scale: CGFloat(max(1, style.keywordPct / 100)))
        }
    }

    private static func emojiFont(size: CGFloat) -> UIFont { UIFont(name: "AppleColorEmoji", size: size) ?? .systemFont(ofSize: size) }

    /// The words in one line in their steady sizes: line breaks come from it, so they do not depend on which
    /// word is being spoken.
    private static func layoutString(_ tokens: [Token], font: UIFont) -> NSAttributedString {
        let out = NSMutableAttributedString(string: tokens.map(\.text).joined(separator: " "), attributes: [.font: font])
        var at = 0
        for t in tokens {
            let length = (t.text as NSString).length
            if t.scale != 1 { out.addAttribute(.font, value: font.withSize(font.pointSize * t.scale), range: NSRange(location: at, length: length)) }
            if let emoji = t.emoji {
                let n = (emoji as NSString).length
                out.addAttribute(.font, value: emojiFont(size: font.pointSize * t.scale), range: NSRange(location: at + length - n, length: n))
            }
            at += length + 1
        }
        return out
    }

    /// Number of lines the text takes at the style's size (before zoom).
    static func lineCount(_ text: String, style s: StyleSettings, canvas: CGSize, marks: [WordMark] = []) -> Int {
        let words = Cue.words(in: text.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !words.isEmpty else { return 1 }
        if s.hlMode == 7 { return 1 }
        let ts = max(10, canvas.height * CGFloat(s.sizePct) / 100)
        let f = font(s, size: ts)
        let maxTextW = max(60, canvas.width * CGFloat(s.maxWidthPct) / 100 - 2 * ts * 0.35 - (s.outline ? ts * 0.14 : 0))
        let joined = layoutString(tokens(words, marks: marks, style: s), font: f)
        let typesetter = CTTypesetterCreateWithAttributedString(joined)
        let length = joined.length
        var start = 0, lines = 0
        while start < length {
            var n = CTTypesetterSuggestLineBreak(typesetter, start, Double(maxTextW))
            if n <= 0 { n = length - start }
            start += n
            lines += 1
        }
        return max(1, lines)
    }

    /// The lines a text is drawn in, and the size it is drawn at: smaller than the style's when the text would not fit the frame.
    static func lines(of text: String, style: StyleSettings, canvas: CGSize) -> (lines: [String], sizePct: Double) {
        let words = Cue.words(in: text)
        var s = style
        guard !words.isEmpty else { return ([], s.sizePct) }
        if !fits(text, style: s, canvas: canvas) { s.sizePct = fittingSize(text, style: s, canvas: canvas, upTo: s.sizePct) }
        let ts = max(10, canvas.height * CGFloat(s.sizePct) / 100)
        let width = max(60, canvas.width * CGFloat(s.maxWidthPct) / 100 - 2 * ts * 0.35 - (s.outline ? ts * 0.14 : 0))
        let joined = layoutString(tokens(words, marks: [], style: s), font: font(s, size: ts))
        let typesetter = CTTypesetterCreateWithAttributedString(joined)
        var out: [String] = [], start = 0
        while start < joined.length {
            var n = CTTypesetterSuggestLineBreak(typesetter, start, Double(width))
            if n <= 0 { n = joined.length - start }
            out.append((joined.string as NSString).substring(with: NSRange(location: start, length: n)).trimmingCharacters(in: .whitespaces))
            start += n
        }
        return (out, s.sizePct)
    }

    /// Whether the text fits the frame at the style's size: no word wider than the text width and the block
    /// not taller than the frame. Text that does not fit is drawn at `fittingSize` instead, so it is never
    /// cut by the frame edges.
    static func fits(_ text: String, style s: StyleSettings, canvas: CGSize, marks: [WordMark] = []) -> Bool {
        let words = Cue.words(in: text.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !words.isEmpty, canvas.width > 0, canvas.height > 0 else { return true }
        let W = canvas.width, H = canvas.height
        let ts = max(10, H * CGFloat(s.sizePct) / 100)
        let base = font(s, size: ts)
        let stroke: CGFloat = s.outline ? ts * 0.14 : 0
        let pad = ts * 0.35
        let maxTextW = max(60, W * CGFloat(s.maxWidthPct) / 100 - 2 * pad - stroke)
        let tokens = Self.tokens(words, marks: marks, style: s)
        func width(_ line: NSAttributedString) -> CGFloat {
            CGFloat(CTLineGetTypographicBounds(CTLineCreateWithAttributedString(line), nil, nil, nil))
        }
        let widths = tokens.map { width(layoutString([$0], font: base)) }
        // The spoken word may be drawn 1.22 times larger; a key word that is already larger stays as it is.
        let grow: CGFloat = s.hlMode == 3 ? spokenScale : 1
        if zip(widths, tokens).contains(where: { $0 * max(1, grow / $1.scale) > maxTextW + 0.5 }) { return false }
        var lines = 1
        if s.hlMode != 7 {
            let space = width(NSAttributedString(string: " ", attributes: [.font: base]))
            var x: CGFloat = 0
            for w in widths {
                if x > 0 && x + space + w > maxTextW {
                    lines += 1
                    x = w
                } else {
                    x += (x > 0 ? space : 0) + w
                }
            }
        }
        let largest = tokens.reduce(grow) { max($0, $1.scale) }
        var lineH = (base.ascender - base.descender) * largest
        if tokens.contains(where: { $0.emoji != nil }) {
            let emoji = emojiFont(size: ts * largest)
            lineH = max(lineH, max(emoji.ascender, base.ascender * largest) - min(emoji.descender, base.descender * largest))
        }
        let blockH = CGFloat(lines) * lineH + CGFloat(lines - 1) * base.leading + 2 * pad + stroke
        return blockH <= H + 0.5
    }

    /// The largest size, in tenths and at most `limit`, at which the text fits the frame (see `fits`).
    static func fittingSize(_ text: String, style s: StyleSettings, canvas: CGSize, upTo limit: Double, marks: [WordMark] = []) -> Double {
        var t = s
        t.sizePct = limit
        if fits(text, style: t, canvas: canvas, marks: marks) { return limit }
        var lo = 0.1, hi = limit
        for _ in 0..<16 {
            let mid = (lo + hi) / 2
            t.sizePct = mid
            if fits(text, style: t, canvas: canvas, marks: marks) { lo = mid } else { hi = mid }
        }
        return max(0.1, (lo * 10).rounded(.down) / 10)
    }

    /// How much larger the spoken word is drawn in the "pop" mode.
    private static let spokenScale: CGFloat = 1.22

    /// - Parameters:
    ///   - canvas: frame size in pixels.
    ///   - active: index of the spoken word for highlighting, or -1.
    ///   - marks: key words of the line.
    static func render(_ text: String, style: StyleSettings, canvas: CGSize, active: Int, marks: [WordMark] = []) -> Result? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return nil }
        var s = style
        if !fits(trimmed, style: s, canvas: canvas, marks: marks) {
            s.sizePct = fittingSize(trimmed, style: s, canvas: canvas, upTo: s.sizePct, marks: marks)
        }
        let W = canvas.width, H = canvas.height
        // Line breaks come from the size; the zoom enlarges the laid-out block without changing them.
        let layoutTs = max(10, H * CGFloat(s.sizePct) / 100)
        let layoutFont = font(s, size: layoutTs)
        let layoutPad = layoutTs * 0.35
        let maxTextW = max(60, W * CGFloat(s.maxWidthPct) / 100 - 2 * layoutPad - (s.outline ? layoutTs * 0.14 : 0))
        let words = Cue.words(in: trimmed)
        let mode = s.hlMode
        let hl = mode > 0 && active >= 0 && !words.isEmpty
        let act = min(max(active, 0), max(0, words.count - 1))
        let textColor = UIColor(argb: s.textColor)
        let hlColor = UIColor(argb: s.hlColor)
        let keywordColor = UIColor(argb: s.keywordColor)
        let tokens = Self.tokens(words, marks: marks, style: s)
        let hasEmoji = tokens.contains { $0.emoji != nil }

        // Stable line breaks: computed without the highlight so words do not jump while they are spoken.
        var lineWords: [[Int]] = []
        if hl && mode == 7 {
            lineWords = [[act]]
        } else {
            let joined = layoutString(tokens, font: layoutFont)
            let typesetter = CTTypesetterCreateWithAttributedString(joined)
            var wordStarts: [Int] = []
            var p = 0
            for t in tokens {
                wordStarts.append(p)
                p += (t.text as NSString).length + 1
            }
            var start = 0
            var lineIdx = 0
            var wordLine = Array(repeating: 0, count: words.count)
            while start < joined.length {
                var n = CTTypesetterSuggestLineBreak(typesetter, start, Double(maxTextW))
                if n <= 0 { n = joined.length - start }
                for (i, ws) in wordStarts.enumerated() where ws >= start && ws < start + n { wordLine[i] = lineIdx }
                start += n
                lineIdx += 1
            }
            lineWords = Array(repeating: [], count: max(1, lineIdx))
            for i in words.indices { lineWords[wordLine[i]].append(i) }
            lineWords.removeAll { $0.isEmpty }
        }

        let zoom = CGFloat(min(s.scale, maxScale(lines: lineWords.count, style: s, canvas: canvas)))
        let ts = layoutTs * zoom
        let base = font(s, size: ts)
        let stroke: CGFloat = s.outline ? ts * 0.14 : 0
        let pad = ts * 0.35

        func attrs(_ i: Int, strokeOnly: Bool) -> [NSAttributedString.Key: Any] {
            let color: UIColor
            switch WordTint.of(mode: hl ? mode : 0, isKeyword: tokens[i].isKeyword, isSpoken: i == act, wasSpoken: i < act) {
            case .text: color = textColor
            case .dimmed: color = textColor.withAlphaComponent(0.4)
            case .highlight: color = hlColor
            case .onBox: color = isLight(s.hlColor) ? .black : .white
            case .keyword: color = keywordColor
            }
            let scale = hl && mode == 3 && i == act ? max(tokens[i].scale, spokenScale) : tokens[i].scale
            let f = scale == 1 ? base : base.withSize(ts * scale)
            if strokeOnly {
                return [.font: f,
                        .strokeColor: UIColor(argb: s.outlineColor),
                        .strokeWidth: stroke / f.pointSize * 100,
                        .foregroundColor: UIColor.clear]
            }
            return [.font: f, .foregroundColor: color]
        }

        func build(strokeOnly: Bool, plainLayout: Bool) -> [LineLayout] {
            lineWords.map { idxs in
                let m = NSMutableAttributedString()
                var activeRange: CFRange?
                for (k, i) in idxs.enumerated() {
                    let t = tokens[i]
                    let steady = t.scale == 1 ? base : base.withSize(ts * t.scale)
                    let a: [NSAttributedString.Key: Any] = plainLayout ? [.font: steady] : attrs(i, strokeOnly: strokeOnly)
                    if k > 0 { m.append(NSAttributedString(string: " ", attributes: t.isKeyword ? [.font: base] : a)) }
                    let loc = m.length
                    m.append(NSAttributedString(string: t.word, attributes: a))
                    if i == act { activeRange = CFRange(location: loc, length: (t.word as NSString).length) }
                    if let emoji = t.emoji {
                        // The emoji keeps its size and colors while its word is spoken.
                        m.append(NSAttributedString(string: Token.gap, attributes: [.font: steady]))
                        m.append(NSAttributedString(string: emoji, attributes: [.font: emojiFont(size: ts * t.scale), emojiKey: true]))
                    }
                }
                let line = CTLineCreateWithAttributedString(m)
                var asc: CGFloat = 0, desc: CGFloat = 0, lead: CGFloat = 0
                let w = CGFloat(CTLineGetTypographicBounds(line, &asc, &desc, &lead))
                return LineLayout(line: line, width: w, ascent: max(asc, base.ascender), descent: max(desc, -base.descender), activeRange: activeRange)
            }
        }

        let fill = build(strokeOnly: false, plainLayout: false)
        let strokeLines = stroke > 0 ? build(strokeOnly: true, plainLayout: false) : []
        // Keep the block size steady when a word pops: use the larger of styled and plain layouts.
        let plain = (hl && mode == 3) ? build(strokeOnly: false, plainLayout: true) : fill
        let lineGap = base.leading
        var tw: CGFloat = 0
        for l in fill { tw = max(tw, l.width) }
        for l in plain { tw = max(tw, l.width) }
        // With key words of their own size, every line keeps room for a popped word: otherwise the block would get
        // taller and shorter as the spoken word moves between lines.
        let keepsPopRoom = hl && mode == 3 && !marks.isEmpty
        func roomyAscent(_ i: Int) -> CGFloat { max(plain[i].ascent, base.ascender * spokenScale) }
        let heights = fill.indices.map { i in
            keepsPopRoom ? roomyAscent(i) + max(plain[i].descent, -base.descender * spokenScale)
                : max(fill[i].ascent + fill[i].descent, plain[i].ascent + plain[i].descent)
        }
        let textH = heights.reduce(0, +) + lineGap * CGFloat(max(0, fill.count - 1))
        // Wider than the frame only when zoomed in on purpose; the frame cuts it like any large text.
        let bw = max(2, ceil(tw + 2 * pad + stroke))
        let bh = max(2, ceil(textH + 2 * pad + stroke))

        guard let ctx = CGContext(data: nil, width: Int(bw), height: Int(bh), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setShouldAntialias(true)
        ctx.setAllowsFontSmoothing(true)

        let boxAlpha = CGFloat(s.boxOpacity) / 100 * CGFloat((s.boxColor >> 24) & 0xFF) / 255
        if boxAlpha > 0 {
            let r = ts * 0.3
            ctx.setFillColor(UIColor(argb: s.boxColor).withAlphaComponent(boxAlpha).cgColor)
            ctx.addPath(CGPath(roundedRect: CGRect(x: 0, y: 0, width: bw, height: bh), cornerWidth: r, cornerHeight: r, transform: nil))
            ctx.fillPath()
        }

        // Core Graphics origin is bottom-left: walk lines from the top.
        var top = bh - pad - stroke / 2
        var baselines: [CGFloat] = []
        var lineXs: [CGFloat] = []
        for (i, l) in fill.enumerated() {
            let extra = (heights[i] - (l.ascent + l.descent)) / 2
            let baseline = keepsPopRoom ? top - roomyAscent(i) : top - extra - l.ascent
            baselines.append(baseline)
            lineXs.append((bw - l.width) / 2)
            top -= heights[i] + lineGap
        }

        // Box or underline under the spoken word.
        if hl && (mode == 2 || mode == 6) {
            for (i, l) in fill.enumerated() {
                guard let r = l.activeRange else { continue }
                var x0 = CTLineGetOffsetForStringIndex(l.line, r.location, nil)
                var x1 = CTLineGetOffsetForStringIndex(l.line, r.location + r.length, nil)
                if x1 < x0 { swap(&x0, &x1) }
                x0 += lineXs[i]
                x1 += lineXs[i]
                ctx.setFillColor(hlColor.cgColor)
                if mode == 2 {
                    let px = ts * 0.2, py = ts * 0.05
                    // With key words the line may be taller than the spoken word: the box follows the word.
                    let up = marks.isEmpty ? l.ascent : base.ascender * tokens[act].scale
                    let down = marks.isEmpty ? l.descent : -base.descender * tokens[act].scale
                    let rect = CGRect(x: x0 - px, y: baselines[i] - down - py, width: x1 - x0 + 2 * px, height: up + down + 2 * py)
                    ctx.addPath(CGPath(roundedRect: rect, cornerWidth: ts * 0.3, cornerHeight: ts * 0.3, transform: nil))
                } else {
                    let h = max(3, ts * 0.11)
                    let y = baselines[i] - ts * 0.08 - h
                    ctx.addPath(CGPath(roundedRect: CGRect(x: x0, y: y, width: x1 - x0, height: h), cornerWidth: h / 2, cornerHeight: h / 2, transform: nil))
                }
                ctx.fillPath()
            }
        }

        ctx.setLineJoin(.round)
        for (i, l) in strokeLines.enumerated() {
            let origin = CGPoint(x: lineXs[i], y: baselines[i])
            if hasEmoji {
                drawWithoutEmoji(l.line, at: origin, in: ctx)
            } else {
                ctx.textPosition = origin
                CTLineDraw(l.line, ctx)
            }
        }
        for (i, l) in fill.enumerated() {
            ctx.textPosition = CGPoint(x: lineXs[i], y: baselines[i])
            CTLineDraw(l.line, ctx)
        }

        guard let img = ctx.makeImage() else { return nil }
        // The block center sits at (posXPct, posPct) and never leaves the frame.
        let cx = max(0, min(W, W * CGFloat(s.posXPct) / 100))
        let cy = max(0, min(H, H * CGFloat(s.posPct) / 100))
        return Result(image: img, size: CGSize(width: bw, height: bh), center: CGPoint(x: cx, y: cy), rotation: s.rotDeg)
    }
}
