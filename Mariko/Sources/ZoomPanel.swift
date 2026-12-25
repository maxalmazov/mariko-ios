import SwiftUI

/// Zoom of the part on the video while the zoom tool is open: pinch to get closer, drag to choose the place.
/// One gesture sets one point at the playhead.
struct ZoomHandles: View {
    @ObservedObject var ed: Editor
    @ObservedObject private var clock: Clock
    let size: CGSize
    /// The part before the gesture and the window it started from.
    @State private var original: Clip?
    @State private var start: ZoomWindow?
    @State private var pinch: (by: Double, around: CGPoint)?
    @State private var drag: CGSize = .zero
    @GestureState private var touching = false

    init(ed: Editor, size: CGSize) {
        _ed = ObservedObject(wrappedValue: ed)
        _clock = ObservedObject(wrappedValue: ed.clock)
        self.size = size
    }

    var body: some View {
        if let i = ed.selectedClipIndex, !ed.project.clips[i].isPhoto {
            let clip = ed.project.clips[i]
            let picture = PicturePlacement(of: clip, canvas: size)
            let zoom = clip.zoomWindow(at: clock.t - ed.offset(of: i)).zoom
            ZStack(alignment: .topLeading) {
                Color.white.opacity(0.001)
                    .contentShape(Rectangle())
                    .gesture(dragGesture(picture).simultaneously(with: pinchGesture(picture)).updating($touching) { _, state, _ in state = true })
                Rectangle()
                    .stroke(Theme.accent, lineWidth: 3)
                    .frame(width: min(size.width, picture.size.width), height: min(size.height, picture.size.height))
                    .position(x: size.width / 2, y: size.height / 2)
                    .allowsHitTesting(false)
                Badge(text: ZoomControls.label(zoom))
                    .padding(10)
                    .allowsHitTesting(false)
            }
            .frame(width: size.width, height: size.height)
            .onChange(of: touching) { _, now in if !now { commit() } }
            .accessibilityElement()
            .accessibilityLabel(localized("Zoom the picture"))
            .accessibilityValue(ZoomControls.label(zoom))
            .accessibilityHint(localized("Pinch to zoom, drag to choose the place. The slider below sets the zoom too."))
            .accessibilityIdentifier("zoom.surface")
        }
    }

    private func dragGesture(_ picture: PicturePlacement) -> some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .global)
            .onChanged { v in
                // While two fingers pinch, the picture stays under them.
                guard pinch == nil else { return }
                drag = CGSize(width: v.translation.width / max(1, picture.size.width), height: v.translation.height / max(1, picture.size.height))
                show()
            }
    }

    private func pinchGesture(_ picture: PicturePlacement) -> some Gesture {
        MagnifyGesture()
            .onChanged { v in
                let at = v.startLocation
                let anchor = CGPoint(x: (at.x - picture.center.x) / max(1, picture.size.width) + 0.5,
                                     y: (at.y - picture.center.y) / max(1, picture.size.height) + 0.5)
                pinch = (Double(v.magnification), anchor)
                show()
            }
    }

    /// Shows the gesture so far on the real picture: the preview draws it the way the export does.
    private func show() {
        guard let i = ed.selectedClipIndex else { return }
        let local = ed.pos - ed.offset(of: i)
        if original == nil {
            ed.pause()
            original = ed.project.clips[i]
            start = ed.project.clips[i].zoomWindow(at: local)
        }
        guard var clip = original, let start, clip.id == ed.project.clips[i].id else { return }
        var window = start.dragged(by: drag)
        if let pinch { window = window.pinched(by: pinch.by, around: pinch.around) }
        if !window.matches(start) { clip.setZoom(window, at: local) }
        ed.showZoom(of: clip, at: i)
    }

    private func commit() {
        if let original { ed.finishZoom(from: original) }
        original = nil
        start = nil
        pinch = nil
        drag = .zero
    }
}

extension Editor {
    /// Shows a part with a zoom that is still being changed; `finishZoom` makes it one Undo step.
    func showZoom(of clip: Clip, at index: Int) {
        guard project.clips.indices.contains(index), project.clips[index].id == clip.id, project.clips[index] != clip else { return }
        project.clips[index] = clip
        clipsChanged()
    }

    /// Ends a continuous zoom change that started with `original`. Nothing is recorded when it changed nothing.
    func finishZoom(from original: Clip) {
        guard let i = project.clips.firstIndex(where: { $0.id == original.id }) else { return }
        let changed = project.clips[i].zoomKeys
        guard changed != original.zoomKeys else { return }
        project.clips[i].zoomKeys = original.zoomKeys
        pushUndo()
        project.clips[i].zoomKeys = changed
        clipsChanged()
    }

    /// Goes to a zoom point of the part under the playhead.
    func seekToZoomKey(at local: Double) {
        guard let i = selectedClipIndex else { return }
        // Just inside the part: its very end already belongs to the next one.
        seek(to: offset(of: i) + min(local + 0.001, max(0, project.clips[i].duration - 0.01)))
    }
}

/// The bar of the zoom tool: the zoom at the playhead, its points, and auto zoom by pages. The picture is zoomed with fingers
/// on the video (`ZoomHandles`), and the points stand on the line of time, where they can be tapped and dragged.
struct ZoomControls: View {
    @ObservedObject var ed: Editor
    @ObservedObject private var clock: Clock
    @State private var settings = AutoZoom.Settings()
    @State private var scope = Editor.AutoZoomScope.part

    init(ed: Editor) {
        _ed = ObservedObject(wrappedValue: ed)
        _clock = ObservedObject(wrappedValue: ed.clock)
    }

    static var pages: [String] { [localized("Zoom the picture"), localized("Points"), localized("Auto zoom")] }

    static func label(_ zoom: Double) -> String { TimeFmt.decimal(zoom, places: 2) + "×" }

    var body: some View {
        if let i = ed.selectedClipIndex, !ed.project.clips[i].isPhoto {
            let clip = ed.project.clips[i], local = clock.t - ed.offset(of: i)
            switch ed.pages.zoom {
            case 0: zoom(clip, local: local)
            case 1: points(clip, local: local)
            default: autoZoom
            }
        } else {
            MText(localized("Put the playhead on a video part: a photo has its own motion."), size: TextSize.secondary, color: Theme.text2)
            if ed.pages.zoom == 2 { autoZoom }
        }
    }

    @ViewBuilder private func zoom(_ clip: Clip, local: Double) -> some View {
        let window = clip.zoomWindow(at: local)
        CompactSlider(title: localized("Zoom at the playhead"), range: ZoomKey.range, step: 0.05, value: window.zoom, format: Self.label) { zoom in
            guard abs(zoom - window.zoom) > 0.001 else { return }
            ed.updateClip { $0.setZoom(ZoomWindow(zoom: zoom, cx: window.cx, cy: window.cy), at: local) }
        }
        ChipRow {
            if let current = clip.zoomKeyIndex(near: local) {
                Chip(label: localized("Remove point")) { ed.updateClip { $0.removeZoomKey(at: current) } }
            } else {
                Chip(label: localized("Point here")) { ed.updateClip { $0.setZoom(window, at: local) } }.disabled(clip.zoomKeys.isEmpty)
            }
        }
    }

    @ViewBuilder private func points(_ clip: Clip, local: Double) -> some View {
        let shown = clip.visibleZoomKeys, current = clip.zoomKeyIndex(near: local)
        if shown.isEmpty {
            MText(clip.zoomKeys.isEmpty ? localized("No points yet. One point zooms the whole part; add another one to change the zoom over time.")
                  : localized("The zoom here still follows the points that stayed in the cut-off video."), size: TextSize.secondary, color: Theme.text2)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            ChipRow {
                ForEach(shown.indices, id: \.self) { n in
                    let point = shown[n]
                    Chip(label: TimeFmt.tenths(point.local) + " · " + Self.label(point.key.zoom), selected: point.index == current) {
                        ed.pause()
                        ed.seekToZoomKey(at: point.local)
                    }
                }
            }
        }
        ChipRow {
            if let current, let point = shown.first(where: { $0.index == current }) {
                Chip(label: localized("−0.1 s")) { move(current, to: point.local - 0.1) }.accessibilityLabel(localized("Move the point earlier"))
                Chip(label: localized("+0.1 s")) { move(current, to: point.local + 0.1) }.accessibilityLabel(localized("Move the point later"))
                Chip(label: localized("Change at once"), selected: point.key.travel == 0) {
                    ed.updateClip { $0.setZoomKeyInstant(point.key.travel != 0, at: current) }
                }
                .accessibilityHint(localized("Without moving from the previous point"))
            }
            if !clip.zoomKeys.isEmpty {
                Chip(label: localized("Remove all points"), danger: true) { ed.updateClip { $0.zoomKeys = [] } }
            }
        }
    }

    private func move(_ index: Int, to local: Double) {
        ed.pause()
        ed.updateClip { $0.moveZoomKey(at: index, to: local) }
        if let i = ed.selectedClipIndex, let point = ed.project.clips[i].visibleZoomKeys.first(where: { $0.index == index }) {
            ed.seekToZoomKey(at: point.local)
        }
    }

    @ViewBuilder private var autoZoom: some View {
        MText(localized("Shows some phrases closer and others at normal size, by the subtitles and the pauses. Looks at the face if there is one."),
              size: TextSize.secondary, color: Theme.text2)
            .fixedSize(horizontal: false, vertical: true)
        if ed.hasSubtitles(for: scope) {
            PrimaryButton(label: localized("Auto zoom"), fullWidth: true) { ed.autoZoom(settings, scope: scope) }
            MText(localized("Points set by you stay; earlier automatic ones are replaced."), size: TextSize.secondary, color: Theme.text2)
        } else {
            MText(localized("Auto zoom needs subtitles: they tell where the phrases are."), size: TextSize.secondary, color: Theme.text2)
            PrimaryButton(label: localized("Create subtitles from speech"), fullWidth: true) {
                ed.closeFocus(.keep)
                ed.recognize(replaceAll: ed.cueCount == 0)
            }
        }
        choice(localized("Strength"), AutoZoom.Settings.strengths.map { (Self.label($0), $0) }, \.strength)
        choice(localized("Movement"), [(localized("Smooth"), true), (localized("At once"), false)], \.isSmooth)
        choice(localized("How often"), Array(zip([localized("Often"), localized("Normally"), localized("Rarely")], AutoZoom.Settings.spacings)), \.spacing)
        ChipRow {
            Chip(label: localized("This part"), selected: scope == .part) { scope = .part }
            Chip(label: localized("Whole video"), selected: scope == .video) { scope = .video }
        }
    }

    private func choice<Value: Equatable>(_ title: String, _ options: [(String, Value)], _ key: WritableKeyPath<AutoZoom.Settings, Value>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            MText(title, size: TextSize.secondary, color: Theme.text2)
            ChipRow {
                ForEach(options.indices, id: \.self) { k in
                    Chip(label: options[k].0, selected: settings[keyPath: key] == options[k].1) {
                        settings[keyPath: key] = options[k].1
                    }
                    .accessibilityLabel(title + ": " + options[k].0)
                }
            }
        }
    }
}
