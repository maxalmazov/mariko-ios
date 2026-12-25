import SwiftUI

/// Something that lies over the video and can be moved with a finger.
enum LayerRef: Equatable, Hashable {
    case subtitle
    case title(UUID)
    case sticker(UUID)
    case window(Int)
}

/// Fingers that act on an object without lying on it. The views of the objects do the same with them as with their own
/// gestures, so an object behaves alike on the main screen and in "Arrange".
struct LayerTouch {
    enum Phase {
        /// How far the finger is from where it started, in points of the picture.
        case move(CGSize)
        case pinch(magnification: Double?, degrees: Double?)
        case end
    }

    let layer: LayerRef
    let phase: Phase
}

/// Where an object is on the picture, for finding the one under a finger.
struct PlacedLayer {
    let layer: LayerRef
    /// In points from the corner of the picture.
    let center: CGPoint
    let size: CGSize
    let rotation: Double

    /// - Parameter slop: small objects can be touched beside them: the area is at least this large.
    func contains(_ p: CGPoint, slop: CGFloat = 48) -> Bool {
        let a = -rotation * Double.pi / 180, dx = Double(p.x - center.x), dy = Double(p.y - center.y)
        let x = dx * cos(a) - dy * sin(a), y = dx * sin(a) + dy * cos(a)
        return abs(x) <= Double(max(size.width, slop)) / 2 && abs(y) <= Double(max(size.height, slop)) / 2
    }
}

extension Editor {
    /// The object the open panel is about, if it is seen now.
    var arrangedAtStart: LayerRef? {
        switch openPanelLayer {
        case .title(let id): return project.titles.contains { $0.id == id && $0.isVisible(at: pos) } ? .title(id) : nil
        case .sticker(let id): return project.stickers.contains { $0.id == id && pos >= $0.start && pos < $0.end } ? .sticker(id) : nil
        case .window(let i): return overlayAtPlayhead == i ? .window(i) : nil
        case .subtitle: return shownSubtitle == nil ? nil : .subtitle
        case nil: return nil
        }
    }

    private var openPanelLayer: LayerRef? {
        switch panel {
        case .titles: return selectedTitle.map { .title($0) }
        case .stickers: return selectedSticker.map { .sticker($0) }
        case .overlay: return selectedOverlay.map { .window($0) }
        case .captions, .style: return .subtitle
        default: return nil
        }
    }

    /// The subtitle under the playhead as the preview draws it; nil when subtitles are off.
    var shownSubtitle: (text: String, active: Int, marks: [WordMark])? {
        guard project.burn || project.subtitleTrack, let r = activeCue else { return nil }
        let q = cue(r)
        let active = style.hlMode > 0 ? q.activeWordIndex(at: pos - ownerOffset(r.owner)) : -1
        return (q.text, active, q.marks)
    }

    /// Objects at the playhead, from the lowest to the highest.
    /// - Parameters:
    ///   - size: the picture in points; `scale`: pixels in a point.
    func placedLayers(on size: CGSize, scale: CGFloat) -> [PlacedLayer] {
        let canvas = CGSize(width: size.width * scale, height: size.height * scale)
        var out: [PlacedLayer] = []
        for (i, o) in project.overlays.enumerated() where pos >= o.start && pos < o.end {
            let p = PicturePlacement(of: o, at: pos - o.start, canvas: size)
            out.append(PlacedLayer(layer: .window(i), center: p.center, size: p.size, rotation: p.rotation))
        }
        for s in project.stickers where pos >= s.start && pos < s.end {
            let st = s.eval(pos - s.start), w = max(8, size.width * CGFloat(st.scale))
            guard let image = StickerStore.image(s.key, px: w * 2, t: pos - s.start) else { continue }
            out.append(PlacedLayer(layer: .sticker(s.id), center: CGPoint(x: CGFloat(st.cx) * size.width, y: CGFloat(st.cy) * size.height),
                                   size: CGSize(width: w, height: w * CGFloat(image.height) / CGFloat(max(1, image.width))), rotation: st.rot))
        }
        for t in project.titles where t.isVisible(at: pos) {
            guard let r = TitleImages.render(t, canvas: canvas) else { continue }
            let look = TitleAnimation.look(t, at: pos - t.start)
            out.append(PlacedLayer(layer: .title(t.id), center: CGPoint(x: r.center.x / scale, y: r.center.y / scale + CGFloat(look.dy) * size.height),
                                   size: CGSize(width: r.size.width / scale, height: r.size.height / scale), rotation: r.rotation))
        }
        if let s = shownSubtitle, let r = SubtitleImageCache.shared.render(s.text, style: style, canvas: canvas, active: s.active, marks: s.marks) {
            out.append(PlacedLayer(layer: .subtitle, center: CGPoint(x: r.center.x / scale, y: r.center.y / scale),
                                   size: CGSize(width: r.size.width / scale, height: r.size.height / scale), rotation: r.rotation))
        }
        return out
    }

    /// Chooses an object in "Arrange"; the panel under it will show the same one.
    func arrange(_ layer: LayerRef?) {
        arranged = layer
        switch layer {
        case .title(let id): selectedTitle = id
        case .sticker(let id):
            selectedSticker = id
            stickerTab = 0
        case .window(let i): selectedOverlay = i
        case .subtitle, nil: break
        }
    }

    /// What the bar of "Arrange" says about the chosen object.
    var arrangedName: String? {
        switch arranged {
        case .subtitle: return localized("Subtitle") + (shownSubtitle.map { ": " + $0.text } ?? "")
        case .title(let id): return project.titles.first { $0.id == id }.map { localized("Text") + ": " + $0.text }
        case .sticker(let id): return project.stickers.first { $0.id == id }.map { StickerStore.kind($0.key) }
        case .window(let i): return project.overlays.indices.contains(i) ? localized("Window %d", i + 1) : nil
        case nil: return nil
        }
    }
}

/// The fingers of "Arrange": a tap chooses, a drag moves the object under the finger or the chosen one from any place, two
/// fingers resize and turn the chosen one, or enlarge the view when nothing is chosen.
struct ArrangeSurface: View {
    @ObservedObject var ed: Editor
    let picture: CGSize
    @Environment(\.displayScale) private var scale
    @State private var moved: LayerRef?

    var body: some View {
        TouchSurface(zoom: $ed.viewZoom, picture: picture, zoomsView: { ed.arranged == nil }, onTap: { p in
            ed.arrange(layer(at: p))
        }, onDrag: { touch in
            if moved == nil {
                if let hit = layer(at: touch.start) { ed.arrange(hit) }
                moved = ed.arranged
            }
            guard let moved else { return }
            let k = CGFloat(ed.viewZoom.scale)
            ed.layerTouches.send(LayerTouch(layer: moved, phase: .move(CGSize(width: touch.translation.width / k, height: touch.translation.height / k))))
        }, onPinch: { magnification, degrees in
            guard let layer = ed.arranged else { return }
            moved = layer
            ed.layerTouches.send(LayerTouch(layer: layer, phase: .pinch(magnification: magnification, degrees: degrees)))
        }, onEnd: { _ in
            if let moved { ed.layerTouches.send(LayerTouch(layer: moved, phase: .end)) }
            moved = nil
        })
        .accessibilityElement()
        .accessibilityLabel(localized("Arrange"))
        .accessibilityValue(ed.arrangedName ?? localized("Nothing is chosen"))
        .accessibilityHint(localized("Tap an object to choose it, drag to move it, use two fingers to resize and turn."))
        .accessibilityIdentifier("arrange.surface")
        // With VoiceOver there is no finger on the picture: the actions go through the objects.
        .accessibilityAction(named: Text(verbatim: localized("Next object"))) { chooseNext() }
    }

    /// The highest object under a point measured from the middle of the area. The chosen one is preferred: a small object
    /// under a large one stays in the hand.
    private func layer(at point: CGPoint) -> LayerRef? {
        let place = ed.viewZoom.place(of: point, picture: picture)
        let p = CGPoint(x: place.x * picture.width, y: place.y * picture.height)
        let slop = 48 / CGFloat(ed.viewZoom.scale)
        let hits = ed.placedLayers(on: picture, scale: scale).filter { $0.contains(p, slop: slop) }
        if let chosen = ed.arranged, hits.contains(where: { $0.layer == chosen }) { return chosen }
        return hits.last?.layer
    }

    private func chooseNext() {
        let all = ed.placedLayers(on: picture, scale: scale).map(\.layer)
        guard !all.isEmpty else { return }
        let i = ed.arranged.flatMap { all.firstIndex(of: $0) }.map { ($0 + 1) % all.count } ?? 0
        ed.arrange(all[i])
        UIAccessibility.post(notification: .announcement, argument: ed.arrangedName ?? "")
    }
}
