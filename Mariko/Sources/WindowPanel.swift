import SwiftUI

// A video or a photo over the main video: its actions and the controls of its tools.

struct WindowPanel: View {
    @ObservedObject var ed: Editor
    let index: Int

    var body: some View {
        if let o = ed.project.overlays[safe: index] {
            VStack(alignment: .leading, spacing: 8) {
                SelectedLine(text: localized("%@ · from %@ to %@", ed.windowName(index), TimeFmt.precise(o.start), TimeFmt.precise(o.end)))
                ObjectActions(kind: o.isPhoto ? .windowPhoto : .window) { tile($0, o) }
                MText(localized("Drag the window on the video with a finger; pinch to resize, turn with two fingers."), size: TextSize.secondary, color: Theme.text2)
            }
        }
    }

    private func tile(_ action: ObjectAction, _ o: OverlayItem) -> ContextAction {
        let i = index
        switch action {
        case .split: return action.tile { ed.splitOverlay(i) }
        case .start: return action.tile { ed.updateOverlay(i) { $0.start = min(ed.pos, max(0, ed.total - 0.2)) } }
        case .duplicate: return action.tile { ed.duplicateOverlay(i) }
        case .look: return action.tile { ed.open(.windowLook(i)) }
        case .chroma: return action.tile(isOn: o.chroma.on) { ed.open(.chroma(i)) }
        case .motion: return action.tile(isOn: !o.keys.isEmpty) { ed.open(.windowMotion(i)) }
        case .delete: return action.tile { ed.deleteOverlay(i) }
        case .filters: return action.tile(isOn: o.filter != 0) { ed.open(.windowFilters(i)) }
        case .adjust: return action.tile(isOn: !o.color.isNeutral) { ed.open(.color(.overlay(i))) }
        case .mask: return action.tile(isOn: o.mask.isOn) { ed.open(.mask(.overlay(i))) }
        case .frame: return action.tile(isOn: o.hasCrop) { ed.open(.frame(.overlay(i))) }
        case .speed: return action.tile(value: SpeedFmt.label(o.speed)) { ed.chooseSpeed(ofWindow: i) }
        case .trim: return action.tile { ed.open(.windowTrim(i)) }
        case .volume: return action.tile(value: "\(Int(o.volPct))%", isEnabled: o.hasAudio) { ed.open(.windowVolume(i)) }
        default:
            assertionFailure("\(action) does not belong to a window")
            return action.tile(isEnabled: false) {}
        }
    }
}

extension Editor {
    func chooseSpeed(ofWindow i: Int) {
        let ed = self
        sheet = ActionSheetContent(title: localized("Window speed"), actions: SpeedFmt.values.map { v in
            SheetAction(icon: "ic_speed", title: v == 1 ? localized("Normal speed") : SpeedFmt.label(v),
                        selected: abs((ed.project.overlays[safe: i]?.speed ?? 1) - v) < 0.001, keepsOpen: true) { ed.setOverlaySpeed(i, v) }
        })
    }
}

/// Shape, size and opacity of a window.
struct WindowLookControls: View {
    @ObservedObject var ed: Editor
    let index: Int
    @State private var size: Double = 40
    @State private var alpha: Double = 100

    var body: some View {
        if let o = ed.project.overlays[safe: index] {
            VStack(alignment: .leading, spacing: 8) {
                Segmented(names: [localized("Rect."), localized("Rounded"), localized("Circle")], selected: o.shape) { k in ed.updateOverlay(index) { $0.shape = k } }
                SliderRow(title: localized("Size"), range: 4...100, value: $size, format: { "\(Int($0))%" }) {
                    change { $0.scale = size / 100 }
                }
                SliderRow(title: localized("Opacity"), range: 10...100, value: $alpha, format: { "\(Int($0))%" }) {
                    change { $0.alpha = alpha / 100 }
                }
            }
            .onAppear { sync(o) }
            // Two fingers on the video change the same values.
            .onChange(of: o) { _, now in sync(now) }
        }
    }

    private func sync(_ o: OverlayItem) {
        size = o.scale * 100
        alpha = o.alpha * 100
    }

    /// With motion keys the value belongs to the moment at the playhead.
    private func change(_ apply: (inout OverlayItem) -> Void) {
        ed.updateOverlay(index) { o in
            o.applyMotion(at: ed.pos - o.start)
            apply(&o)
            if !o.keys.isEmpty { o.setKey(at: ed.pos - o.start) }
        }
    }
}

struct WindowMotionControls: View {
    @ObservedObject var ed: Editor
    let index: Int

    var body: some View {
        if let o = ed.project.overlays[safe: index] {
            VStack(alignment: .leading, spacing: 8) {
                MotionKeyTiles(hasKey: o.hasKey(near: ed.pos - o.start), hasMotion: !o.keys.isEmpty, onSet: { ed.setOverlayKey(index) },
                               onRemove: { ed.removeOverlayKey(index) }, onClear: { ed.clearOverlayMotion(index) })
                MText(o.keys.isEmpty
                      ? localized("Set a key, move further in time and move the window: it travels between the keys by itself.")
                      : localized("Keys: %d. Move, resize or turn the window at any moment: a key is created by itself.", o.keys.count),
                      size: TextSize.caption, color: Theme.text2)
                SectionLabel(text: localized("Ready-made motions"))
                MotionPresetTiles { ed.overlayMotionPreset(index, kind: $0) }
            }
        }
    }
}

/// Which piece of the file the window shows.
struct WindowTrimControls: View {
    @ObservedObject var ed: Editor
    let index: Int
    @State private var from: Double = 0
    @State private var to: Double = 1

    var body: some View {
        if let o = ed.project.overlays[safe: index] {
            VStack(alignment: .leading, spacing: 8) {
                SliderRow(title: localized("Start"), range: 0...max(0.1, o.srcDuration - 0.3), step: 0.01, value: $from, format: seconds) {
                    if to - from < 0.3 { from = max(0, to - 0.3) }
                    apply()
                }
                SliderRow(title: localized("End"), range: 0.3...max(0.4, o.srcDuration), step: 0.01, value: $to, format: seconds) {
                    if to - from < 0.3 { to = min(o.srcDuration, from + 0.3) }
                    apply()
                }
                MText(localized("The edges of the window can also be dragged on the timeline."), size: TextSize.caption, color: Theme.text2)
            }
            .onAppear { sync(o) }
            .onChange(of: o) { _, now in sync(now) }
        }
    }

    private func sync(_ o: OverlayItem) {
        from = o.srcStart
        to = o.srcStart + o.srcSpan
    }

    private func apply() {
        ed.pushUndo()
        ed.trimOverlay(index, srcStart: from, srcEnd: to)
    }

    private func seconds(_ v: Double) -> String { TimeFmt.decimal(v, places: 2) + " " + localized("s") }
}

struct WindowFilterControls: View {
    @ObservedObject var ed: Editor
    @ObservedObject private var film = FilmStrip.shared
    let index: Int

    init(ed: Editor, index: Int) {
        _ed = ObservedObject(wrappedValue: ed)
        self.index = index
    }

    var body: some View {
        if let o = ed.project.overlays[safe: index] {
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 6) {
                    let image = film.frame(file: o.file, url: o.url, seconds: o.isPhoto ? 0 : o.srcStart + 0.5)
                    ForEach(Array(Filters.colorNames.indices) + Filters.stylizedIDs, id: \.self) { id in
                        FilterCell(image: image, id: id, selected: o.filter == id) { ed.updateOverlay(index) { $0.filter = id } }
                    }
                }
                .padding(.vertical, 4)
            }
        }
    }
}

struct WindowVolumeControls: View {
    @ObservedObject var ed: Editor
    let index: Int
    @State private var volume: Double = 100

    var body: some View {
        if let o = ed.project.overlays[safe: index] {
            VStack(alignment: .leading, spacing: 8) {
                SliderRow(title: localized("Volume"), range: 0...200, value: $volume, format: { "\(Int($0))%" }) {
                    ed.updateOverlay(index) { $0.volPct = volume }
                }
                SwitchRow(title: localized("Mute the main video"), subtitle: localized("While the window plays"),
                          isOn: Binding(get: { o.muteVideo }, set: { v in ed.updateOverlay(index) { $0.muteVideo = v } }))
            }
            .onAppear { volume = o.volPct }
            .onChange(of: o.volPct) { _, now in volume = now }
        }
    }
}
