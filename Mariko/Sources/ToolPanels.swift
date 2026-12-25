import AVFoundation
import CoreImage
import PhotosUI
import SwiftUI

// MARK: - Video

struct VideoPanel: View {
    @ObservedObject var ed: Editor
    let onPickVideo: () -> Void
    @State private var fillers: FillerChoice?
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var photoFilesOpen = false
    @State private var moreOpen = false
    @State private var transcriptOpen = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let i = ed.selectedClipIndex {
                let c = ed.project.clips[i]
                SelectedLine(text: partTitle(c, i))
                ActionGrid(actions: PartActionLayout.main(isPhoto: c.isPhoto).map { contextAction($0, c, i) } + [
                    ContextAction(id: "more", icon: "ic_more", label: localized("Other actions"), showsLabel: false) { moreOpen = true },
                ])
                if c.isPhoto {
                    PhotoControls(ed: ed, clip: c)
                } else {
                    MText(localized("Drag the edges of the selected part on the timeline to trim its start and end."), size: TextSize.secondary, color: Theme.text2)
                        .padding(.top, 4)
                }
                SecondaryButton(icon: "ic_add", label: localized("Add video"), action: onPickVideo)
                    .padding(.top, 6)
                addPhotoRow
            } else {
                MText(localized("No video yet."), color: Theme.text2)
                SecondaryButton(icon: "ic_add", label: localized("Choose from the gallery"), action: onPickVideo)
                addPhotoRow
            }
        }
        .sheet(isPresented: $moreOpen) {
            if let i = ed.selectedClipIndex {
                let c = ed.project.clips[i]
                MoreActionsSheet(groups: PartActionLayout.more(isPhoto: c.isPhoto).map { g in
                    (title: g.group.title, actions: g.actions.map { contextAction($0, c, i) })
                })
            }
        }
        .sheet(isPresented: $transcriptOpen) { TranscriptSheet(ed: ed) }
        .onChange(of: photoItems) { _, items in
            guard !items.isEmpty else { return }
            ed.addPhotos(items)
            photoItems = []
        }
        .fileImporter(isPresented: $photoFilesOpen, allowedContentTypes: [.image], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { ed.addPhotoFiles(urls) }
        }
        .sheet(item: $fillers) { FillerSheet(ed: ed, choice: $0) }
    }

    /// Photos from the gallery or from Files, added after the current part.
    private var addPhotoRow: some View {
        HStack(spacing: 8) {
            PhotosPicker(selection: $photoItems, maxSelectionCount: 20, matching: .images) {
                SecondaryLabel(icon: "ic_add", label: localized("Add photo"))
            }
            .accessibilityLabel(localized("Add photos from the gallery"))
            SecondaryButton(icon: "ic_list", label: localized("Photo from Files")) {
                #if DEBUG
                if let urls = DebugMedia.files(.photo) {
                    ed.addPhotoFiles(urls)
                    return
                }
                #endif
                photoFilesOpen = true
            }
                .accessibilityLabel(localized("Add photos from Files"))
        }
    }

    /// Constant speeds first; the curve editor is one step further.
    private func speedWindow() {
        let ed = ed
        func isCurved() -> Bool { ed.selectedClipIndex.map { ed.project.clips[$0].speedCurve.count >= 2 } ?? false }
        func speed() -> Double { ed.selectedClipIndex.map { ed.project.clips[$0].speed } ?? 1 }
        ed.sheet = ActionSheetContent(title: localized("Speed"), actions: SpeedFmt.values.map { v in
            SheetAction(icon: "ic_speed", title: SpeedFmt.label(v),
                        subtitle: v < 1 ? localized("Slow motion") : v > 1 ? localized("Fast forward") : localized("Normal"),
                        selected: !isCurved() && abs(v - speed()) < 0.01, keepsOpen: true) {
                if isCurved() { ed.setSpeedCurve([]) }
                ed.setSpeed(v)
            }
        } + [
            SheetAction(icon: "ic_speed", title: localized("Speed curve…"),
                        subtitle: isCurved() ? localized("On") : localized("Faster and slower inside the part"), selected: isCurved()) { ed.open(.speedCurve) },
        ])
    }

    private func partTitle(_ c: Clip, _ i: Int) -> String {
        let size = TimeFmt.clock(c.duration) + " · \(Int(c.effW))×\(Int(c.effH))" + (c.hasCrop ? " " + localized("(frame cropped)") : "")
        if c.isPhoto { return localized("Photo, part %d of %d", i + 1, ed.project.clips.count) + " · " + size }
        return localized("Part %d of %d", i + 1, ed.project.clips.count) + " · " + size + (c.hasAudio ? "" : " · " + localized("no sound"))
    }

    /// The button of one action for part `i`.
    private func contextAction(_ action: PartAction, _ c: Clip, _ i: Int) -> ContextAction {
        func make(_ icon: String, _ label: String, danger: Bool = false, enabled: Bool = true, _ run: @escaping () -> Void) -> ContextAction {
            ContextAction(id: action.rawValue, icon: icon, label: label, danger: danger, enabled: enabled, perform: run)
        }
        switch action {
        case .split: return make("ic_cut", localized("Split")) { ed.splitClip() }
        case .speed:
            return make("ic_speed", localized("Speed %@", c.speedCurve.count >= 2 ? "∿" : SpeedFmt.label(c.speed))) { speedWindow() }
        case .volume: return make("ic_volume", localized("Volume %d%%", Int(c.volPct)), enabled: c.hasAudio) { ed.open(.volume) }
        case .frame: return make("ic_crop", localized(c.hasCrop ? "Frame: changed" : "Frame")) { ed.open(.frame(.clip)) }
        case .filters: return make("ic_filter", localized("Filters")) { ed.panel = .filters }
        case .duplicate: return make("ic_overlay", localized("Duplicate")) { ed.duplicateClip() }
        case .delete: return make("ic_delete", localized("Delete"), danger: true) { ed.deleteClip() }
        case .color: return make("ic_style", localized(c.color.isNeutral ? "Adjust" : "Adjust: on")) { ed.open(.color(.clip)) }
        case .mask: return make("ic_mask", localized(c.mask.isOn ? "Mask: on" : "Mask")) { ed.open(.mask(.clip)) }
        case .backdrop: return make("ic_overlay", localized(ed.project.backdrop(of: c).kind == .black ? "Background" : "Background: on")) { ed.open(.backdrop) }
        case .stabilize: return make("ic_steady", localized(c.stabilization.isEmpty ? "Stabilize" : "Stabilized")) { ed.open(.stabilize) }
        case .zoom: return make("ic_add", localized(c.zoomKeys.isEmpty ? "Zoom the picture" : "Zoom: on")) { ed.open(.zoom) }
        case .reframe: return make("ic_face", localized(c.reframeOn ? "9:16 faces: on" : "Auto reframe 9:16")) { ed.open(.reframe) }
        case .pauses: return make("ic_cut", localized("Cut pauses")) { pausesSheet() }
        case .fillers: return make("ic_text", localized("Remove filler words")) { fillers = ed.fillerChoice() }
        case .transcript: return make("ic_list", localized("Edit by text"), enabled: ed.cueCount > 0) { transcriptOpen = true }
        case .soundCheck: return make("ic_check", localized("Check the sound")) { ed.checkSound() }
        case .left: return make("ic_back", localized("Move left"), enabled: i > 0) { ed.moveClip(-1) }
        case .right: return make("ic_forward", localized("Move right"), enabled: i < ed.project.clips.count - 1) { ed.moveClip(1) }
        case .freeze: return make("ic_pause", localized("Freeze frame")) { ed.freezeFrame() }
        case .transition:
            let title = i == 0 ? localized("Appearance") : localized("Transition before the part")
            return make("ic_video", localized(c.trans == 0 ? "Transition" : Transitions.names[safe: c.trans] ?? "Transition")) { transitionWindow(title: title, isFirst: i == 0) }
        }
    }

    private func transitionWindow(title: String, isFirst: Bool) {
        let ed = ed
        // Before the first part there is no picture to dissolve from.
        let modes = Transitions.names.indices.filter { !isFirst || $0 != Dissolve.mode }
        func current() -> (mode: Int, length: Double) { ed.selectedClipIndex.map { (ed.project.clips[$0].trans, ed.project.clips[$0].transDur) } ?? (0, 0.5) }
        func lengths() -> [SheetAction] {
            Transitions.lengths.indices.map { q in
                SheetAction(icon: "ic_speed", title: localized(Transitions.lengthNames[q]), selected: abs(Transitions.lengths[q] - current().length) < 0.01,
                            keepsOpen: true) { ed.setTransition(current().mode, length: Transitions.lengths[q]) }
            }
        }
        ed.sheet = ActionSheetContent(title: title, actions: modes.map { k in
            SheetAction(icon: "ic_video", title: localized(Transitions.names[k]), selected: k == current().mode, keepsOpen: true) { ed.setTransition(k) }
        }, more: { current().mode == 0 ? nil : ActionSheetContent.More(title: localized("Length"), actions: lengths) })
    }

    private func pausesSheet() {
        let names = [localized("Short pauses"), localized("Normal pauses"), localized("Only long ones")]
        let subs = [localized("from 0.4 seconds"), localized("from 0.7 seconds"), localized("from 1.2 seconds")]
        let mins = [0.4, 0.7, 1.2]
        ed.sheet = ActionSheetContent(title: localized("Which pauses to cut?"), actions: names.indices.map { k in
            SheetAction(icon: "ic_cut", title: names[k], subtitle: subs[k]) { ed.findPauses(minPause: mins[k]) }
        })
    }
}

/// Choice of filler words to remove: clear fillers are on, the "often needed by meaning" ones are off.
struct FillerSheet: View {
    @ObservedObject var ed: Editor
    let choice: FillerChoice
    @Environment(\.dismiss) private var dismiss
    @State private var on: Set<String> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            WindowTitle(title: localized("Which words to remove?"), closeLabel: localized("Cancel"), onClose: { dismiss() })
            if choice.words.contains(where: SmartCut.isWeak) {
                MText(localized("Check the words marked \"by meaning\" yourself."), size: TextSize.secondary, color: Theme.text2)
            }
            ScrollView {
                VStack(spacing: Metrics.gap) {
                    ForEach(choice.words, id: \.self) { w in
                        SwitchRow(title: w == SmartCut.hesitation ? localized(w) : "«\(w)»",
                                  subtitle: localized("%d times", choice.counts[w] ?? 0) + (SmartCut.isWeak(w) ? " · " + localized("often needed by meaning") : ""),
                                  isOn: Binding(get: { on.contains(w) }, set: { v in if v { on.insert(w) } else { on.remove(w) } }))
                    }
                }
            }
            PrimaryButton(label: localized("Next"), fullWidth: true) {
                dismiss()
                if !on.isEmpty { ed.prepareFillerCuts(on) }
            }
        }
        .padding(Metrics.padding)
        .background(Theme.bg.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .onAppear { on = Set(choice.words.filter { !SmartCut.isWeak($0) }) }
    }
}

// MARK: - Filters

/// Filter tile with a small preview: the clip frame with the color filter, or the style's icon.
struct FilterCell: View {
    let image: CGImage?
    let id: Int
    let selected: Bool
    let action: () -> Void
    @State private var preview: CGImage?
    private static let side: CGFloat = 58
    private static let iconSize: CGFloat = 26

    var body: some View {
        PictureTile(label: localized(Filters.name(id)), width: Self.side, height: Self.side, selected: selected, action: action) {
            if Filters.isStyle(id) {
                Text(verbatim: Filters.styleIcons[id - Filters.styleBase]).font(.system(size: Self.iconSize))
            } else if let img = id == 0 ? image : preview {
                Image(decorative: img, scale: 1).resizable().scaledToFill()
            } else {
                Color.clear
            }
        }
        .task(id: image.map { ObjectIdentifier($0) }) {
            guard let image, id != 0, !Filters.isStyle(id) else { return }
            preview = await FilterPreviews.shared.preview(of: image, filter: id)
        }
    }
}

/// Small filtered thumbnails for the filter tiles, drawn off the main thread and cached.
actor FilterPreviews {
    static let shared = FilterPreviews()
    private let context = CIContext()
    private var cache: [String: CGImage] = [:]

    func clear() { cache.removeAll() }

    func preview(of image: CGImage, filter id: Int) -> CGImage? {
        let key = "\(id)-\(ObjectIdentifier(image).hashValue)"
        if let hit = cache[key] { return hit }
        let out = FilterRenderer.apply(id, pct: 100, to: CIImage(cgImage: image))
        guard let cg = context.createCGImage(out, from: out.extent) else { return nil }
        if cache.count > 300 { cache.removeAll() }
        cache[key] = cg
        return cg
    }
}

struct FiltersPanel: View {
    @ObservedObject var ed: Editor
    @ObservedObject private var film = FilmStrip.shared
    @State private var pct: Double = 100

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let i = ed.selectedClipIndex {
                let c = ed.project.clips[i]
                let thumb = film.frame(file: c.file, url: c.url, seconds: c.srcStart + min(1, c.srcSpan / 2))
                Segmented(names: [localized("Color"), localized("Stylization")], selected: ed.filterTab) { ed.filterTab = $0 }
                if ed.project.clips.count > 1 {
                    SwitchRow(title: localized("For all parts"), subtitle: localized("The filter applies to the whole video"), isOn: $ed.filterAll)
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 6) {
                        let ids = ed.filterTab == 0 ? Array(Filters.colorNames.indices) : Filters.stylizedIDs
                        ForEach(ids, id: \.self) { id in
                            FilterCell(image: thumb, id: id, selected: c.filter == id) { ed.setFilter(id) }
                        }
                    }
                    .padding(.vertical, 4)
                }
                if c.filter != 0 {
                    SliderRow(title: localized("Filter strength"), range: 0...100, value: $pct, format: { "\(Int($0))%" }) {
                        ed.setFilterPct(pct)
                    }
                }
                if ed.filterTab == 1 {
                    MText(localized("Styles are drawn by the phone itself (not a neural network): no internet needed, but export is slower on weak phones."),
                          size: TextSize.caption, color: Theme.text2)
                }
            } else {
                MText(localized("Add a video first."), color: Theme.text2)
            }
        }
        .onAppear(perform: syncPct)
        .onChange(of: ed.selectedClipIndex) { _, _ in syncPct() }
        .onChange(of: ed.project.clips.map(\.filter)) { _, _ in syncPct() }
    }

    private func syncPct() {
        if let i = ed.selectedClipIndex { pct = ed.project.clips[i].filterPct }
    }
}

// MARK: - Video overlay

struct OverlayPanel: View {
    @ObservedObject var ed: Editor
    let onPick: () -> Void
    @State private var size: Double = 40
    @State private var alpha: Double = 100
    @State private var vol: Double = 100
    @State private var inT: Double = 0
    @State private var outT: Double = 1

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if ed.project.overlays.isEmpty {
                MText(localized("Add a second video in a small window over the main one: a reaction, a face in the corner, an insert. You can move it, change its shape and size, trim, split and apply filters."),
                      size: TextSize.secondary, color: Theme.text2)
                PrimaryButton(label: localized("Add a video from the gallery"), fullWidth: true, action: onPick)
                    .padding(.top, 6)
            } else if let i = current {
                content(i)
            }
        }
        .onAppear {
            if ed.selectedOverlay == nil && !ed.project.overlays.isEmpty { ed.selectedOverlay = 0 }
            sync()
        }
        .onChange(of: ed.selectedOverlay) { _, _ in sync() }
    }

    @ViewBuilder private func overlayMotion(_ i: Int, _ o: OverlayItem) -> some View {
        let t = ed.pos - o.start
        SectionLabel(text: localized("Window motion"))
        MotionKeyTiles(hasKey: o.hasKey(near: t), hasMotion: !o.keys.isEmpty, onSet: { ed.setOverlayKey(i) }, onRemove: { ed.removeOverlayKey(i) },
                       onClear: { ed.clearOverlayMotion(i) })
        MText(o.keys.isEmpty
              ? localized("Set a key, move further in time and move the window: it travels between the keys by itself.")
              : localized("Keys: %d. Move, resize or turn the window at any moment: a key is created by itself.", o.keys.count),
              size: TextSize.caption, color: Theme.text2)
        MotionPresetTiles { ed.overlayMotionPreset(i, kind: $0) }
    }

    private var current: Int? {
        guard let s = ed.selectedOverlay, ed.project.overlays.indices.contains(s) else { return ed.project.overlays.isEmpty ? nil : 0 }
        return s
    }

    private func sync() {
        guard let i = current else { return }
        let o = ed.project.overlays[i]
        size = o.scale * 100
        alpha = o.alpha * 100
        vol = o.volPct
        inT = o.srcStart
        outT = o.srcStart + o.srcSpan
    }

    private func fmt(_ v: Double) -> String { TimeFmt.decimal(v, places: 2) + " " + localized("s") }

    @ViewBuilder private func content(_ i: Int) -> some View {
        let o = ed.project.overlays[i]
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(ed.project.overlays.indices, id: \.self) { k in
                    Chip(label: localized("Window %d", k + 1), selected: k == i) { ed.selectedOverlay = k }
                }
                Chip(label: localized("+ Add")) { onPick() }
            }
        }
        MText(localized("On the video from %@ to %@ (length %@).", TimeFmt.precise(o.start), TimeFmt.precise(o.end), TimeFmt.precise(o.duration)),
              size: TextSize.secondary, color: Theme.text2)
        ContextBar(title: localized("Window %d", i + 1), actions: [
            ContextAction(id: "split", icon: "ic_cut", label: localized("Split")) { ed.splitOverlay(i) },
            ContextAction(id: "start", icon: "ic_back", label: localized("Start here")) {
                ed.updateOverlay(i) { $0.start = min(ed.pos, max(0, ed.total - 0.2)) }
            },
            ContextAction(id: "color", icon: "ic_style", label: localized("Adjust")) { ed.open(.color(.overlay(i))) },
            ContextAction(id: "chroma", icon: "ic_filter", label: localized(o.chroma.on ? "Chroma: on" : "Chroma key")) { ed.open(.chroma(i)) },
            ContextAction(id: "mask", icon: "ic_mask", label: localized("Mask")) { ed.open(.mask(.overlay(i))) },
            ContextAction(id: "duplicate", icon: "ic_overlay", label: localized("Duplicate")) { ed.duplicateOverlay(i) },
            ContextAction(id: "delete", icon: "ic_delete", label: localized("Delete"), danger: true) { ed.deleteOverlay(i) },
        ])
        SectionLabel(text: localized("Window"))
        Segmented(names: [localized("Rect."), localized("Rounded"), localized("Circle")], selected: o.shape) { k in ed.updateOverlay(i) { $0.shape = k } }
        SliderRow(title: localized("Size"), range: 4...100, value: $size, format: { "\(Int($0))%" }) {
            ed.updateOverlay(i) { o in
                o.applyMotion(at: ed.pos - o.start)
                o.scale = size / 100
                if !o.keys.isEmpty { o.setKey(at: ed.pos - o.start) }
            }
        }
        SliderRow(title: localized("Opacity"), range: 10...100, value: $alpha, format: { "\(Int($0))%" }) {
            ed.updateOverlay(i) { o in
                o.applyMotion(at: ed.pos - o.start)
                o.alpha = alpha / 100
                if !o.keys.isEmpty { o.setKey(at: ed.pos - o.start) }
            }
        }
        MText(localized("Drag the window on the video with a finger; pinch to resize, turn with two fingers."), size: TextSize.caption, color: Theme.text2)
        if o.hasAudio {
            SectionLabel(text: localized("Window sound"))
            SliderRow(title: localized("Volume"), range: 0...200, value: $vol, format: { "\(Int($0))%" }) {
                ed.updateOverlay(i) { $0.volPct = vol }
            }
            SwitchRow(title: localized("Mute the main video"), subtitle: localized("While the window plays"),
                      isOn: Binding(get: { o.muteVideo }, set: { v in ed.updateOverlay(i) { $0.muteVideo = v } }))
        }
        SectionLabel(text: localized("Trim the video in the window"))
        SliderRow(title: localized("Start"), range: 0...max(0.1, o.srcDuration - 0.3), step: 0.01, value: $inT, format: fmt) {
            if outT - inT < 0.3 { inT = max(0, outT - 0.3) }
            ed.pushUndo()
            ed.trimOverlay(i, srcStart: inT, srcEnd: outT)
        }
        SliderRow(title: localized("End"), range: 0.3...max(0.4, o.srcDuration), step: 0.01, value: $outT, format: fmt) {
            if outT - inT < 0.3 { outT = min(o.srcDuration, inT + 0.3) }
            ed.pushUndo()
            ed.trimOverlay(i, srcStart: inT, srcEnd: outT)
        }
        SectionLabel(text: localized("Speed and frame"))
        ActionGrid(actions: [
            ContextAction(id: "speed", icon: "ic_speed", label: localized("Speed %@", SpeedFmt.label(o.speed))) {
                ed.sheet = ActionSheetContent(title: localized("Window speed"), actions: SpeedFmt.values.map { v in
                    SheetAction(icon: "ic_speed", title: v == 1 ? localized("Normal speed") : SpeedFmt.label(v),
                                selected: abs((ed.project.overlays[safe: i]?.speed ?? 1) - v) < 0.001, keepsOpen: true) { ed.setOverlaySpeed(i, v) }
                })
            },
            ContextAction(id: "frame", icon: "ic_crop", label: localized(o.hasCrop ? "Frame changed" : "Window frame")) { ed.open(.frame(.overlay(i))) },
        ])
        overlayMotion(i, o)
        SectionLabel(text: localized("Window filter"))
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 6) {
                let thumb = FilmStrip.shared.frame(file: o.file, url: o.url, seconds: o.srcStart + 0.5)
                ForEach(Array(Filters.colorNames.indices) + Filters.stylizedIDs, id: \.self) { id in
                    FilterCell(image: thumb, id: id, selected: o.filter == id) { ed.updateOverlay(i) { $0.filter = id } }
                }
            }
            .padding(.vertical, 4)
        }
    }
}

// MARK: - Photo

/// Settings of a photo part: length, fit or fill, motion and frame.
struct PhotoControls: View {
    @ObservedObject var ed: Editor
    let clip: Clip

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            PhotoLengthSliders(ed: ed, clip: clip).id(clip.id)
            MText(localized("Fit"), size: TextSize.secondary, color: Theme.text2)
            HStack(spacing: 8) {
                Chip(label: localized("Fill the frame"), selected: clip.photoFill) { ed.updatePhoto { $0.photoFill = true } }
                Chip(label: localized("Whole photo"), selected: !clip.photoFill) { ed.updatePhoto { $0.photoFill = false } }
            }
            MText(localized("Motion"), size: TextSize.secondary, color: Theme.text2)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(PhotoMotion.names.indices, id: \.self) { k in
                        Chip(label: localized(PhotoMotion.names[k]), selected: clip.photoMotion == k) {
                            ed.setPhotoMotion(k, duration: clip.photoMotionDuration)
                        }
                    }
                }
            }
        }
    }
}

/// Photo length and motion length; changes are applied when the finger is lifted.
private struct PhotoLengthSliders: View {
    @ObservedObject var ed: Editor
    let clip: Clip
    @State private var length: Double
    @State private var motion: Double

    init(ed: Editor, clip: Clip) {
        self.ed = ed
        self.clip = clip
        _length = State(initialValue: clip.duration)
        _motion = State(initialValue: min(clip.photoMotionDuration ?? clip.duration, clip.duration))
    }

    var body: some View {
        VStack(spacing: 8) {
            SliderRow(title: localized("Duration"), range: 0.5...30, step: 0.5, value: $length,
                      format: { localized("%@ s", TimeFmt.decimal($0)) }) {
                ed.setPhotoDuration(length)
                motion = min(motion, length)
            }
            .accessibilityLabel(localized("Photo duration"))
            if clip.photoMotion != 0 {
                SliderRow(title: localized("Motion length"), range: 0.5...max(1, clip.duration), step: 0.5, value: $motion,
                          format: { localized("%@ s", TimeFmt.decimal($0)) }) {
                    ed.setPhotoMotion(clip.photoMotion, duration: motion)
                }
                .accessibilityLabel(localized("Motion length"))
            }
        }
    }
}
