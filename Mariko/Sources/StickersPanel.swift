import Combine
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

extension Editor {
    var stickerIndex: Int? { selectedSticker.flatMap { id in project.stickers.firstIndex { $0.id == id } } }

    func addSticker(_ key: String) {
        guard !project.clips.isEmpty else {
            showToast(localized("Add a video first"))
            return
        }
        pause()
        pushUndo()
        var s = Sticker(key: key, start: min(pos, max(0, total - 0.3)), end: min(total, pos + 3))
        if s.end - s.start < 0.3 { s.end = min(total, s.start + 0.3) }
        s.scale = key.hasPrefix("t:") ? 0.45 : 0.25
        s.anim = StickerStore.defaultAnim(key)
        project.stickers.append(s)
        selectedSticker = s.id
        isStickerLibraryOpen = false
        scheduleAutosave()
    }

    func updateSticker(undo: Bool = true, _ change: (inout Sticker) -> Void) {
        guard let i = stickerIndex else { return }
        if undo { pushUndo() }
        change(&project.stickers[i])
        scheduleAutosave()
    }

    func deleteSticker() {
        guard let i = stickerIndex else { return }
        pushUndo()
        project.stickers.remove(at: i)
        selectedLayer = nil
        scheduleAutosave()
    }

    /// Ready-made motions: two or three keys from the sticker start.
    func motionPreset(_ kind: Int) {
        updateSticker { st in
            st.keys = Motion.preset(kind, for: st.eval(max(0, pos - st.start)), length: max(0.4, st.end - st.start))
            st.applyEval(max(0, pos - st.start))
        }
    }

    /// Sticker active at the playhead, preferring the selected one.
    var stickerAtPlayhead: Int? {
        if let i = stickerIndex, pos >= project.stickers[i].start, pos < project.stickers[i].end { return i }
        return project.stickers.indices.last { pos >= project.stickers[$0].start && pos < project.stickers[$0].end }
    }
}

/// Sticker image for the library and the settings header (animated ones show their first second).
struct StickerThumb: View {
    let key: String
    var size: CGFloat = 56

    var body: some View {
        if let img = StickerStore.image(key, px: size * 2, t: 0.5) {
            Image(decorative: img, scale: 2).resizable().scaledToFit()
        } else {
            Color.clear
        }
    }
}

/// The library of stickers with own pictures and GIFs; a tap puts one over the video.
struct StickerLibrary: View {
    @ObservedObject var ed: Editor
    @State private var picking = false
    @State private var pickItem: PhotosPickerItem?
    @State private var fileImport = false

    var body: some View {
        let packs = StickerStore.packNames.count
        VStack(alignment: .leading, spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(0...packs, id: \.self) { k in
                        Chip(label: k < packs ? StickerStore.packNames[k] : localized("Mine / GIF"), selected: k == ed.stickerPack) {
                            ed.stickerPack = k
                        }
                    }
                }
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: isWide ? 128 : 64), spacing: 6)], spacing: 6) {
                if ed.stickerPack < packs {
                    ForEach(Array(StickerStore.pack(ed.stickerPack).enumerated()), id: \.element) { i, key in cell(key, number: i + 1) }
                } else {
                    PictureTile(width: 64, action: addMine) { MIcon(name: "ic_add", size: 28, tint: Theme.accent) }
                        .accessibilityLabel(localized("Add a picture or a GIF"))
                    ForEach(Array(StickerStore.mine().enumerated()), id: \.element) { i, key in cell(key, number: i + 1) }
                }
            }
            .padding(.vertical, 4)
            if ed.stickerPack == packs {
                MText(localized("Tap \"+\": add your own picture (PNG, WebP, JPG) or an animated GIF from the gallery or files. They are kept in the app and work offline."),
                      size: TextSize.secondary, color: Theme.text2)
            }
        }
        .photosPicker(isPresented: $picking, selection: $pickItem, matching: .images)
        .onChange(of: pickItem) { _, item in
            guard let item else { return }
            pickItem = nil
            Task {
                do {
                    guard let d = try await item.loadTransferable(type: Data.self) else { throw CocoaError(.fileReadUnknown) }
                    let isGif = d.starts(with: [0x47, 0x49, 0x46])
                    guard let key = StickerStore.saveMine(d, ext: isGif ? "gif" : "png") else { throw CocoaError(.fileWriteUnknown) }
                    ed.addSticker(key)
                } catch {
                    ed.showToast(localized("The picture could not be added: %@", error.localizedDescription))
                }
            }
        }
        .fileImporter(isPresented: $fileImport, allowedContentTypes: [.image]) { r in
            if case .success(let url) = r { addPicture(from: url) }
        }
    }

    /// Captions are twice as wide as other stickers.
    private var isWide: Bool { StickerStore.isWide(pack: ed.stickerPack) }

    private func cell(_ key: String, number: Int) -> some View {
        // A caption among other stickers has a tile of their size.
        let wide = isWide && key.hasPrefix("t:")
        return PictureTile(width: wide ? 128 : 64) { ed.addSticker(key) } content: {
            StickerThumb(key: key, size: wide ? 120 : 56).padding(4)
        }
        .accessibilityLabel(localized("Sticker %d", number))
        .accessibilityIdentifier("sticker")
    }

    private func addPicture(from url: URL) {
        let ok = url.startAccessingSecurityScopedResource()
        defer { if ok { url.stopAccessingSecurityScopedResource() } }
        do {
            let d = try Data(contentsOf: url)
            let ext = url.pathExtension.lowercased() == "gif" ? "gif" : "png"
            guard let key = StickerStore.saveMine(d, ext: ext) else { throw CocoaError(.fileWriteUnknown) }
            ed.addSticker(key)
        } catch {
            ed.showToast(localized("The picture could not be added: %@", error.localizedDescription))
        }
    }

    /// Own pictures come from the gallery or from files.
    private func addMine() {
        ed.sheet = ActionSheetContent(title: localized("Your picture"), actions: [
            SheetAction(icon: "ic_photo", title: localized("From the gallery")) {
                picking = true
            },
            SheetAction(icon: "ic_folder", title: localized("From files")) {
                #if DEBUG
                if let url = DebugMedia.files(.sticker)?.first {
                    addPicture(from: url)
                    return
                }
                #endif
                fileImport = true
            },
        ])
    }
}

/// The selected sticker with its actions.
struct StickerPanel: View {
    @ObservedObject var ed: Editor

    var body: some View {
        if let i = ed.stickerIndex {
            let st = ed.project.stickers[i]
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 12) {
                    StickerThumb(key: st.key, size: 40).frame(width: 40, height: 40)
                    VStack(alignment: .leading, spacing: 2) {
                        MText(StickerStore.kind(st.key), size: TextSize.secondary, color: Theme.text2)
                        MText(localized("On the video from %@ to %@", TimeFmt.precise(st.start), TimeFmt.precise(st.end)), size: TextSize.secondary, color: Theme.text2)
                    }
                    Spacer(minLength: 0)
                }
                ObjectActions(kind: .sticker) { tile($0, st) }
                if StickerStore.isAnimated(st.key) {
                    MText(st.key.hasPrefix("a:") ? localized("The animation is built in and loops while the sticker is visible.")
                          : localized("The GIF loops while the sticker is visible."), size: TextSize.secondary, color: Theme.text2)
                }
            }
        }
    }

    private func tile(_ action: ObjectAction, _ st: Sticker) -> ContextAction {
        switch action {
        case .duplicate: return action.tile { ed.duplicateSticker() }
        case .look: return action.tile { ed.open(.stickerLook) }
        case .delete: return action.tile { ed.deleteSticker() }
        case .motion: return action.tile(isOn: !st.keys.isEmpty) { ed.open(.stickerMotion) }
        case .start:
            return action.tile {
                ed.updateSticker { s in
                    let len = s.end - s.start
                    s.start = ed.pos
                    s.end = max(s.end, ed.pos + 0.3)
                    if s.end - s.start < 0.3 { s.end = s.start + len }
                }
            }
        case .end:
            return action.tile {
                if ed.pos <= st.start + 0.2 {
                    ed.showToast(localized("Put the playhead to the right of the sticker start"))
                } else {
                    ed.updateSticker { $0.end = ed.pos }
                }
            }
        default:
            assertionFailure("\(action) does not belong to a sticker")
            return action.tile(isEnabled: false) {}
        }
    }
}

/// Size, opacity and animation of the selected sticker.
struct StickerLookControls: View {
    @ObservedObject var ed: Editor
    @State private var size: Double = 25
    @State private var alpha: Double = 100

    var body: some View {
        if let i = ed.stickerIndex {
            let st = ed.project.stickers[i]
            VStack(alignment: .leading, spacing: 8) {
                SliderRow(title: localized("Size"), range: 4...100, value: $size, format: { "\(Int($0))%" }) {
                    change { $0.scale = size / 100 }
                }
                SliderRow(title: localized("Opacity"), range: 10...100, value: $alpha, format: { "\(Int($0))%" }) {
                    change { $0.alpha = alpha / 100 }
                }
                if !StickerStore.isAnimated(st.key) {
                    MText(localized("Animation"), size: TextSize.secondary, color: Theme.text2)
                    FlowLayout(spacing: 8) {
                        ForEach(StickerStore.animNames.indices, id: \.self) { k in
                            Chip(label: StickerStore.animNames[k], selected: k == st.anim) { ed.updateSticker { $0.anim = k } }
                        }
                    }
                }
            }
            .onAppear { sync(st) }
            .onChange(of: st) { _, now in sync(now) }
        }
    }

    private func sync(_ st: Sticker) {
        size = st.scale * 100
        alpha = st.alpha * 100
    }

    private func change(_ apply: @escaping (inout Sticker) -> Void) {
        ed.updateSticker { s in
            apply(&s)
            if !s.keys.isEmpty { s.setKey(ed.pos - s.start) }
        }
    }
}

struct StickerMotionControls: View {
    @ObservedObject var ed: Editor

    var body: some View {
        if let i = ed.stickerIndex {
            let st = ed.project.stickers[i], tl = ed.pos - st.start
            let inside = ed.pos >= st.start && ed.pos < st.end
            VStack(alignment: .leading, spacing: 8) {
                MotionKeyTiles(hasKey: st.hasKey(near: tl), hasMotion: !st.keys.isEmpty) {
                    if !inside {
                        ed.showToast(localized("Put the playhead where the sticker is visible"))
                    } else {
                        ed.updateSticker { s in
                            s.applyEval(tl)
                            s.setKey(tl)
                        }
                    }
                } onRemove: {
                    ed.updateSticker { $0.removeKey(near: tl) }
                } onClear: {
                    ed.updateSticker { $0.keys.removeAll() }
                }
                MText(st.keys.isEmpty
                      ? localized("Set a key in one place, move further in time, move the sticker: a second key appears, and the sticker travels between them by itself.")
                      : localized("Keys: %d. Move, resize or change opacity at any moment: a key is created by itself.", st.keys.count),
                      size: TextSize.caption, color: Theme.text2)
                SectionLabel(text: localized("Ready-made motions"))
                MotionPresetTiles { ed.motionPreset($0) }
            }
        }
    }
}

/// Stickers on the preview, drawn with the export pictures: drag to move, pinch and rotate with two fingers.
struct StickerOverlay: View {
    @ObservedObject var ed: Editor
    @ObservedObject private var clock: Clock
    let size: CGSize

    init(ed: Editor, size: CGSize) {
        _ed = ObservedObject(wrappedValue: ed)
        _clock = ObservedObject(wrappedValue: ed.clock)
        self.size = size
    }
    @State private var start: Sticker.State?
    /// Once a second finger joins, moving stops until all fingers are lifted.
    @State private var dragLocked = false
    /// Bumped when a GIF finishes decoding in the background, so it appears without waiting for playback.
    @State private var gifsReady = 0
    @State private var pinch: Double?
    @State private var turn: Double?
    /// Turns false also when the system cancels the touch, so nothing stays faded or unsaved.
    @GestureState private var isTouching = false

    var body: some View {
        ZStack {
            ForEach(ed.project.stickers.indices.filter { ed.pos >= ed.project.stickers[$0].start && ed.pos < ed.project.stickers[$0].end }, id: \.self) { i in
                item(i)
            }
        }
        .frame(width: size.width, height: size.height)
        .id(gifsReady)
        .onReceive(NotificationCenter.default.publisher(for: GifStore.notificationName).receive(on: RunLoop.main)) { _ in gifsReady += 1 }
        .onChange(of: isTouching) { _, now in if !now { finish() } }
        .onReceive(ed.layerTouches) { touch in
            guard case .sticker(let id) = touch.layer, let i = ed.project.stickers.firstIndex(where: { $0.id == id }) else { return }
            let s = ed.project.stickers[i]
            switch touch.phase {
            case .move(let d): moveSticker(i, s, by: d)
            case .pinch(let magnification, let degrees):
                if let magnification { resizeSticker(i, s, by: magnification) }
                if let degrees { turnSticker(i, s, by: degrees) }
            case .end: finish()
            }
        }
    }

    private func isMarked(_ s: Sticker) -> Bool {
        ed.focus == nil ? ed.isOpen(.sticker(s.id)) : ed.arranged == .sticker(s.id)
    }

    @ViewBuilder private func item(_ i: Int) -> some View {
        let s = ed.project.stickers[i]
        let tl = ed.pos - s.start
        let st = s.eval(tl)
        let a = StickerStore.anim(s.anim, tl)
        let w: CGFloat = max(8, size.width * CGFloat(st.scale * a.scale))
        let px: CGFloat = CGFloat(st.cx) * size.width + CGFloat(a.dx) * size.height
        let py: CGFloat = CGFloat(st.cy) * size.height + CGFloat(a.dy) * size.height
        if let img = StickerStore.image(s.key, px: w * 2, t: tl) {
            let h: CGFloat = w * CGFloat(img.height) / CGFloat(max(1, img.width))
            Image(decorative: img, scale: 1)
                .resizable()
                .frame(width: w, height: h)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(isMarked(s) ? Theme.accent : .clear,
                                                                   style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])))
                .opacity(st.alpha)
                .rotationEffect(.degrees(st.rot + a.rot))
                .contentShape(Rectangle())
                .gesture(drag(i, s).simultaneously(with: pinchGesture(i, s)).simultaneously(with: rotateGesture(i, s))
                    .updating($isTouching) { _, state, _ in state = true })
                .onTapGesture {
                    ed.pause()
                    ed.selectOnVideo(.sticker(s.id))
                }
                .position(x: px, y: py)
        }
    }

    /// Writes the change; with keyframes, a key at the current moment is created or updated.
    private func change(_ i: Int, _ f: (inout Sticker) -> Void) {
        guard ed.project.stickers.indices.contains(i) else { return }
        var s = ed.project.stickers[i]
        let tl = ed.pos - s.start
        s.applyEval(tl)
        f(&s)
        if !s.keys.isEmpty { s.setKey(tl) }
        ed.project.stickers[i] = s
    }

    private func begin(_ s: Sticker) {
        guard start == nil, pinch == nil, turn == nil else { return }
        ed.pause()
        ed.pushUndo()
        ed.setMoving(true, .sticker(s.id))
    }

    private func finish() {
        guard start != nil || pinch != nil || turn != nil else { return }
        start = nil
        pinch = nil
        turn = nil
        dragLocked = false
        ed.setMoving(false)
        ed.scheduleAutosave()
    }

    private func moveSticker(_ i: Int, _ s: Sticker, by d: CGSize) {
        if start == nil {
            begin(s)
            start = s.eval(ed.pos - s.start)
        }
        guard let b = start else { return }
        change(i) { x in
            let dx = Double(d.width / size.width), dy = Double(d.height / size.height)
            x.cx = max(-0.2, min(1.2, b.cx + dx))
            x.cy = max(-0.2, min(1.2, b.cy + dy))
        }
    }

    private func resizeSticker(_ i: Int, _ s: Sticker, by magnification: Double) {
        if pinch == nil {
            begin(s)
            pinch = s.eval(ed.pos - s.start).scale
        }
        let base = pinch ?? s.scale
        change(i) { $0.scale = max(0.04, min(1.5, base * magnification)) }
    }

    private func turnSticker(_ i: Int, _ s: Sticker, by degrees: Double) {
        if turn == nil {
            begin(s)
            turn = s.eval(ed.pos - s.start).rot
        }
        var r = (turn ?? 0) + degrees
        if abs(r.truncatingRemainder(dividingBy: 360)) < 4 { r = 0 }
        change(i) { $0.rot = r.rounded() }
    }

    private func drag(_ i: Int, _ s: Sticker) -> some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .global)
            .onChanged { v in
                if pinch != nil || turn != nil { dragLocked = true }
                guard !dragLocked else { return }
                moveSticker(i, s, by: v.translation)
            }
            .onEnded { _ in
                start = nil
                dragLocked = false
                if pinch == nil && turn == nil { ed.setMoving(false) }
                ed.scheduleAutosave()
            }
    }

    private func pinchGesture(_ i: Int, _ s: Sticker) -> some Gesture {
        MagnifyGesture()
            .onChanged { resizeSticker(i, s, by: Double($0.magnification)) }
            .onEnded { _ in
                pinch = nil
                if start == nil && turn == nil { ed.setMoving(false) }
            }
    }

    private func rotateGesture(_ i: Int, _ s: Sticker) -> some Gesture {
        RotateGesture()
            .onChanged { turnSticker(i, s, by: $0.rotation.degrees) }
            .onEnded { _ in
                turn = nil
                if start == nil && pinch == nil { ed.setMoving(false) }
            }
    }
}
