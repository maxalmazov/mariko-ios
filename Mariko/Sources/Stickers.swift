import CoreImage
import ImageIO
import os
import UIKit

/// A sticker over the video: drawn art, emoji, a caption, an animated sticker, an own picture or a GIF.
/// Position is in fractions of the frame, time is on the common timeline. It can move by keyframes.
struct Sticker: Codable, Identifiable, Equatable {
    /// State at a moment of the keyframe motion.
    typealias Key = MotionKey
    typealias State = MotionState

    var id = UUID()
    /// "v:heart" drawn, "e:🎄" emoji, "t:WOW|1" caption, "a:fire" animated, "f:<file>" picture, "g:<file>" GIF.
    var key: String
    var start: Double
    var end: Double
    var cx: Double = 0.5
    var cy: Double = 0.4
    /// Width as a fraction of the frame width.
    var scale: Double = 0.25
    /// Degrees, clockwise.
    var rot: Double = 0
    var alpha: Double = 1
    /// See StickerStore.anim.
    var anim = 0
    var keys: [Key] = []

    /// Values at time tl (from the sticker start).
    func eval(_ tl: Double) -> State {
        Motion.state(of: keys, at: tl, fallback: State(cx: cx, cy: cy, scale: scale, rot: rot, alpha: alpha))
    }

    /// The fields become what is shown at tl (needed for gestures on the screen).
    mutating func applyEval(_ tl: Double) {
        guard !keys.isEmpty else { return }
        let s = eval(tl)
        cx = s.cx; cy = s.cy; scale = s.scale; rot = s.rot; alpha = s.alpha
    }

    /// Writes a keyframe at tl with the current fields; one closer than 0.1 s is updated.
    mutating func setKey(_ tl: Double) {
        keys = Motion.setting(State(cx: cx, cy: cy, scale: scale, rot: rot, alpha: alpha), at: tl, in: keys, length: end - start)
    }

    func hasKey(near tl: Double) -> Bool { keys.contains { abs($0.t - tl) < 0.1 } }
    mutating func removeKey(near tl: Double) { keys.removeAll { abs($0.t - tl) < 0.1 } }
}

/// Sticker packs, pictures and animations.
enum StickerStore {
    struct Packs: Decodable {
        let packNames: [String]
        let packs: [[String]]
        let animatedTitles: [String]
        let animNames: [String]
        let subscribeText: String
    }

    /// Pack names, captions and titles are Russian texts, kept in stickers_ru.json.
    static let data: Packs = {
        guard let url = Bundle.main.url(forResource: "stickers_ru", withExtension: "json"),
              let d = try? Data(contentsOf: url),
              let v = try? JSONDecoder().decode(Packs.self, from: d) else {
            return Packs(packNames: [], packs: [], animatedTitles: [], animNames: [], subscribeText: "")
        }
        return v
    }()

    static var packNames: [String] { data.packNames }

    static func pack(_ i: Int) -> [String] {
        let p = data.packs[i]
        if p == ["@animated"] { return StickerArt.animated.map { "a:" + $0 } }
        return p
    }

    /// Whether the pack consists of captions. The own pictures come after the last pack and are never wide.
    static func isWide(pack i: Int) -> Bool { data.packs.indices.contains(i) && pack(i).first?.hasPrefix("t:") == true }

    static var animNames: [String] { data.animNames }

    static let dir: URL = {
        let d = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Stickers", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    /// Own pictures and GIFs, newest first.
    static func mine() -> [String] {
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.creationDateKey])) ?? []
        return files.sorted { a, b in
            let da = (try? a.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
            let db = (try? b.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
            return da > db
        }
        .map { ($0.pathExtension.lowercased() == "gif" ? "g:" : "f:") + $0.lastPathComponent }
    }

    static func saveMine(_ data: Data, ext: String) -> String? {
        let name = UUID().uuidString + "." + ext
        do {
            try data.write(to: dir.appendingPathComponent(name))
            return (ext == "gif" ? "g:" : "f:") + name
        } catch {
            return nil
        }
    }

    static func isAnimated(_ key: String) -> Bool { key.hasPrefix("a:") || key.hasPrefix("g:") }

    static func defaultAnim(_ key: String) -> Int {
        if isAnimated(key) { return 0 }
        if key.hasPrefix("t:") { return 3 }
        let pool = [1, 2, 3, 5]
        let h = key.unicodeScalars.reduce(0) { $0 &* 31 &+ Int($1.value) } & Int.max
        return pool[h % pool.count]
    }

    /// Offset (fractions of the frame height), scale and rotation of an animation at time t from the sticker start.
    static func anim(_ a: Int, _ t: Double) -> (dx: Double, dy: Double, scale: Double, rot: Double) {
        switch a {
        case 1: return (0, -0.14 * abs(sin(.pi * t / 0.8)), 1, 0)
        case 2: return (0, 0, 1, 9 * sin(2 * .pi * t / 1.1))
        case 3: return (0, 0, 1 + 0.09 * sin(2 * .pi * t / 0.9), 0)
        case 4: return (0, 0, 1, (t / 3).truncatingRemainder(dividingBy: 1) * 360)
        case 5: return (0.03 * cos(2 * .pi * t / 3.1), 0.05 * sin(2 * .pi * t / 2.2), 1, 0)
        case 6:
            let k = min(1, t / 0.45)
            let s = k >= 1 ? 1 : 1 - pow(1 - k, 3) * cos(k * 10)
            return (0, 0, max(0.01, s), 0)
        case 7: return (0.012 * sin(2 * .pi * t * 9), 0, 1, 4 * sin(2 * .pi * t * 7))
        default: return (0, 0, 1, 0)
        }
    }

    /// Sizes go in 32 px steps so pinching does not create dozens of nearly equal copies.
    static func bucket(_ px: CGFloat) -> Int { max(64, min(512, (Int(px) + 31) / 32 * 32)) }

    private static let cache: NSCache<NSString, CGImage> = {
        let c = NSCache<NSString, CGImage>()
        c.totalCostLimit = 48 * 1024 * 1024
        return c
    }()

    /// Picture of a sticker at time t (animated ones change with t), about px pixels wide.
    /// - Parameter waiting: For a GIF that is not decoded yet: wait for it (export) or return nil now and
    ///   decode in the background (preview, which redraws when it is ready).
    static func image(_ key: String, px: CGFloat, t: Double = 0, waiting: Bool = false) -> CGImage? {
        if key.hasPrefix("a:") { return StickerArt.animatedFrame(String(key.dropFirst(2)), px: max(64, Int(px)), t: t) }
        if key.hasPrefix("g:") { return GifStore.frame(String(key.dropFirst(2)), t: t, waiting: waiting) }
        let size = bucket(px)
        let ck = "\(key)@\(size)" as NSString
        if let hit = cache.object(forKey: ck) { return hit }
        let img: CGImage?
        switch key.prefix(2) {
        case "v:": img = StickerArt.vector(String(key.dropFirst(2)), px: size)
        case "e:": img = StickerArt.emoji(String(key.dropFirst(2)), px: size)
        case "t:":
            let body = String(key.dropFirst(2))
            let parts = body.split(separator: "|", maxSplits: 1).map(String.init)
            img = StickerArt.text(parts.first ?? "", style: Int(parts.count > 1 ? parts[1] : "0") ?? 0, px: size)
        default:
            let url = dir.appendingPathComponent(String(key.dropFirst(2)))
            img = UIImage(contentsOfFile: url.path).flatMap { scaled($0, maxSide: max(size, 512)) }
        }
        if let img { cache.setObject(img, forKey: ck, cost: img.width * img.height * 4) }
        return img
    }

    private static func scaled(_ ui: UIImage, maxSide: Int) -> CGImage? {
        let s = min(1, CGFloat(maxSide) / max(ui.size.width, ui.size.height))
        let size = CGSize(width: max(1, ui.size.width * s), height: max(1, ui.size.height * s))
        let f = UIGraphicsImageRendererFormat()
        f.scale = 1
        return UIGraphicsImageRenderer(size: size, format: f).image { _ in ui.draw(in: CGRect(origin: .zero, size: size)) }.cgImage
    }

    /// Drops cached sticker pictures (memory warning); they are drawn again when needed.
    static func purgeCache() { cache.removeAllObjects() }

    /// Kind of sticker for the settings header.
    static func kind(_ key: String) -> String {
        switch key.prefix(2) {
        case "a:":
            if let i = StickerArt.animated.firstIndex(of: String(key.dropFirst(2))), data.animatedTitles.indices.contains(i) {
                return data.animatedTitles[i]
            }
            return localized("Animated sticker")
        case "g:": return "GIF"
        case "t:": return localized("Caption")
        case "e:": return localized("Emoji")
        case "v:": return localized("Sticker")
        default: return localized("Own picture")
        }
    }
}

/// Animated GIFs: frames and delays, with a strict memory budget.
///
/// A GIF keeps at most `maxFrames` frames (others are skipped, their time goes to the kept ones),
/// frames are at most `maxSide` px, and at most two GIFs / `budgetBytes` stay decoded.
/// Decoding happens on one background queue, never under the lock, and each file is decoded
/// only once even when several callers ask for it at the same time.
enum GifStore {
    static let maxFrames = 90
    static let maxSide = 320
    static let budgetBytes = 64 * 1024 * 1024
    /// Files larger than this, or with a bigger canvas, are refused before any frame is decoded.
    static let maxFileBytes = 80 * 1024 * 1024
    static let maxCanvasPixels = 40_000_000
    static let notificationName = Notification.Name("GifStore.didDecode")

    /// Immutable after creation, so `@unchecked Sendable` is safe.
    final class Gif: @unchecked Sendable {
        let frames: [CGImage]
        let starts: [Double]
        let total: Double
        let bytes: Int

        init(frames: [CGImage], starts: [Double], total: Double) {
            self.frames = frames
            self.starts = starts
            self.total = total
            bytes = frames.reduce(0) { $0 + $1.bytesPerRow * $1.height }
        }
    }

    private struct State {
        var loaded: [String: Gif] = [:]
        /// Least recently used first.
        var order: [String] = []
        var decoding: [String: DispatchGroup] = [:]
        var failed = Set<String>()
        var decodeCount = 0
    }

    /// `uncheckedState`: Gif and DispatchGroup are thread-safe; State is only touched inside the lock.
    private static let state = OSAllocatedUnfairLock(uncheckedState: State())
    /// One decode at a time keeps peak memory low.
    private static let decodeQueue = DispatchQueue(label: "mariko.gif", qos: .userInitiated)

    /// How many decodes ran (diagnostics and tests).
    static var decodeCount: Int { state.withLockUnchecked { $0.decodeCount } }
    static var loadedCount: Int { state.withLockUnchecked { $0.loaded.count } }
    static var loadedBytes: Int { state.withLockUnchecked { $0.loaded.values.reduce(0) { $0 + $1.bytes } } }

    static func frame(_ file: String, t: Double, waiting: Bool = false) -> CGImage? {
        guard let g = gif(file, waiting: waiting), !g.frames.isEmpty else { return nil }
        let tt = g.total > 0 ? t.truncatingRemainder(dividingBy: g.total) : 0
        var lo = 0, hi = g.starts.count - 1
        // Binary search: the last frame that starts at or before tt.
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if g.starts[mid] <= tt { lo = mid } else { hi = mid - 1 }
        }
        return g.frames[lo]
    }

    /// The decoded GIF, starting (or joining) its decode when needed.
    static func gif(_ file: String, waiting: Bool) -> Gif? {
        enum Step {
            case hit(Gif)
            case join(DispatchGroup)
            case start(DispatchGroup)
            case unavailable
        }
        let step: Step = state.withLockUnchecked { s in
            if let g = s.loaded[file] {
                s.order.removeAll { $0 == file }
                s.order.append(file)
                return .hit(g)
            }
            if s.failed.contains(file) { return .unavailable }
            if let group = s.decoding[file] { return .join(group) }
            let group = DispatchGroup()
            group.enter()
            s.decoding[file] = group
            s.decodeCount += 1
            return .start(group)
        }
        switch step {
        case .hit(let g):
            return g
        case .unavailable:
            return nil
        case .join(let group):
            guard waiting else { return nil }
            group.wait()
            return state.withLockUnchecked { $0.loaded[file] }
        case .start(let group):
            let url = StickerStore.dir.appendingPathComponent(file)
            decodeQueue.async {
                let g = autoreleasepool { decode(url) }
                store(g, for: file)
                group.leave()
                NotificationCenter.default.post(name: notificationName, object: nil)
            }
            guard waiting else { return nil }
            group.wait()
            return state.withLockUnchecked { $0.loaded[file] }
        }
    }

    private static func store(_ g: Gif?, for file: String) {
        state.withLockUnchecked { s in
            s.decoding[file] = nil
            guard let g else {
                s.failed.insert(file)
                return
            }
            s.loaded[file] = g
            s.order.removeAll { $0 == file }
            s.order.append(file)
            // Keep the newest GIFs within the budget, and never more than two.
            while s.order.count > 1, s.order.count > 2 || s.order.compactMap({ s.loaded[$0]?.bytes }).reduce(0, +) > budgetBytes {
                s.loaded.removeValue(forKey: s.order.removeFirst())
            }
        }
    }

    /// Which source frames to keep: every k-th so that at most `limit` remain.
    static func keptIndices(count: Int, limit: Int) -> [Int] {
        guard count > 0 else { return [] }
        let step = max(1, Int((Double(count) / Double(max(1, limit))).rounded(.up)))
        return Array(stride(from: 0, to: count, by: step))
    }

    /// Decodes a GIF within the limits; nil for a file that is not a GIF or is too big to be sensible.
    static func decode(_ url: URL) -> Gif? {
        let fileBytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard fileBytes > 0, fileBytes <= maxFileBytes,
              let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let count = CGImageSourceGetCount(src)
        guard count > 0 else { return nil }
        // Check the canvas before allocating anything for frames.
        if let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] {
            let w = props[kCGImagePropertyPixelWidth] as? Int ?? 0
            let h = props[kCGImagePropertyPixelHeight] as? Int ?? 0
            guard w > 0, h > 0, w * h <= maxCanvasPixels else { return nil }
        }
        var delays = [Double](repeating: 0.1, count: count)
        for i in 0..<count {
            if let props = CGImageSourceCopyPropertiesAtIndex(src, i, nil) as? [CFString: Any],
               let g = props[kCGImagePropertyGIFDictionary] as? [CFString: Any] {
                let d = (g[kCGImagePropertyGIFUnclampedDelayTime] as? Double) ?? (g[kCGImagePropertyGIFDelayTime] as? Double) ?? 0.1
                delays[i] = d < 0.02 ? 0.1 : d
            }
        }
        let keep = keptIndices(count: count, limit: maxFrames)
        let opts = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: maxSide,
                    kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        var frames: [CGImage] = []
        var starts: [Double] = []
        var t = 0.0
        for (n, i) in keep.enumerated() {
            let next = n + 1 < keep.count ? keep[n + 1] : count
            let frame = autoreleasepool { CGImageSourceCreateThumbnailAtIndex(src, i, opts) }
            if let frame {
                frames.append(frame)
                starts.append(t)
            }
            t += delays[i..<next].reduce(0, +)
        }
        return frames.isEmpty ? nil : Gif(frames: frames, starts: starts, total: t)
    }

    /// Frees every decoded GIF that is not being decoded right now (memory warning). Callers that
    /// hold a GIF keep it alive until they are done; a later request decodes it again.
    static func purge() {
        state.withLockUnchecked { s in
            s.loaded.removeAll()
            s.order.removeAll()
            s.failed.removeAll()
        }
    }
}

/// Stickers drawn in code in the "outlined drawing" style: a dark outline and a white die-cut border.
/// Coordinates are on a 100×100 grid, the same as in the Android version.
enum StickerArt {
    static let drawings = ["heart", "star", "sun", "cloud", "snowflake", "tree", "gift", "lotus", "moon",
                        "flower", "bolt", "crown", "house", "burst", "sparkles", "cup", "leaf", "rainbow", "note", "balloon"]
    static let animated = ["beat", "spinstar", "hearts", "confetti", "snow", "fire", "eyes",
                           "equalizer", "wave", "lol", "sparkle", "fireworks", "typing", "subscribe", "balloon", "sunspin", "clap", "rocket"]
    private static let ink = UIColor(argb: 0xFF2B2438)
    private static let textStyles: [(UInt32, UInt32)] = [(0xFFFF3B5C, 0xFFFFFFFF), (0xFFFFE14D, 0xFF2B2438), (0xFF2EC27E, 0xFFFFFFFF),
                                                         (0xFF7B4DFF, 0xFFFFFFFF), (0xFFFF5FB5, 0xFFFFFFFF), (0xFFFF8A1F, 0xFF2B2438)]
    private static let conf: [UInt32] = [0xFFFF3B5C, 0xFFFFD43B, 0xFF2EC27E, 0xFF7B4DFF, 0xFFFF5FB5, 0xFF38BDF8]

    private static func render(_ size: CGSize, _ draw: (CGContext) -> Void) -> CGImage? {
        let f = UIGraphicsImageRendererFormat()
        f.scale = 1
        f.opaque = false
        return UIGraphicsImageRenderer(size: size, format: f).image { draw($0.cgContext) }.cgImage
    }

    private static func fill(_ c: CGContext, _ p: CGPath, _ color: UInt32) {
        c.addPath(p)
        c.setFillColor(UIColor(argb: color).cgColor)
        c.fillPath()
    }

    private static func stroke(_ c: CGContext, _ p: CGPath, _ w: CGFloat, color: UIColor = ink) {
        c.addPath(p)
        c.setStrokeColor(color.cgColor)
        c.setLineWidth(w)
        c.setLineJoin(.round)
        c.setLineCap(.round)
        c.strokePath()
    }

    /// Fill with an outline.
    private static func shape(_ c: CGContext, _ p: CGPath, _ color: UInt32, _ lw: CGFloat) {
        fill(c, p, color)
        stroke(c, p, lw)
    }

    private static func circle(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) -> CGPath {
        CGPath(ellipseIn: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r), transform: nil)
    }

    private static func oval(_ r: CGRect) -> CGPath { CGPath(ellipseIn: r, transform: nil) }

    private static func rrect(_ r: CGRect, _ rad: CGFloat) -> CGPath {
        CGPath(roundedRect: r, cornerWidth: min(rad, r.width / 2), cornerHeight: min(rad, r.height / 2), transform: nil)
    }

    /// Arc of an oval, angles in degrees clockwise from 3 o'clock (screen coordinates).
    private static func arc(_ r: CGRect, _ start: Double, _ sweep: Double) -> CGPath {
        let p = CGMutablePath()
        let n = 32
        for i in 0...n {
            let a = (start + sweep * Double(i) / Double(n)) * .pi / 180
            let pt = CGPoint(x: r.midX + r.width / 2 * CGFloat(Foundation.cos(a)), y: r.midY + r.height / 2 * CGFloat(Foundation.sin(a)))
            if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
        }
        return p
    }

    private static func star(_ cx: CGFloat, _ cy: CGFloat, _ ro: CGFloat, _ ri: CGFloat, _ n: Int, _ rot: Double) -> CGPath {
        let p = CGMutablePath()
        for i in 0..<(n * 2) {
            let a = (rot + Double(i) * 180 / Double(n)) * .pi / 180
            let r = i % 2 == 0 ? ro : ri
            let pt = CGPoint(x: cx + CGFloat(cos(a)) * r, y: cy + CGFloat(sin(a)) * r)
            if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
        }
        p.closeSubpath()
        return p
    }

    private static func face(_ c: CGContext, _ cx: CGFloat, _ cy: CGFloat, _ s: CGFloat) {
        fill(c, circle(cx - s * 0.3, cy, s * 0.09), 0xFF2B2438)
        fill(c, circle(cx + s * 0.3, cy, s * 0.09), 0xFF2B2438)
        stroke(c, arc(CGRect(x: cx - s * 0.2, y: cy + s * 0.02, width: s * 0.4, height: s * 0.32), 20, 140), s * 0.07)
        fill(c, circle(cx - s * 0.52, cy + s * 0.2, s * 0.1), 0x66FF5C7A)
        fill(c, circle(cx + s * 0.52, cy + s * 0.2, s * 0.1), 0x66FF5C7A)
    }

    private static func rotated(_ c: CGContext, _ deg: Double, _ x: CGFloat, _ y: CGFloat, _ body: () -> Void) {
        c.saveGState()
        c.translateBy(x: x, y: y)
        c.rotate(by: deg * .pi / 180)
        c.translateBy(x: -x, y: -y)
        body()
        c.restoreGState()
    }

    /// Drawing `name` in an S×S square (without the white border).
    private static func art(_ name: String, _ S: Int) -> CGImage? {
        render(CGSize(width: S, height: S)) { c in drawArt(c, name, S) }
    }

    private static func drawArt(_ c: CGContext, _ name: String, _ S: Int) {
            let u = CGFloat(S) / 100, lw = 3.2 * u
            func P(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * u, y: y * u) }
            func R(_ l: CGFloat, _ t: CGFloat, _ r: CGFloat, _ b: CGFloat) -> CGRect { CGRect(x: l * u, y: t * u, width: (r - l) * u, height: (b - t) * u) }
            switch name {
            case "heart":
                let p = CGMutablePath()
                p.move(to: P(50, 88))
                p.addCurve(to: P(30, 18), control1: P(8, 58), control2: P(6, 22))
                p.addCurve(to: P(50, 32), control1: P(42, 16), control2: P(50, 26))
                p.addCurve(to: P(70, 18), control1: P(50, 26), control2: P(58, 16))
                p.addCurve(to: P(50, 88), control1: P(94, 22), control2: P(92, 58))
                p.closeSubpath()
                shape(c, p, 0xFFFF4D6D, lw)
                fill(c, oval(R(24, 26, 36, 38)), 0x88FFFFFF)
                face(c, 50 * u, 50 * u, 22 * u)
            case "star":
                shape(c, star(50 * u, 54 * u, 44 * u, 20 * u, 5, -90), 0xFFFFD43B, lw)
                face(c, 50 * u, 56 * u, 20 * u)
            case "sun":
                for i in 0..<12 {
                    rotated(c, Double(i * 30), 50 * u, 50 * u) {
                        let r = CGMutablePath()
                        r.move(to: P(50, 6)); r.addLine(to: P(56, 22)); r.addLine(to: P(44, 22)); r.closeSubpath()
                        shape(c, r, 0xFFFFA62B, lw * 0.8)
                    }
                }
                shape(c, circle(50 * u, 50 * u, 28 * u), 0xFFFFD43B, lw)
                face(c, 50 * u, 48 * u, 26 * u)
            case "cloud":
                let p = CGMutablePath()
                p.addPath(circle(32 * u, 58 * u, 20 * u)); p.addPath(circle(54 * u, 42 * u, 24 * u)); p.addPath(circle(72 * u, 60 * u, 18 * u))
                p.addPath(rrect(R(30, 52, 74, 78), 12 * u))
                stroke(c, p, lw * 2)
                fill(c, p, 0xFFEAF6FF)
                face(c, 52 * u, 56 * u, 22 * u)
            case "snowflake":
                for pass in 0..<2 {
                    for i in 0..<6 {
                        rotated(c, Double(i * 60), 50 * u, 50 * u) {
                            let p = CGMutablePath()
                            for (a, b) in [((50, 50), (50, 10)), ((50, 26), (40, 16)), ((50, 26), (60, 16)), ((50, 38), (43, 31)), ((50, 38), (57, 31))] {
                                p.move(to: P(CGFloat(a.0), CGFloat(a.1))); p.addLine(to: P(CGFloat(b.0), CGFloat(b.1)))
                            }
                            stroke(c, p, (pass == 0 ? 9 : 5) * u, color: pass == 0 ? ink : UIColor(argb: 0xFFD8F1FF))
                        }
                    }
                }
            case "tree":
                shape(c, rrect(R(43, 78, 57, 94), 3 * u), 0xFF9A5B2E, lw * 0.8)
                for i in stride(from: 2, through: 0, by: -1) {
                    let top = CGFloat(10 + i * 20), hw = CGFloat(22 + i * 10), bot = CGFloat(38 + i * 20)
                    let p = CGMutablePath()
                    p.move(to: P(50, top)); p.addLine(to: P(50 + hw, bot)); p.addLine(to: P(50 - hw, bot)); p.closeSubpath()
                    shape(c, p, i == 0 ? 0xFF2FB36A : i == 1 ? 0xFF25A05C : 0xFF1C8C4D, lw)
                }
                shape(c, star(50 * u, 10 * u, 9 * u, 4 * u, 5, -90), 0xFFFFD43B, lw * 0.7)
                let cols: [UInt32] = [0xFFFF4D6D, 0xFF4DA3FF, 0xFFFFD43B, 0xFFFF4D6D, 0xFF4DA3FF]
                let bl: [(CGFloat, CGFloat)] = [(44, 36), (58, 52), (38, 58), (62, 74), (40, 78)]
                for i in 0..<5 { shape(c, circle(bl[i].0 * u, bl[i].1 * u, 4 * u), cols[i], lw * 0.5) }
            case "gift":
                shape(c, rrect(R(14, 40, 86, 90), 6 * u), 0xFFFF4D6D, lw)
                shape(c, rrect(R(8, 30, 92, 48), 6 * u), 0xFFFF7A93, lw)
                shape(c, CGPath(rect: R(44, 30, 56, 90), transform: nil), 0xFFFFE14D, lw * 0.8)
                let bow = CGMutablePath()
                bow.addPath(oval(R(24, 12, 50, 32))); bow.addPath(oval(R(50, 12, 76, 32)))
                shape(c, bow, 0xFFFFE14D, lw)
            case "lotus":
                let ang: [Double] = [-60, 60, -30, 30, 0]
                let cols: [UInt32] = [0xFFFF9EC7, 0xFFFF9EC7, 0xFFFF7FB4, 0xFFFF7FB4, 0xFFFFB3D4]
                for i in 0..<5 {
                    rotated(c, ang[i], 50 * u, 82 * u) {
                        let p = CGMutablePath()
                        p.move(to: P(50, 82))
                        p.addCurve(to: P(50, 14), control1: P(24, 62), control2: P(32, 28))
                        p.addCurve(to: P(50, 82), control1: P(68, 28), control2: P(76, 62))
                        shape(c, p, cols[i], lw)
                    }
                }
                let base = CGMutablePath()
                base.move(to: P(14, 78)); base.addQuadCurve(to: P(86, 78), control: P(50, 98))
                stroke(c, base, lw * 1.4)
            case "moon":
                let p = circle(50 * u, 50 * u, 38 * u).subtracting(circle(70 * u, 40 * u, 32 * u))
                shape(c, p, 0xFFFFE680, lw)
                face(c, 36 * u, 54 * u, 16 * u)
                shape(c, star(80 * u, 24 * u, 11 * u, 5 * u, 5, -90), 0xFFFFD43B, lw * 0.7)
            case "flower":
                for i in 0..<6 {
                    rotated(c, Double(i * 60), 50 * u, 50 * u) { shape(c, oval(R(38, 8, 62, 40)), 0xFFFF9EC7, lw) }
                }
                shape(c, circle(50 * u, 50 * u, 17 * u), 0xFFFFD43B, lw)
                face(c, 50 * u, 48 * u, 13 * u)
            case "bolt":
                let p = CGMutablePath()
                p.move(to: P(58, 6)); p.addLine(to: P(22, 54)); p.addLine(to: P(46, 54)); p.addLine(to: P(38, 94))
                p.addLine(to: P(80, 40)); p.addLine(to: P(54, 40)); p.closeSubpath()
                shape(c, p, 0xFFFFE14D, lw)
            case "crown":
                let p = CGMutablePath()
                p.move(to: P(10, 78)); p.addLine(to: P(6, 28)); p.addLine(to: P(32, 50)); p.addLine(to: P(50, 16))
                p.addLine(to: P(68, 50)); p.addLine(to: P(94, 28)); p.addLine(to: P(90, 78)); p.closeSubpath()
                shape(c, p, 0xFFFFC93C, lw)
                shape(c, CGPath(rect: R(10, 78, 90, 90), transform: nil), 0xFFFFA62B, lw)
                let cols: [UInt32] = [0xFFFF4D6D, 0xFF4DA3FF, 0xFF2EC27E]
                for i in 0..<3 { fill(c, circle(CGFloat(30 + i * 20) * u, 84 * u, 3.5 * u), cols[i]) }
            case "house":
                shape(c, CGPath(rect: R(16, 46, 84, 90), transform: nil), 0xFFFFE8C2, lw)
                let roof = CGMutablePath()
                roof.move(to: P(6, 48)); roof.addLine(to: P(50, 10)); roof.addLine(to: P(94, 48)); roof.closeSubpath()
                shape(c, roof, 0xFFFF6B5E, lw)
                shape(c, rrect(R(42, 62, 62, 90), 8 * u), 0xFF9A5B2E, lw * 0.8)
                shape(c, CGPath(rect: R(22, 56, 36, 70), transform: nil), 0xFF9ED8FF, lw * 0.7)
            case "burst":
                shape(c, star(50 * u, 50 * u, 46 * u, 28 * u, 12, -90), 0xFFFF4D6D, lw)
                shape(c, star(50 * u, 50 * u, 30 * u, 18 * u, 12, -75), 0xFFFFE14D, lw * 0.8)
            case "sparkles":
                let s: [(CGFloat, CGFloat, CGFloat)] = [(40, 56, 32), (76, 24, 16), (78, 78, 14)]
                let cols: [UInt32] = [0xFFFFE14D, 0xFFFF9EC7, 0xFF9ED8FF]
                for i in 0..<3 {
                    let x = s[i].0 * u, y = s[i].1 * u, r = s[i].2 * u
                    let p = CGMutablePath()
                    p.move(to: CGPoint(x: x, y: y - r))
                    p.addQuadCurve(to: CGPoint(x: x + r, y: y), control: CGPoint(x: x, y: y))
                    p.addQuadCurve(to: CGPoint(x: x, y: y + r), control: CGPoint(x: x, y: y))
                    p.addQuadCurve(to: CGPoint(x: x - r, y: y), control: CGPoint(x: x, y: y))
                    p.addQuadCurve(to: CGPoint(x: x, y: y - r), control: CGPoint(x: x, y: y))
                    p.closeSubpath()
                    shape(c, p, cols[i], lw * 0.8)
                }
            case "cup":
                stroke(c, arc(R(60, 42, 90, 70), -80, 170), 7 * u)
                let cup = CGMutablePath()
                cup.move(to: P(20, 34)); cup.addLine(to: P(74, 34)); cup.addLine(to: P(68, 80))
                cup.addQuadCurve(to: P(56, 90), control: P(66, 90)); cup.addLine(to: P(38, 90))
                cup.addQuadCurve(to: P(26, 80), control: P(28, 90)); cup.closeSubpath()
                shape(c, cup, 0xFFFFFFFF, lw)
                fill(c, CGPath(rect: R(24, 50, 71, 62), transform: nil), 0xFFFF7A93)
                let s1 = CGMutablePath()
                s1.move(to: P(36, 26)); s1.addQuadCurve(to: P(38, 10), control: P(30, 18))
                s1.move(to: P(54, 26)); s1.addQuadCurve(to: P(56, 10), control: P(48, 18))
                stroke(c, s1, lw * 0.9)
            case "leaf":
                let p = CGMutablePath()
                p.move(to: P(14, 86))
                p.addCurve(to: P(90, 10), control1: P(8, 40), control2: P(40, 10))
                p.addCurve(to: P(14, 86), control1: P(92, 56), control2: P(62, 92))
                p.closeSubpath()
                shape(c, p, 0xFF4CC26B, lw)
                let v = CGMutablePath()
                v.move(to: P(14, 86)); v.addLine(to: P(66, 34))
                stroke(c, v, lw * 0.8)
            case "rainbow":
                let cols: [UInt32] = [0xFFFF4D6D, 0xFFFFA62B, 0xFFFFE14D, 0xFF4CC26B, 0xFF4DA3FF]
                for i in 0..<cols.count {
                    let r = CGFloat(42 - i * 7)
                    stroke(c, arc(R(50 - r, 62 - r, 50 + r, 62 + r), 180, 180), 7.4 * u, color: UIColor(argb: cols[i]))
                }
                shape(c, circle(12 * u, 66 * u, 10 * u), 0xFFFFFFFF, lw * 0.8)
                shape(c, circle(88 * u, 66 * u, 10 * u), 0xFFFFFFFF, lw * 0.8)
            case "note":
                let stem = CGMutablePath()
                stem.move(to: P(36, 74)); stem.addLine(to: P(36, 16)); stem.addLine(to: P(78, 8)); stem.addLine(to: P(78, 64))
                stroke(c, stem, 5 * u)
                shape(c, oval(R(16, 64, 42, 84)), 0xFF7B4DFF, lw)
                shape(c, oval(R(58, 54, 84, 74)), 0xFF7B4DFF, lw)
            case "balloon":
                let str = CGMutablePath()
                str.move(to: P(50, 78)); str.addCurve(to: P(50, 98), control1: P(40, 86), control2: P(60, 90))
                stroke(c, str, lw * 0.7)
                let knot = CGMutablePath()
                knot.move(to: P(50, 70)); knot.addLine(to: P(44, 78)); knot.addLine(to: P(56, 78)); knot.closeSubpath()
                shape(c, knot, 0xFFFF4D6D, lw * 0.7)
                shape(c, oval(R(20, 6, 80, 70)), 0xFFFF4D6D, lw)
                fill(c, oval(R(30, 16, 42, 32)), 0x88FFFFFF)
            default:
                fill(c, circle(50 * u, 50 * u, 30 * u), 0xFFFFD43B)
            }
    }

    /// White die-cut border around the opaque part, like real stickers.
    static func dieCut(_ src: CGImage, _ r: Int) -> CGImage? {
        let w = src.width + r * 2, h = src.height + r * 2
        return render(CGSize(width: w, height: h)) { c in
            // UIKit-style context: flip so the image is drawn upright.
            c.translateBy(x: 0, y: CGFloat(h))
            c.scaleBy(x: 1, y: -1)
            let rect = CGRect(x: 0, y: 0, width: src.width, height: src.height)
            for ring in 1...2 {
                let rr = CGFloat(r * ring) / 2
                for i in 0..<24 {
                    let a = Double.pi * 2 * Double(i) / 24
                    c.saveGState()
                    let o = rect.offsetBy(dx: CGFloat(r) + CGFloat(cos(a)) * rr, dy: CGFloat(r) + CGFloat(sin(a)) * rr)
                    c.clip(to: o, mask: src)
                    c.setFillColor(UIColor.white.cgColor)
                    c.fill(o)
                    c.restoreGState()
                }
            }
            c.draw(src, in: rect.offsetBy(dx: CGFloat(r), dy: CGFloat(r)))
        }
    }

    static func vector(_ name: String, px: Int) -> CGImage? {
        let pad = max(3, px / 22)
        guard let a = art(name, px - pad * 2) else { return nil }
        return dieCut(a, pad)
    }

    /// Emoji with a white border.
    static func emoji(_ e: String, px: Int) -> CGImage? {
        let pad = max(3, px / 22)
        let inner = px - pad * 2
        guard let b = render(CGSize(width: inner, height: inner), { _ in
            let font = UIFont.systemFont(ofSize: CGFloat(inner) * 0.78)
            let s = NSAttributedString(string: e, attributes: [.font: font])
            let sz = s.size()
            s.draw(at: CGPoint(x: (CGFloat(inner) - sz.width) / 2, y: (CGFloat(inner) - sz.height) / 2))
        }) else { return nil }
        return dieCut(b, pad)
    }

    /// Caption sticker ("WOW", "Love"…); style is the color pair number.
    static func text(_ text: String, style: Int, px: Int) -> CGImage? {
        let st = textStyles[abs(style) % textStyles.count]
        let font = UIFont.systemFont(ofSize: CGFloat(px) * 0.22, weight: .black)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor(argb: st.1)]
        let s = NSAttributedString(string: text, attributes: attrs)
        let tw = s.size().width
        let padX = CGFloat(px) * 0.09, h = CGFloat(px) * 0.36
        let w = max(tw + padX * 2, h)
        let pad = max(3, px / 28)
        guard let inner = render(CGSize(width: w + 6, height: h + 6), { c in
            let r = CGRect(x: 3, y: 3, width: w, height: h)
            let p = rrect(r, h * 0.45)
            fill(c, p, st.0)
            stroke(c, p, max(2, CGFloat(px) * 0.016))
            let sz = s.size()
            s.draw(at: CGPoint(x: r.midX - sz.width / 2, y: r.midY - sz.height / 2))
        }) else { return nil }
        return dieCut(inner, pad)
    }

    private static func drawImage(_ c: CGContext, _ img: CGImage?, _ cx: CGFloat, _ cy: CGFloat, _ scale: CGFloat, _ rot: Double, _ alpha: CGFloat) {
        guard let img else { return }
        c.saveGState()
        c.setAlpha(max(0, min(1, alpha)))
        c.translateBy(x: cx, y: cy)
        c.rotate(by: rot * .pi / 180)
        c.scaleBy(x: scale, y: -scale)
        let w = CGFloat(img.width), h = CGFloat(img.height)
        c.draw(img, in: CGRect(x: -w / 2, y: -h / 2, width: w, height: h))
        c.restoreGState()
    }

    /// Frame of an animated sticker at time t; looped, transparent background.
    static func animatedFrame(_ name: String, px: Int, t: Double) -> CGImage? {
        let S = max(64, px)
        let base = CGFloat(max(48, S * 3 / 4))
        let Sf = CGFloat(S)
        return render(CGSize(width: S, height: S)) { c in drawAnimated(c, name, Sf: Sf, base: base, t: t) }
    }

    private static func drawAnimated(_ c: CGContext, _ name: String, Sf: CGFloat, base: CGFloat, t: Double) {
            let u = Sf / 100
            func img(_ key: String, _ size: CGFloat) -> CGImage? { StickerStore.image(key, px: size) }
            switch name {
            case "beat":
                let ph = t.truncatingRemainder(dividingBy: 1.1) / 1.1
                let s = 1 + 0.16 * exp(-pow((ph - 0.12) * 12, 2)) + 0.11 * exp(-pow((ph - 0.34) * 12, 2))
                drawImage(c, img("v:heart", base), Sf / 2, Sf / 2, CGFloat(s), 0, 1)
            case "spinstar":
                drawImage(c, img("v:star", base), Sf / 2, Sf / 2, CGFloat(1 + 0.08 * sin(t * 6)), sin(t * 3) * 14, 1)
                for i in 0..<4 {
                    let a = t * 2 + Double(i) * .pi / 2
                    let tw = CGFloat(max(0, sin(t * 5 + Double(i) * 1.7)))
                    fill(c, star(Sf / 2 + CGFloat(cos(a)) * 44 * u, Sf / 2 + CGFloat(sin(a)) * 44 * u, 6 * u * tw, 2 * u * tw, 4, 0), 0xFFFFFFFF)
                }
            case "hearts":
                let h = img("v:heart", max(48, Sf / 2))
                for i in 0..<6 {
                    let ph = ((t / 2.4) + Double(i) / 6).truncatingRemainder(dividingBy: 1)
                    let x = CGFloat(50 + sin(ph * 6.28 * 2 + Double(i) * 2) * 18 + (Double(i) - 2.5) * 6) * u
                    let y = CGFloat(100 - ph * 110) * u
                    let sc = CGFloat(0.35 + 0.25 * Double((i * 37) % 5) / 5)
                    let al = CGFloat(min(1, min(ph * 6, (1 - ph) * 3)))
                    drawImage(c, h, x, y, sc, sin(ph * 9 + Double(i)) * 15, al)
                }
            case "confetti":
                for i in 0..<26 {
                    let ph = ((t / 2) + (Double(i) * 0.6180339).truncatingRemainder(dividingBy: 1)).truncatingRemainder(dividingBy: 1)
                    let x = CGFloat(Double((i * 53) % 100) + sin(ph * 12 + Double(i)) * 5) * u
                    let y = CGFloat(ph * 120 - 10) * u
                    rotated(c, ph * 720 + Double(i * 40), x, y) {
                        fill(c, CGPath(rect: CGRect(x: x - 2.6 * u, y: y - 1.4 * u, width: 5.2 * u, height: 2.8 * u), transform: nil), conf[i % conf.count])
                    }
                }
            case "snow":
                let sf = img("v:snowflake", max(48, Sf / 3))
                for i in 0..<9 {
                    let ph = ((t / 3) + Double(i) / 9).truncatingRemainder(dividingBy: 1)
                    let x = CGFloat(Double((i * 41 + 12) % 90) + 5 + sin(ph * 8 + Double(i)) * 6) * u
                    let y = CGFloat(ph * 115 - 8) * u
                    drawImage(c, sf, x, y, 0.45 + 0.3 * CGFloat((i * 7) % 4) / 4, ph * 360 * (i % 2 == 0 ? 1 : -1), 1)
                }
            case "fire":
                for k in 0..<3 {
                    let w = CGFloat(k == 0 ? 36 : k == 1 ? 25 : 14) * u
                    let h = CGFloat(k == 0 ? 78 : k == 1 ? 56 : 32) * u
                    let fl = CGFloat(sin(t * Double(9 + k * 3) + Double(k)) * 3) * u
                    let tipx = 50 * u + CGFloat(sin(t * 7 + Double(k) * 2) * 6) * u * (1 - CGFloat(k) * 0.2)
                    let by = 94 * u, hh = h * (1 + CGFloat(sin(t * 11 + Double(k))) * 0.06)
                    let p = CGMutablePath()
                    p.move(to: CGPoint(x: 50 * u - w, y: by - h * 0.25))
                    p.addCurve(to: CGPoint(x: 50 * u + w, y: by - h * 0.25), control1: CGPoint(x: 50 * u - w, y: by + 4 * u), control2: CGPoint(x: 50 * u + w, y: by + 4 * u))
                    p.addCurve(to: CGPoint(x: tipx, y: by - hh), control1: CGPoint(x: 50 * u + w + fl, y: by - hh * 0.6), control2: CGPoint(x: tipx + 4 * u, y: by - hh * 0.7))
                    p.addCurve(to: CGPoint(x: 50 * u - w, y: by - h * 0.25), control1: CGPoint(x: tipx - 4 * u, y: by - hh * 0.7), control2: CGPoint(x: 50 * u - w - fl, y: by - hh * 0.6))
                    p.closeSubpath()
                    fill(c, p, k == 0 ? 0xFFFF5A1F : k == 1 ? 0xFFFFA928 : 0xFFFFE14D)
                    if k == 0 { stroke(c, p, 3 * u) }
                }
            case "eyes":
                let blink: CGFloat = t.truncatingRemainder(dividingBy: 3) > 2.8 ? 0.1 : 1
                let lx = CGFloat(sin(t * 1.7) * 5) * u, ly = CGFloat(cos(t * 1.3) * 3) * u
                for i in 0..<2 {
                    let cx = CGFloat(i == 0 ? 30 : 70) * u, cy = 50 * u
                    shape(c, oval(CGRect(x: cx - 17 * u, y: cy - 26 * u * blink, width: 34 * u, height: 52 * u * blink)), 0xFFFFFFFF, 3.2 * u)
                    if blink > 0.5 { fill(c, circle(cx + lx, cy + ly, 8 * u), 0xFF2B2438) }
                }
            case "equalizer":
                let cs: [UInt32] = [0xFFFF3B5C, 0xFFFFD43B, 0xFF2EC27E, 0xFF38BDF8, 0xFF7B4DFF]
                for i in 0..<5 {
                    let h = CGFloat(22 + 60 * abs(sin(t * (3.1 + Double(i) * 0.7) + Double(i) * 1.3))) * u
                    shape(c, rrect(CGRect(x: CGFloat(10 + i * 17) * u, y: 90 * u - h, width: 12 * u, height: h), 4 * u), cs[i], 2.6 * u)
                }
            case "wave":
                drawImage(c, img("e:👋", base), Sf / 2, Sf * 0.58, 1, sin(t * 9) * 22, 1)
            case "lol":
                drawImage(c, img("e:😂", base), Sf / 2, Sf / 2, CGFloat(1 + 0.07 * abs(sin(t * 8))), sin(t * 16) * 7, 1)
            case "sparkle":
                let xs: [CGFloat] = [50, 24, 76, 32, 70], ys: [CGFloat] = [46, 30, 34, 72, 70]
                for i in 0..<5 {
                    let ph = ((t / 1.6) + Double(i) * 0.21).truncatingRemainder(dividingBy: 1)
                    let sc = CGFloat(sin(ph * .pi))
                    let r = CGFloat(i == 0 ? 26 : 14) * u * sc
                    let sp = star(xs[i] * u, ys[i] * u, r, r * 0.28, 4, 0)
                    shape(c, sp, i % 2 == 0 ? 0xFFFFE14D : 0xFFFFFFFF, 2.2 * u * sc)
                }
            case "fireworks":
                for k in 0..<3 {
                    let ph = ((t / 1.8) + Double(k) / 3).truncatingRemainder(dividingBy: 1)
                    let cx = CGFloat(k == 0 ? 50 : k == 1 ? 24 : 76) * u, cy = CGFloat(k == 0 ? 36 : k == 1 ? 62 : 58) * u
                    let rr = CGFloat(ph * 26) * u
                    c.saveGState()
                    c.setAlpha(CGFloat(1 - ph))
                    for i in 0..<12 {
                        let a = Double(i) * .pi / 6
                        fill(c, circle(cx + CGFloat(cos(a)) * rr, cy + CGFloat(sin(a)) * rr + CGFloat(ph * ph * 6) * u, (3.2 - CGFloat(ph) * 1.6) * u),
                             conf[(i + k) % conf.count])
                    }
                    c.restoreGState()
                }
            case "typing":
                shape(c, rrect(CGRect(x: 8 * u, y: 30 * u, width: 84 * u, height: 40 * u), 20 * u), 0xFFFFFFFF, 3 * u)
                for i in 0..<3 {
                    let dy = CGFloat(max(0, sin(t * 6 - Double(i) * 0.9)) * -7) * u
                    fill(c, circle(CGFloat(30 + i * 20) * u, 50 * u + dy, 6 * u), 0xFF7B4DFF)
                }
            case "subscribe":
                drawImage(c, img("t:" + StickerStore.data.subscribeText + "|0", base), Sf / 2, Sf / 2, CGFloat(1 + 0.06 * sin(t * 6)), 0, 1)
                let cl = t.truncatingRemainder(dividingBy: 1.5) / 1.5
                drawImage(c, img("e:👆", max(48, Sf / 3)), CGFloat(62 + sin(cl * 6.28) * 4) * u, CGFloat(78 - abs(sin(cl * 6.28)) * 5) * u, 1, -10, 1)
            case "balloon":
                drawImage(c, img("v:balloon", base), Sf / 2 + CGFloat(sin(t * 1.4) * 3) * u, Sf / 2 + CGFloat(sin(t * 2.2) * 5) * u, 1, sin(t * 1.4) * 6, 1)
            case "sunspin":
                drawImage(c, img("v:sun", base), Sf / 2, Sf / 2, CGFloat(1 + 0.05 * sin(t * 4)), (t / 8).truncatingRemainder(dividingBy: 1) * 360, 1)
            case "clap":
                let sp = CGFloat(abs(sin(t * 7)))
                drawImage(c, img("e:👏", base), Sf / 2, Sf / 2, 1 + 0.12 * sp, sin(t * 7) * 8, 1)
                for i in 0..<3 {
                    rotated(c, Double(-40 + i * 40), Sf / 2, Sf / 2) {
                        let p = CGMutablePath()
                        p.move(to: CGPoint(x: Sf / 2, y: 4 * u)); p.addLine(to: CGPoint(x: Sf / 2, y: 12 * u))
                        stroke(c, p, 2.4 * u, color: ink.withAlphaComponent(sp))
                    }
                }
            default: // rocket
                let ph = t.truncatingRemainder(dividingBy: 2.4) / 2.4
                let y = CGFloat(80 - sin(ph * .pi) * 60) * u, x = CGFloat(20 + ph * 60) * u
                for i in 0..<6 {
                    let tp = ph - Double(i) * 0.03
                    if tp < 0 { continue }
                    let tx = CGFloat(20 + tp * 60) * u, ty = CGFloat(80 - sin(tp * .pi) * 60) * u
                    c.saveGState()
                    c.setAlpha(CGFloat(200 - i * 30) / 255)
                    fill(c, circle(tx - 4 * u, ty + 6 * u, CGFloat(6 - i) * u), i % 2 == 0 ? 0xFFFFA928 : 0xFFFF5A1F)
                    c.restoreGState()
                }
                drawImage(c, img("e:🚀", max(48, Sf / 2)), x, y, 1, cos(ph * .pi) * -35, 1)
            }
    }
}

/// Stickers for one render: drawn by the compositor in the export.
final class StickerTrack: Sendable {
    let stickers: [Sticker]

    init(_ stickers: [Sticker]) { self.stickers = stickers }

    /// All stickers visible at t, composited over `base`.
    func draw(over base: CIImage, at t: Double, canvas size: CGSize) -> CIImage {
        var out = base
        for s in stickers where t >= s.start && t < s.end {
            let tl = t - s.start
            let st = s.eval(tl)
            let a = StickerStore.anim(s.anim, tl)
            let scale = CGFloat(st.scale * a.scale)
            let w: CGFloat = max(8, size.width * scale)
            guard let cg = StickerStore.image(s.key, px: w, t: tl, waiting: true) else { continue }
            var img = CIImage(cgImage: cg)
            let k: CGFloat = w / CGFloat(cg.width)
            let h: CGFloat = CGFloat(cg.height) * k
            let cx: CGFloat = CGFloat(st.cx) * size.width + CGFloat(a.dx) * size.height
            let cy: CGFloat = size.height - (CGFloat(st.cy) * size.height + CGFloat(a.dy) * size.height)
            let angle = CGFloat(-(st.rot + a.rot) * Double.pi / 180)
            img = img.transformed(by: CGAffineTransform(scaleX: k, y: k)
                .concatenating(CGAffineTransform(translationX: -w / 2, y: -h / 2))
                .concatenating(CGAffineTransform(rotationAngle: angle))
                .concatenating(CGAffineTransform(translationX: cx, y: cy)))
            if st.alpha < 0.999 {
                img = img.applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: CGFloat(st.alpha))])
            }
            out = img.composited(over: out)
        }
        return out
    }
}
