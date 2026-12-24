import CoreGraphics
import Foundation

/// A zoom point of a video part: how close the picture is at this moment, and around which place.
///
/// Like `VolumeKey` of a part, the time is in seconds of the source file, so cutting, trimming, moving and
/// speed changes need no recalculation.
struct ZoomKey: Codable, Equatable, Sendable {
    /// Source time, seconds.
    var t: Double
    /// 1 (the whole picture) ... 2.
    var zoom: Double
    /// Middle of the visible place, fractions of the picture after crop, stabilization and reframe.
    var cx: Double
    var cy: Double
    /// How long the movement to this point takes, source seconds before it. nil: all the way from the previous
    /// point; 0: the picture changes at once.
    var travel: Double?
    /// Set by auto zoom, not by hand: another run may replace it.
    var isAutomatic = false

    static let range = 1.0...2.0

    init(t: Double, zoom: Double, cx: Double = 0.5, cy: Double = 0.5, travel: Double? = nil, isAutomatic: Bool = false) {
        self.t = t
        self.zoom = zoom
        self.cx = cx
        self.cy = cy
        self.travel = travel
        self.isAutomatic = isAutomatic
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        t = try c.decode(Double.self, forKey: .t)
        zoom = try c.decodeIfPresent(Double.self, forKey: .zoom) ?? 1
        cx = try c.decodeIfPresent(Double.self, forKey: .cx) ?? 0.5
        cy = try c.decodeIfPresent(Double.self, forKey: .cy) ?? 0.5
        travel = try c.decodeIfPresent(Double.self, forKey: .travel)
        isAutomatic = try c.decodeIfPresent(Bool.self, forKey: .isAutomatic) ?? false
    }

    var isCloser: Bool { zoom > 1.02 }
    var window: ZoomWindow { ZoomWindow(zoom: zoom, cx: cx, cy: cy) }
}

/// The place shown while zoomed in, in fractions of the picture. It never reaches outside the picture.
struct ZoomWindow: Equatable, Sendable {
    /// Left and top edges, and the size: the same share of the width and the height.
    let x: Double
    let y: Double
    let size: Double

    static let whole = ZoomWindow(zoom: 1, cx: 0.5, cy: 0.5)

    init(zoom: Double, cx: Double, cy: Double) {
        self.init(x: cx - 0.5 / Self.clamped(zoom), y: cy - 0.5 / Self.clamped(zoom), size: 1 / Self.clamped(zoom))
    }

    private init(x: Double, y: Double, size: Double) {
        self.size = size
        self.x = min(max(0, x), 1 - size)
        self.y = min(max(0, y), 1 - size)
    }

    private static func clamped(_ zoom: Double) -> Double { min(ZoomKey.range.upperBound, max(ZoomKey.range.lowerBound, zoom)) }

    var zoom: Double { 1 / size }
    var cx: Double { x + size / 2 }
    var cy: Double { y + size / 2 }

    /// The same place for the eye.
    func matches(_ other: ZoomWindow) -> Bool {
        abs(x - other.x) < 1e-6 && abs(y - other.y) < 1e-6 && abs(size - other.size) < 1e-6
    }

    /// Between two windows. The edges move, so everything in between is inside the picture too.
    func moved(to other: ZoomWindow, share: Double) -> ZoomWindow {
        ZoomWindow(x: x + (other.x - x) * share, y: y + (other.y - y) * share, size: size + (other.size - size) * share)
    }

    /// Dragged by a finger: the picture follows it. `translation` is in fractions of the shown picture.
    func dragged(by translation: CGSize) -> ZoomWindow {
        ZoomWindow(x: x - Double(translation.width) * size, y: y - Double(translation.height) * size, size: size)
    }

    /// Pinched: what is under the fingers (`anchor`, fractions of the shown picture) stays under them.
    func pinched(by magnification: Double, around anchor: CGPoint) -> ZoomWindow {
        var zoom = Self.clamped(self.zoom * max(0.01, magnification))
        // Close to the whole picture it snaps to it.
        if zoom < 1.03 { zoom = 1 }
        let new = 1 / zoom
        return ZoomWindow(x: x + Double(anchor.x) * (size - new), y: y + Double(anchor.y) * (size - new), size: new)
    }
}

/// The zoom of a part over time.
enum ZoomPath {
    /// The window at source time `t`: eased between points, held before the first and after the last.
    static func window(of keys: [ZoomKey], at t: Double) -> ZoomWindow {
        guard let first = keys.first, let last = keys.last else { return .whole }
        if t <= first.t { return first.window }
        if t >= last.t { return last.window }
        var lo = 0, hi = keys.count - 1
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if keys[mid].t <= t { lo = mid } else { hi = mid }
        }
        let a = keys[lo], b = keys[hi]
        let start = b.travel.map { max(a.t, b.t - max(0, $0)) } ?? a.t
        guard t > start, b.t > start else { return a.window }
        let f = (t - start) / (b.t - start)
        return a.window.moved(to: b.window, share: f * f * (3 - 2 * f))
    }
}

extension Clip {
    /// A new zoom point closer than this to another one replaces it, timeline seconds.
    static let zoomKeyDistance = 0.1

    /// The window at `local` timeline seconds of the part.
    func zoomWindow(at local: Double) -> ZoomWindow { ZoomPath.window(of: zoomKeys, at: timeMap.source(local: local)) }

    /// Points inside the part with their timeline seconds from its start and their place in `zoomKeys`.
    var visibleZoomKeys: [(index: Int, local: Double, key: ZoomKey)] {
        let map = timeMap
        return zoomKeys.enumerated().filter { $0.element.t >= srcStart - 0.001 && $0.element.t <= srcStart + srcSpan + 0.001 }
            .map { (index: $0.offset, local: map.local(sourceOffset: $0.element.t - srcStart), key: $0.element) }
    }

    /// The nearest visible point within `distance` timeline seconds.
    func zoomKeyIndex(near local: Double, within distance: Double = Clip.zoomKeyDistance) -> Int? {
        visibleZoomKeys.filter { abs($0.local - local) <= distance }.min { abs($0.local - local) < abs($1.local - local) }?.index
    }

    /// Sets the zoom at `local` seconds. A point already there keeps its time and its way of moving; it then
    /// belongs to the user.
    mutating func setZoom(_ window: ZoomWindow, at local: Double) {
        if let i = zoomKeyIndex(near: local) {
            guard !zoomKeys[i].window.matches(window) else { return }
            zoomKeys[i] = ZoomKey(t: zoomKeys[i].t, zoom: window.zoom, cx: window.cx, cy: window.cy, travel: zoomKeys[i].travel)
            return
        }
        // Nothing zoomed and nothing to zoom: no point.
        guard !window.matches(zoomWindow(at: local)) || !zoomKeys.isEmpty else { return }
        zoomKeys.append(ZoomKey(t: timeMap.source(local: local), zoom: window.zoom, cx: window.cx, cy: window.cy))
        zoomKeys.sort { $0.t < $1.t }
    }

    /// Removes a point; without visible points the hidden ones go too, or they would go on zooming unseen.
    mutating func removeZoomKey(at index: Int) {
        guard zoomKeys.indices.contains(index) else { return }
        zoomKeys.remove(at: index)
        if visibleZoomKeys.isEmpty { zoomKeys.removeAll() }
    }

    /// Moves a point to `local` seconds, not past its neighbors or the ends of the part.
    mutating func moveZoomKey(at index: Int, to local: Double) {
        guard zoomKeys.indices.contains(index) else { return }
        let map = timeMap, gap = Clip.zoomKeyDistance
        let shown = visibleZoomKeys
        guard let n = shown.firstIndex(where: { $0.index == index }) else { return }
        let low = n > 0 ? shown[n - 1].local + gap : 0
        let high = n + 1 < shown.count ? shown[n + 1].local - gap : duration
        guard low <= high else { return }
        let time = map.source(local: min(high, max(low, local)))
        guard abs(time - zoomKeys[index].t) > 1e-6 else { return }
        zoomKeys[index].t = time
        zoomKeys[index].isAutomatic = false
    }

    /// Whether the picture jumps to the point instead of moving to it.
    mutating func setZoomKeyInstant(_ instant: Bool, at index: Int) {
        guard zoomKeys.indices.contains(index), (zoomKeys[index].travel == 0) != instant else { return }
        zoomKeys[index].travel = instant ? 0 : nil
        zoomKeys[index].isAutomatic = false
    }
}
