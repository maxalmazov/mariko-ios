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
        stickerTab = 0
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
        selectedSticker = nil
        stickerTab = 1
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

struct StickersPanel: View {
    @ObservedObject var ed: Editor
    @State private var picking = false
    @State private var pickItem: PhotosPickerItem?
    @State private var fileImport = false
    @State private var size: Double = 25
    @State private var alpha: Double = 100

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let i = ed.stickerIndex {
                Segmented(names: [localized("Settings"), localized("Library")], selected: ed.stickerTab) { ed.stickerTab = $0 }
                if ed.stickerTab == 1 { library } else { settings(i) }
            } else {
                library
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
        .onAppear(perform: sync)
        .onChange(of: ed.selectedSticker) { _, _ in sync() }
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

    private func sync() {
        guard let i = ed.stickerIndex else { return }
        size = ed.project.stickers[i].scale * 100
        alpha = ed.project.stickers[i].alpha * 100
    }

    private var library: some View {
        let packs = StickerStore.packNames.count
        return VStack(alignment: .leading, spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(0...packs, id: \.self) { k in
                        Chip(label: k < packs ? StickerStore.packNames[k] : localized("Mine / GIF"), selected: k == ed.stickerPack, size: 14, height: 38) {
                            ed.stickerPack = k
                        }
                    }
                }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 6) {
                    if ed.stickerPack < packs {
                        ForEach(StickerStore.pack(ed.stickerPack), id: \.self) { key in cell(key) }
                    } else {
                        Menu {
                            Button(localized("From the gallery")) { picking = true }
                            Button(localized("From files")) {
                                #if DEBUG
                                if let url = DebugMedia.files(.sticker)?.first {
                                    addPicture(from: url)
                                    return
                                }
                                #endif
                                fileImport = true
                            }
                        } label: {
                            Text(verbatim: "+")
                                .font(AppFont.semibold(28))
                                .foregroundStyle(Theme.onAccent)
                                .frame(width: 64, height: 64)
                                .background(RoundedRectangle(cornerRadius: Metrics.radiusSmall + 2).fill(Theme.accent))
                        }
                        ForEach(StickerStore.mine(), id: \.self) { key in cell(key) }
                    }
                }
                .padding(.vertical, 4)
            }
            if ed.stickerPack == packs {
                MText(localized("Tap \"+\": add your own picture (PNG, WebP, JPG) or an animated GIF from the gallery or files. They are kept in the app and work offline."),
                      size: 12, color: Theme.text2)
            }
            MText(localized("Tap a sticker to put it in the frame. Then \"Settings\" opens."), size: 12, color: Theme.text2)
        }
    }

    private func cell(_ key: String) -> some View {
        Button {
            ed.addSticker(key)
        } label: {
            StickerThumb(key: key, size: key.hasPrefix("t:") ? 120 : 56)
                .padding(4)
                .frame(width: key.hasPrefix("t:") ? 128 : 64, height: 64)
                .background(RoundedRectangle(cornerRadius: Metrics.radiusSmall + 2).fill(Theme.surface2))
        }
        .buttonStyle(PressStyle())
    }

    @ViewBuilder private func settings(_ i: Int) -> some View {
        let st = ed.project.stickers[i]
        HStack(spacing: 12) {
            StickerThumb(key: st.key, size: 64).frame(width: 64, height: 64)
            VStack(alignment: .leading, spacing: 2) {
                MText(StickerStore.kind(st.key), size: 16, bold: true)
                MText(localized("On the video from %@ to %@", TimeFmt.precise(st.start), TimeFmt.precise(st.end)), size: 12, color: Theme.text2)
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: Metrics.radius).fill(Theme.surface2))
        ContextBar(title: StickerStore.kind(st.key), actions: [
            ContextAction(id: "start", icon: "ic_back", label: localized("Start here")) {
                ed.updateSticker { s in
                    let len = s.end - s.start
                    s.start = ed.pos
                    s.end = max(s.end, ed.pos + 0.3)
                    if s.end - s.start < 0.3 { s.end = s.start + len }
                }
            },
            ContextAction(id: "end", icon: "ic_forward", label: localized("End here")) {
                if ed.pos <= st.start + 0.2 {
                    ed.showToast(localized("Put the playhead to the right of the sticker start"))
                } else {
                    ed.updateSticker { $0.end = ed.pos }
                }
            },
            ContextAction(id: "duplicate", icon: "ic_overlay", label: localized("Duplicate")) { ed.duplicateSticker() },
            ContextAction(id: "delete", icon: "ic_delete", label: localized("Delete"), danger: true) { ed.deleteSticker() },
        ])
        if !StickerStore.isAnimated(st.key) {
            Button {
                ed.sheet = ActionSheetContent(title: localized("Sticker animation"), actions: StickerStore.animNames.indices.map { k in
                    SheetAction(icon: "ic_sticker", title: StickerStore.animNames[k], selected: k == st.anim) { ed.updateSticker { $0.anim = k } }
                })
            } label: {
                HStack(spacing: 14) {
                    MIcon(name: "ic_sticker", size: 24, tint: Theme.accent)
                    VStack(alignment: .leading, spacing: 2) {
                        MText(localized("Animation"), size: 15, bold: true)
                        MText(StickerStore.animNames.indices.contains(st.anim) ? StickerStore.animNames[st.anim] : "", size: 12, color: Theme.text2)
                    }
                    Spacer(minLength: 0)
                    MIcon(name: "ic_forward", size: 20, tint: Theme.text2)
                }
                .padding(.horizontal, 14)
                .frame(minHeight: 60)
                .background(RoundedRectangle(cornerRadius: Metrics.radius).fill(Theme.surface2))
            }
            .buttonStyle(PressStyle())
        } else {
            MText(st.key.hasPrefix("a:") ? localized("The animation is built in and loops while the sticker is visible.")
                  : localized("The GIF loops while the sticker is visible."), size: 12, color: Theme.text2)
        }
        SliderRow(title: localized("Size"), range: 4...100, value: $size, format: { "\(Int($0))%" }) {
            ed.updateSticker { s in
                s.scale = size / 100
                if !s.keys.isEmpty { s.setKey(ed.pos - s.start) }
            }
        }
        SliderRow(title: localized("Opacity"), range: 10...100, value: $alpha, format: { "\(Int($0))%" }) {
            ed.updateSticker { s in
                s.alpha = alpha / 100
                if !s.keys.isEmpty { s.setKey(ed.pos - s.start) }
            }
        }
        motion(st)
    }

    @ViewBuilder private func motion(_ st: Sticker) -> some View {
        let tl = ed.pos - st.start
        let inside = ed.pos >= st.start && ed.pos < st.end
        SectionLabel(text: localized("Motion"))
        HStack(spacing: 8) {
            BigAction(icon: "ic_add", label: st.hasKey(near: tl) ? localized("Update key") : localized("Key here")) {
                if !inside {
                    ed.showToast(localized("Put the playhead where the sticker is visible"))
                } else {
                    ed.updateSticker { s in
                        s.applyEval(tl)
                        s.setKey(tl)
                    }
                }
            }
            if st.hasKey(near: tl) {
                BigAction(icon: "ic_close", label: localized("Remove key"), danger: true) { ed.updateSticker { $0.removeKey(near: tl) } }
            }
            if !st.keys.isEmpty {
                BigAction(icon: "ic_delete", label: localized("Remove motion"), danger: true) { ed.updateSticker { $0.keys.removeAll() } }
            }
        }
        MText(st.keys.isEmpty
              ? localized("Set a key in one place, move further in time, move the sticker: a second key appears, and the sticker travels between them by itself.")
              : localized("Keys: %d. Move, resize or change opacity at any moment: a key is created by itself.", st.keys.count),
              size: 11, color: Theme.text2)
        MText(localized("Ready-made motions"), size: 12, color: Theme.text2).padding(.top, 4)
        TileGrid(columns: 3) {
            let names = [localized("Fly in from the left"), localized("Fly in from the right"), localized("Float up"), localized("Zoom in"), localized("Blink")]
            let icons = ["ic_forward", "ic_back", "ic_up", "ic_add", "ic_sticker"]
            ForEach(names.indices, id: \.self) { k in
                Tile(icon: icons[k], label: names[k]) { ed.motionPreset(k) }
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

    var body: some View {
        ZStack {
            ForEach(ed.project.stickers.indices.filter { ed.pos >= ed.project.stickers[$0].start && ed.pos < ed.project.stickers[$0].end }, id: \.self) { i in
                item(i)
            }
        }
        .frame(width: size.width, height: size.height)
        .id(gifsReady)
        .onReceive(NotificationCenter.default.publisher(for: GifStore.notificationName).receive(on: RunLoop.main)) { _ in gifsReady += 1 }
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
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(ed.panel == .stickers && ed.selectedSticker == s.id ? Theme.accent : .clear,
                                                                   style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])))
                .opacity(st.alpha)
                .rotationEffect(.degrees(st.rot + a.rot))
                .contentShape(Rectangle())
                .gesture(drag(i, s).simultaneously(with: pinchGesture(i, s)).simultaneously(with: rotateGesture(i, s)))
                .onTapGesture {
                    ed.pause()
                    ed.selectedSticker = s.id
                    ed.stickerTab = 0
                    ed.panel = .stickers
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
        ed.pause()
        ed.pushUndo()
        ed.selectedSticker = s.id
    }

    private func drag(_ i: Int, _ s: Sticker) -> some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .global)
            .onChanged { v in
                if pinch != nil || turn != nil { dragLocked = true }
                guard !dragLocked else { return }
                if start == nil {
                    begin(s)
                    start = s.eval(ed.pos - s.start)
                }
                guard let b = start else { return }
                change(i) { x in
                    let dx = Double(v.translation.width / size.width), dy = Double(v.translation.height / size.height)
                    x.cx = max(-0.2, min(1.2, b.cx + dx))
                    x.cy = max(-0.2, min(1.2, b.cy + dy))
                }
            }
            .onEnded { _ in
                start = nil
                dragLocked = false
                ed.scheduleAutosave()
            }
    }

    private func pinchGesture(_ i: Int, _ s: Sticker) -> some Gesture {
        MagnifyGesture()
            .onChanged { v in
                if pinch == nil {
                    if start == nil { begin(s) }
                    pinch = s.eval(ed.pos - s.start).scale
                }
                let base = pinch ?? s.scale
                let m = Double(v.magnification)
                change(i) { $0.scale = max(0.04, min(1.5, base * m)) }
            }
            .onEnded { _ in pinch = nil }
    }

    private func rotateGesture(_ i: Int, _ s: Sticker) -> some Gesture {
        RotateGesture()
            .onChanged { v in
                if turn == nil { turn = s.eval(ed.pos - s.start).rot }
                var r = (turn ?? 0) + v.rotation.degrees
                if abs(r.truncatingRemainder(dividingBy: 360)) < 4 { r = 0 }
                change(i) { $0.rot = r.rounded() }
            }
            .onEnded { _ in turn = nil }
    }
}
