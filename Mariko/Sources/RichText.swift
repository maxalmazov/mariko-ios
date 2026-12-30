import CoreGraphics
import UIKit
import os

/// The text of a title as it was written: its own line breaks and lists, and a look of every piece of it.
///
/// It is laid out once, on a sheet of a fixed width, the same in the window where it is typed and on the video. The video only
/// enlarges the sheet, so the lines never change with the size, the format of the video or the phone.
struct RichText: Codable, Hashable {
    /// How a piece of the text looks. Sizes are in points of the sheet.
    struct Look: Codable, Hashable {
        var family = "asset:Montserrat-ExtraBold"
        var size: Double = 32
        var isBold = false
        var isItalic = false
        var isUnderlined = false
        var color: UInt32 = 0xFFFFFFFF

        static let sizes: ClosedRange<Double> = 10...120

        /// The font. The fonts of the app come in one weight; "bold" thickens their letters, see `attributes`.
        var font: UIFont {
            var s = StyleSettings()
            s.family = family
            s.bold = isBold
            s.italic = isItalic
            return SubtitleRenderer.font(s, size: CGFloat(size))
        }

        /// What is drawn, without the paragraph.
        var attributes: [NSAttributedString.Key: Any] {
            var out: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor(argb: color), .look: LookBox(self)]
            if isUnderlined { out[.underlineStyle] = NSUnderlineStyle.single.rawValue }
            if isBold && family.hasPrefix("asset:") {
                // Negative: the letters are filled and outlined with their own color.
                out[.strokeWidth] = -4
                out[.strokeColor] = UIColor(argb: color)
            }
            return out
        }
    }

    struct Run: Codable, Hashable {
        var text: String
        var look: Look
    }

    enum Alignment: Int, Codable, CaseIterable {
        case leading, center, trailing

        var paragraph: NSParagraphStyle {
            let p = NSMutableParagraphStyle()
            p.alignment = self == .leading ? .left : self == .center ? .center : .right
            return p
        }
    }

    /// The width of the sheet in points. It fits the smallest iPhone, so the window can show it at its real size.
    static let width: CGFloat = 300

    var runs: [Run]
    var alignment: Alignment

    init(runs: [Run], alignment: Alignment = .center) {
        self.runs = runs
        self.alignment = alignment
    }

    init(_ text: String, look: Look = Look(), alignment: Alignment = .center) {
        self.init(runs: text.isEmpty ? [] : [Run(text: text, look: look)], alignment: alignment)
    }

    /// The text with the looks it is marked with; what has no mark gets the look before it.
    init(_ attributed: NSAttributedString, alignment: Alignment) {
        var runs: [Run] = []
        var last = Look()
        attributed.enumerateAttribute(.look, in: NSRange(location: 0, length: attributed.length)) { value, range, _ in
            let look = (value as? LookBox)?.look ?? last
            last = look
            let text = (attributed.string as NSString).substring(with: range)
            if let i = runs.indices.last, runs[i].look == look { runs[i].text += text } else { runs.append(Run(text: text, look: look)) }
        }
        self.init(runs: runs, alignment: alignment)
    }

    var text: String { runs.map(\.text).joined() }
    var isBlank: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var attributed: NSAttributedString {
        let out = NSMutableAttributedString()
        for run in runs { out.append(NSAttributedString(string: run.text, attributes: run.look.attributes)) }
        out.addAttribute(.paragraphStyle, value: alignment.paragraph, range: NSRange(location: 0, length: out.length))
        return out
    }

    /// Without empty lines before the first and after the last word.
    var trimmed: RichText {
        var out = self
        while let first = out.runs.first {
            let text = String(first.text.drop { $0.isNewline })
            if text.isEmpty { out.runs.removeFirst() } else { out.runs[0].text = text; break }
        }
        while let last = out.runs.last {
            var text = last.text
            while let c = text.last, c.isWhitespace { text.removeLast() }
            if text.isEmpty { out.runs.removeLast() } else { out.runs[out.runs.count - 1].text = text; break }
        }
        return out
    }

    /// The color of the whole text; nil when it has several.
    var color: UInt32? {
        guard let first = runs.first?.look.color else { return nil }
        return runs.allSatisfy { $0.look.color == first } ? first : nil
    }

    func colored(_ color: UInt32) -> RichText {
        var out = self
        for i in out.runs.indices { out.runs[i].look.color = color }
        return out
    }
}

extension NSAttributedString.Key {
    /// The `RichText.Look` of a piece of text, in a `LookBox`.
    static let look = NSAttributedString.Key("MarikoLook")
}

/// A look as an attribute: attributed strings compare their values with `isEqual`.
final class LookBox: NSObject {
    let look: RichText.Look
    init(_ look: RichText.Look) { self.look = look }
    override func isEqual(_ object: Any?) -> Bool { (object as? LookBox)?.look == look }
    override var hash: Int { look.family.hashValue ^ look.size.hashValue ^ Int(look.color) }
}

// MARK: - Drawing

extension RichText {
    /// The text laid out on the sheet. The system keeps no links from a layout to its text, so all parts are held here.
    final class Sheet {
        let storage: NSTextStorage
        let manager = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: RichText.width, height: .greatestFiniteMagnitude))

        init(_ text: NSAttributedString) {
            storage = NSTextStorage(attributedString: text)
            container.lineFragmentPadding = 0
            manager.addTextContainer(container)
            storage.addLayoutManager(manager)
            manager.ensureLayout(for: container)
        }

        /// The place of the written lines on the sheet.
        var used: CGRect {
            var out = CGRect.null
            manager.enumerateLineFragments(forGlyphRange: manager.glyphRange(for: container)) { _, line, _, _, _ in out = out.union(line) }
            return out.isNull ? .zero : out
        }

        /// The text of every line, as it is broken on the sheet.
        var lines: [String] {
            var out: [String] = []
            manager.enumerateLineFragments(forGlyphRange: manager.glyphRange(for: container)) { _, _, _, glyphs, _ in
                let range = self.manager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
                out.append((self.storage.string as NSString).substring(with: range).trimmingCharacters(in: .newlines))
            }
            return out
        }

        func draw(at origin: CGPoint) {
            let glyphs = manager.glyphRange(for: container)
            manager.drawBackground(forGlyphRange: glyphs, at: origin)
            manager.drawGlyphs(forGlyphRange: glyphs, at: origin)
        }
    }

    /// Room around the lines, for the background and the outline.
    private var margin: CGFloat { CGFloat(runs.map(\.look.size).max() ?? 0) * 0.35 }

    /// The size of the block in points of the sheet.
    private func blockSize(_ used: CGRect) -> CGSize { CGSize(width: used.width + 2 * margin, height: used.height + 2 * margin) }

    /// Pixels in a point of the sheet at 100 %: the sheet takes nine tenths of the shorter side of the frame.
    static func unit(_ canvas: CGSize) -> CGFloat { min(canvas.width, canvas.height) * 0.9 / width }

    /// The largest zoom: the block stays within twice the longer side of the frame, which keeps its picture reasonable.
    func maxScale(canvas: CGSize) -> Double { Self.maxScale(of: block, canvas: canvas) }

    /// The largest zoom fingers and the slider give: the text is up to one and a half times as wide or as high as the frame. A larger one
    /// is only letters cut off by the frame.
    func usefulScale(canvas: CGSize) -> Double {
        let block = block, k = Self.unit(canvas)
        guard block.width > 0, block.height > 0, k > 0 else { return 1 }
        return min(maxScale(canvas: canvas), max(0.4, Double(min(canvas.width / block.width, canvas.height / block.height) * 1.5 / k)))
    }

    /// The size of the block. Asked for on every step of a gesture, so the last ones are kept.
    private var block: CGSize {
        if let known = Self.blocks.withLock({ $0[self] }) { return known }
        let size = blockSize(Sheet(attributed).used)
        Self.blocks.withLock {
            if $0.count >= 32 { $0.removeAll() }
            $0[self] = size
        }
        return size
    }

    private static let blocks = OSAllocatedUnfairLock(initialState: [RichText: CGSize]())

    private static func maxScale(of block: CGSize, canvas: CGSize) -> Double {
        let largest = max(block.width, block.height) * unit(canvas)
        guard largest > 0 else { return 8 }
        return max(0.2, min(20, Double(2 * max(canvas.width, canvas.height) / largest)))
    }

    /// The zoom at which the whole block is seen: 1, or less for a tall text.
    func fittingScale(canvas: CGSize) -> Double {
        let height = blockSize(Sheet(attributed).used).height * Self.unit(canvas)
        return height > 0 ? min(1, max(0.2, Double(canvas.height * 0.9 / height))) : 1
    }

    /// The picture of the text for a frame of `canvas` pixels. Of `style` only the outline, the background, the zoom and the place are used.
    func render(style s: StyleSettings, canvas: CGSize) -> SubtitleRenderer.Result? {
        guard !isBlank, canvas.width > 0, canvas.height > 0 else { return nil }
        let sheet = Sheet(attributed), used = sheet.used, block = blockSize(used)
        let k = Self.unit(canvas) * CGFloat(min(s.scale, Self.maxScale(of: block, canvas: canvas)))
        let size = CGSize(width: max(2, ceil(block.width * k)), height: max(2, ceil(block.height * k)))
        guard let ctx = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                                  // The order the screen uses: a picture in another one is converted every time it is shown anew.
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        // The origin of text is at the top.
        ctx.translateBy(x: 0, y: size.height)
        ctx.scaleBy(x: k, y: -k)
        let box = CGFloat(s.boxOpacity) / 100 * CGFloat((s.boxColor >> 24) & 0xFF) / 255
        if box > 0 {
            let r = min(margin * 0.85, block.height / 2)
            ctx.setFillColor(UIColor(argb: s.boxColor).withAlphaComponent(box).cgColor)
            ctx.addPath(CGPath(roundedRect: CGRect(origin: .zero, size: block), cornerWidth: r, cornerHeight: r, transform: nil))
            ctx.fillPath()
        }
        UIGraphicsPushContext(ctx)
        defer { UIGraphicsPopContext() }
        let origin = CGPoint(x: margin - used.minX, y: margin - used.minY)
        if s.outline {
            ctx.setLineJoin(.round)
            Sheet(outline(UIColor(argb: s.outlineColor))).draw(at: origin)
        }
        sheet.draw(at: origin)
        guard let image = ctx.makeImage() else { return nil }
        let center = CGPoint(x: canvas.width * CGFloat(s.posXPct) / 100, y: canvas.height * CGFloat(s.posPct) / 100)
        return SubtitleRenderer.Result(image: image, size: size, center: center, rotation: s.rotDeg)
    }

    /// The same text with only the outlines of its letters.
    private func outline(_ color: UIColor) -> NSAttributedString {
        let out = NSMutableAttributedString(attributedString: attributed), all = NSRange(location: 0, length: out.length)
        out.removeAttribute(.underlineStyle, range: all)
        out.addAttributes([.strokeWidth: 14, .strokeColor: color, .foregroundColor: UIColor.clear], range: all)
        return out
    }
}

// MARK: - Titles from before

extension RichText {
    /// The text of a title that was broken into lines by the width of the frame, with these lines written into it, and the zoom that
    /// keeps its size.
    static func converted(from title: TextTitle, canvas: CGSize) -> (text: RichText, scale: Double) {
        let s = title.style
        let (lines, sizePct) = SubtitleRenderer.lines(of: title.text, style: s, canvas: canvas)
        var look = Look(family: s.family, isBold: s.bold && !s.family.hasPrefix("asset:"), isItalic: s.italic, color: s.textColor)
        look.size = Double(max(10, canvas.height * CGFloat(sizePct) / 100) / unit(canvas))
        let text = lines.joined(separator: "\n")
        // Lines wider than the sheet would be broken again: such a text is written smaller and shown larger.
        let widest = lines.map { ($0 as NSString).size(withAttributes: look.attributes).width }.max() ?? 0
        let k = min(1, Double((width - 2) / max(1, widest)))
        look.size *= k
        return (RichText(text, look: look), s.scale / k)
    }
}

// MARK: - Lists

/// Lists in a text: a mark at the start of a line, written as ordinary letters.
enum TextList: Equatable {
    case bullets, numbers

    static let bullet = "•"

    /// A replacement in a text.
    struct Edit: Equatable {
        let range: NSRange
        let text: String
    }

    /// The mark of a line with the space after it, if the line has one.
    static func mark(of line: String) -> (kind: TextList, length: Int)? {
        if line.hasPrefix(bullet + " ") { return (.bullets, 2) }
        let digits = line.prefix { $0.isASCII && $0.isNumber }
        guard !digits.isEmpty, digits.count <= 3, line.dropFirst(digits.count).hasPrefix(". ") else { return nil }
        return (.numbers, digits.count + 2)
    }

    /// Lines with their places; the line break is not a part of a line.
    private static func lines(_ text: String) -> [(range: NSRange, text: String)] {
        var out: [(NSRange, String)] = [], at = 0
        for line in text.components(separatedBy: "\n") {
            let length = (line as NSString).length
            out.append((NSRange(location: at, length: length), line))
            at += length + 1
        }
        return out
    }

    private static func touched(_ range: NSRange, by selection: NSRange) -> Bool {
        selection.location <= NSMaxRange(range) && NSMaxRange(selection) >= range.location
    }

    /// The list all the selected lines belong to.
    static func kind(in text: String, at selection: NSRange) -> TextList? {
        let marks = lines(text).filter { touched($0.range, by: selection) }.map { mark(of: $0.text)?.kind }
        guard let first = marks.first, marks.allSatisfy({ $0 == first }) else { return nil }
        return first
    }

    /// Makes a list of the selected lines, or takes the marks away when they are such a list. The edits are given from the last to the
    /// first, so that they can be made one after another.
    func toggled(in text: String, at selection: NSRange) -> [Edit] {
        let removes = Self.kind(in: text, at: selection) == self
        var number = 0, out: [Edit] = []
        for line in Self.lines(text) {
            let mark = Self.mark(of: line.text)
            var new: String?
            if Self.touched(line.range, by: selection) {
                new = removes ? "" : self == .bullets ? Self.bullet + " " : "\(number + 1). "
            } else if mark?.kind == .numbers {
                new = "\(number + 1). "
            }
            let isNumber = new.map { !$0.isEmpty && !$0.hasPrefix(Self.bullet) } ?? false
            number = isNumber ? number + 1 : 0
            guard let new else { continue }
            let old = NSRange(location: line.range.location, length: mark?.length ?? 0)
            if (text as NSString).substring(with: old) != new { out.append(Edit(range: old, text: new)) }
        }
        return out.reversed()
    }

    /// Numbers of the lists in their order, after lines were added or removed; from the last to the first.
    static func renumbered(_ text: String) -> [Edit] {
        var number = 0, out: [Edit] = []
        for line in lines(text) {
            guard let mark = mark(of: line.text), mark.kind == .numbers else { number = 0; continue }
            number += 1
            let old = NSRange(location: line.range.location, length: mark.length), new = "\(number). "
            if (text as NSString).substring(with: old) != new { out.append(Edit(range: old, text: new)) }
        }
        return out.reversed()
    }

    /// What the return key does in a list: the next mark, or the end of the list on a line that has only a mark. Nil: an ordinary break.
    static func afterReturn(in text: String, at selection: NSRange) -> Edit? {
        guard let line = lines(text).last(where: { $0.range.location <= selection.location }), let mark = mark(of: line.text),
              selection.location >= line.range.location + mark.length else { return nil }
        if line.range.length == mark.length { return Edit(range: line.range, text: "") }
        switch mark.kind {
        case .bullets: return Edit(range: selection, text: "\n" + bullet + " ")
        case .numbers:
            let n = Int(line.text.prefix { $0.isNumber }) ?? 0
            return Edit(range: selection, text: "\n\(n + 1). ")
        }
    }

    /// Deleting the space of a mark takes the whole mark away.
    static func deletingMark(in text: String, range: NSRange) -> Edit? {
        guard range.length == 1, let line = lines(text).last(where: { $0.range.location <= range.location }), let mark = mark(of: line.text),
              range.location == line.range.location + mark.length - 1 else { return nil }
        return Edit(range: NSRange(location: line.range.location, length: mark.length), text: "")
    }
}
