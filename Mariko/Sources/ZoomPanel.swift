import SwiftUI

/// Zoom of the part on the video while the zoom window is open: pinch to get closer, drag to choose the place.
/// It covers the whole preview, so the fingers cannot move titles, stickers or windows. One gesture sets one
/// point at the playhead and is one Undo step.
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
                Text(verbatim: ZoomSheet.label(zoom))
                    .font(AppFont.semibold(13))
                    .foregroundStyle(Theme.onAccent)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(Theme.accent))
                    .padding(10)
                    .allowsHitTesting(false)
            }
            .frame(width: size.width, height: size.height)
            .onChange(of: touching) { _, now in if !now { commit() } }
            .accessibilityElement()
            .accessibilityLabel(localized("Zoom the picture"))
            .accessibilityValue(ZoomSheet.label(zoom))
            .accessibilityHint(localized("Pinch to zoom, drag to choose the place. The slider below sets the zoom too."))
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

/// Zoom points of the part under the playhead, and auto zoom. While it is open, the picture is zoomed with
/// fingers on the video and the points can be dragged on the timeline.
struct ZoomSheet: View {
    @ObservedObject var ed: Editor
    @ObservedObject private var clock: Clock
    @Environment(\.dismiss) private var dismiss
    @State private var settings = AutoZoom.Settings()
    @State private var scope = Editor.AutoZoomScope.part
    /// The slider while it is being moved.
    @State private var moving: Double?

    init(ed: Editor) {
        _ed = ObservedObject(wrappedValue: ed)
        _clock = ObservedObject(wrappedValue: ed.clock)
    }

    static func label(_ zoom: Double) -> String {
        String(format: "%.2f×", zoom).replacingOccurrences(of: ".", with: ",")
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    MText(localized("Zoom the picture"), size: 18, bold: true)
                    Spacer()
                    IconButton(icon: "ic_close", label: localized("Close")) { dismiss() }
                }
                if let i = ed.selectedClipIndex, !ed.project.clips[i].isPhoto {
                    points(ed.project.clips[i], local: clock.t - ed.offset(of: i))
                } else {
                    MText(localized("Put the playhead on a video part: a photo has its own motion."), size: 13, color: Theme.text2)
                }
                autoZoom
            }
            .padding(18)
        }
        .background(Theme.bg.ignoresSafeArea())
        .preferredColorScheme(.dark)
        // Low enough to leave the video and the timeline free for fingers.
        .presentationDetents([.height(300), .medium, .large])
        .presentationBackgroundInteraction(.enabled(upThrough: .medium))
        .onAppear { ed.isEditingZoom = true }
        .onDisappear { ed.isEditingZoom = false }
    }

    @ViewBuilder private func points(_ clip: Clip, local: Double) -> some View {
        let shown = clip.visibleZoomKeys
        let current = clip.zoomKeyIndex(near: local)
        let window = clip.zoomWindow(at: local)
        MText(localized("Pinch the video to zoom and drag it to choose the place: a point is set at the playhead. The picture moves smoothly between points."),
              size: 12, color: Theme.text2)
            .fixedSize(horizontal: false, vertical: true)
        SliderRow(title: localized("Zoom at the playhead"), range: ZoomKey.range, step: 0.05,
                  value: Binding(get: { moving ?? window.zoom }, set: { moving = $0 }), format: Self.label) {
            guard let zoom = moving else { return }
            moving = nil
            guard abs(zoom - window.zoom) > 0.001 else { return }
            ed.updateClip { $0.setZoom(ZoomWindow(zoom: zoom, cx: window.cx, cy: window.cy), at: local) }
        }
        if shown.isEmpty {
            if clip.zoomKeys.isEmpty {
                MText(localized("No points yet. One point zooms the whole part; add another one to change the zoom over time."), size: 12, color: Theme.text2)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                MText(localized("The zoom here still follows the points that stayed in the cut-off video."), size: 12, color: Theme.text2)
            }
        } else {
            MText(localized("Points: %d. Tap one to go to it; drag it on the timeline to move it.", shown.count), size: 12, color: Theme.text2)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(shown.indices, id: \.self) { n in
                        let point = shown[n]
                        Chip(label: TimeFmt.tenths(point.local) + " · " + Self.label(point.key.zoom), selected: point.index == current, size: 13, height: 36) {
                            ed.pause()
                            ed.seekToZoomKey(at: point.local)
                        }
                    }
                }
            }
        }
        HStack(spacing: 8) {
            if current == nil {
                ActionChip(icon: "ic_add", label: localized("Point here")) { ed.updateClip { $0.setZoom(window, at: local) } }
                    .disabled(clip.zoomKeys.isEmpty)
            }
            if !clip.zoomKeys.isEmpty {
                ActionChip(icon: "ic_delete", label: localized("Remove all points"), danger: true) { ed.updateClip { $0.zoomKeys = [] } }
            }
        }
        if let current, let point = shown.first(where: { $0.index == current }) {
            HStack(spacing: 8) {
                Chip(label: localized("−0.1 s"), size: 14, height: Metrics.touch) { move(current, to: point.local - 0.1) }
                    .accessibilityLabel(localized("Move the point earlier"))
                Chip(label: localized("+0.1 s"), size: 14, height: Metrics.touch) { move(current, to: point.local + 0.1) }
                    .accessibilityLabel(localized("Move the point later"))
                ActionChip(icon: "ic_close", label: localized("Remove point"), danger: true) { ed.updateClip { $0.removeZoomKey(at: current) } }
            }
            SwitchRow(title: localized("Change at once"), subtitle: localized("Without moving from the previous point"),
                      isOn: Binding(get: { point.key.travel == 0 }, set: { v in ed.updateClip { $0.setZoomKeyInstant(v, at: current) } }))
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
        SectionLabel(text: localized("Auto zoom")).accessibilityAddTraits(.isHeader)
        MText(localized("Shows some phrases closer and others at normal size, by the subtitles and the pauses. Looks at the face if there is one."),
              size: 12, color: Theme.text2)
            .fixedSize(horizontal: false, vertical: true)
        choice(localized("Strength"), AutoZoom.Settings.strengths.map { (ZoomSheet.label($0), $0) }, \.strength)
        choice(localized("Movement"), [(localized("Smooth"), true), (localized("At once"), false)], \.isSmooth)
        choice(localized("How often"), Array(zip([localized("Often"), localized("Normally"), localized("Rarely")], AutoZoom.Settings.spacings)), \.spacing)
        HStack(spacing: 6) {
            Chip(label: localized("This part"), selected: scope == .part, size: 14, height: Metrics.touch) { scope = .part }
            Chip(label: localized("Whole video"), selected: scope == .video, size: 14, height: Metrics.touch) { scope = .video }
        }
        if ed.hasSubtitles(for: scope) {
            PrimaryButton(label: localized("Auto zoom"), fullWidth: true) { ed.autoZoom(settings, scope: scope) }
            MText(localized("Points set by you stay; earlier automatic ones are replaced."), size: 12, color: Theme.text2)
        } else {
            MText(localized("Auto zoom needs subtitles: they tell where the phrases are."), size: 13, color: Theme.text2)
            PrimaryButton(label: localized("Create subtitles from speech"), fullWidth: true) {
                dismiss()
                // After the window is gone: recognition may ask to download the model.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { ed.recognize(replaceAll: ed.cueCount == 0) }
            }
        }
    }

    private func choice<Value: Equatable>(_ title: String, _ options: [(String, Value)], _ key: WritableKeyPath<AutoZoom.Settings, Value>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            MText(title, size: 13, color: Theme.text2)
            HStack(spacing: 6) {
                ForEach(options.indices, id: \.self) { k in
                    Chip(label: options[k].0, selected: settings[keyPath: key] == options[k].1, size: 14, height: Metrics.touch) {
                        settings[keyPath: key] = options[k].1
                    }
                    .accessibilityLabel(title + ": " + options[k].0)
                }
            }
        }
    }
}
