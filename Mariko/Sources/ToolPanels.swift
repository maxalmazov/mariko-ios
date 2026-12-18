import AVFoundation
import CoreImage
import PhotosUI
import SwiftUI

// MARK: - Video

struct VideoPanel: View {
    @ObservedObject var ed: Editor
    let onPickVideo: () -> Void
    @State private var cropOpen = false
    @State private var fillers: FillerChoice?
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var photoFilesOpen = false
    @State private var reframeOpen = false
    @State private var clipVolumeOpen = false
    @State private var speedCurveOpen = false
    @State private var effect: ClipEffect?

    private enum ClipEffect: String, Identifiable {
        case color, mask, stabilize
        var id: String { rawValue }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let i = ed.selectedClipIndex, ed.project.clips[i].isPhoto {
                let c = ed.project.clips[i]
                let transTitle = i == 0 ? localized("Appearance") : localized("Transition before the part")
                PhotoControls(ed: ed, clip: c, index: i, cropOpen: $cropOpen, onEffect: { effect = ClipEffect(rawValue: $0) }) {
                    transitionSheet(c, title: transTitle)
                }
                addPhotoRow
            } else if let i = ed.selectedClipIndex {
                let c = ed.project.clips[i]
                ContextBar(title: localized("Part %d of %d", i + 1, ed.project.clips.count) + " · " + TimeFmt.clock(c.duration)
                           + " · \(Int(c.effW))×\(Int(c.effH))" + (c.hasCrop ? " " + localized("(frame cropped)") : "")
                           + (c.hasAudio ? "" : " · " + localized("no sound")),
                           actions: videoActions(c, i))
                ActionChip(icon: "ic_list", label: localized("More: frame, transitions, cut pauses…")) { moreSheet(c, i) }
                    .padding(.top, 2)
                ActionChip(icon: "ic_add", label: localized("Add video"), action: onPickVideo)
                MText(localized("Drag the edges of the selected part on the timeline to trim its start and end."), size: 12, color: Theme.text2)
                    .padding(.top, 4)
                addPhotoRow
            } else {
                MText(localized("No video yet."), size: 14, color: Theme.text2)
                ActionChip(icon: "ic_add", label: localized("Choose from the gallery"), action: onPickVideo)
                addPhotoRow
            }
        }
        .sheet(isPresented: $reframeOpen) { ReframeSheet(ed: ed) }
        .sheet(isPresented: $clipVolumeOpen) { ClipVolumeSheet(ed: ed) }
        .sheet(isPresented: $speedCurveOpen) { SpeedCurveSheet(ed: ed) }
        .sheet(item: $effect) { e in
            switch e {
            case .color: ColorSheet(ed: ed, target: .clip)
            case .mask: MaskSheet(ed: ed, target: .clip)
            case .stabilize: StabilizeSheet(ed: ed)
            }
        }
        .onChange(of: photoItems) { _, items in
            guard !items.isEmpty else { return }
            ed.addPhotos(items)
            photoItems = []
        }
        .fileImporter(isPresented: $photoFilesOpen, allowedContentTypes: [.image], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { ed.addPhotoFiles(urls) }
        }
        .fullScreenCover(isPresented: $cropOpen) { CropScreen(ed: ed) }
        .sheet(item: $fillers) { FillerSheet(ed: ed, choice: $0) }
    }

    /// Photos from the gallery or from Files, added after the current part.
    private var addPhotoRow: some View {
        HStack(spacing: 8) {
            PhotosPicker(selection: $photoItems, maxSelectionCount: 20, matching: .images) {
                ChipLabel(icon: "ic_add", label: localized("Add photo"))
            }
            .accessibilityLabel(localized("Add photos from the gallery"))
            ActionChip(icon: "ic_list", label: localized("Photo from Files")) { photoFilesOpen = true }
                .accessibilityLabel(localized("Add photos from Files"))
        }
    }

    /// Constant speeds first; the curve editor is one step further.
    private func speedSheet(_ cur: Double) {
        let curved = ed.selectedClipIndex.map { ed.project.clips[$0].speedCurve.count >= 2 } ?? false
        ed.sheet = ActionSheetContent(title: localized("Speed"), actions: SpeedFmt.values.map { v in
            SheetAction(icon: "ic_speed", title: SpeedFmt.label(v),
                        subtitle: v < 1 ? localized("Slow motion") : v > 1 ? localized("Fast forward") : localized("Normal"),
                        selected: !curved && abs(v - cur) < 0.01) {
                if curved { ed.setSpeedCurve([]) }
                ed.setSpeed(v)
            }
        } + [
            SheetAction(icon: "ic_speed", title: localized("Speed curve…"), subtitle: curved ? localized("On") : localized("Faster and slower inside the part"),
                        selected: curved) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { speedCurveOpen = true }
            },
        ])
    }

    /// The contextual actions of a video part, most used first.
    private func videoActions(_ c: Clip, _ i: Int) -> [ContextAction] {
        let transTitle = i == 0 ? localized("Appearance") : localized("Transition before the part")
        return [
            ContextAction(id: "split", icon: "ic_cut", label: localized("Split")) { ed.splitClip() },
            ContextAction(id: "speed", icon: "ic_speed", label: localized("Speed %@", SpeedFmt.label(c.speed))) { speedSheet(c.speed) },
            ContextAction(id: "volume", icon: "ic_volume", label: localized("Volume %d%%", Int(c.volPct)), enabled: c.hasAudio) {
                clipVolumeOpen = true
            },
            ContextAction(id: "duplicate", icon: "ic_overlay", label: localized("Duplicate")) { ed.duplicateClip() },
            ContextAction(id: "frame", icon: "ic_crop", label: localized("Frame")) { cropOpen = true },
            ContextAction(id: "filters", icon: "ic_filter", label: localized("Filters")) { ed.panel = .filters },
            ContextAction(id: "color", icon: "ic_filter", label: localized("Adjust")) { effect = .color },
            ContextAction(id: "stabilize", icon: "ic_video", label: localized(c.stabilization.isEmpty ? "Stabilize" : "Stabilized")) {
                effect = .stabilize
            },
            ContextAction(id: "mask", icon: "ic_crop", label: localized("Mask")) { effect = .mask },
            ContextAction(id: "transition", icon: "ic_video", label: localized("Transition")) { transitionSheet(c, title: transTitle) },
            ContextAction(id: "freeze", icon: "ic_pause", label: localized("Freeze frame")) { ed.freezeFrame() },
            ContextAction(id: "fillers", icon: "ic_text", label: localized("Fillers")) { fillers = ed.fillerChoice() },
            ContextAction(id: "delete", icon: "ic_delete", label: localized("Delete"), danger: true) { ed.deleteClip() },
        ]
    }

    private func moreSheet(_ c: Clip, _ i: Int) {
        let transTitle = i == 0 ? localized("Appearance") : localized("Transition before the part")
        ed.sheet = ActionSheetContent(title: localized("Video"), actions: [
            SheetAction(icon: "ic_crop", title: localized("Crop the frame"),
                        subtitle: c.hasCrop ? localized("The frame is changed") : localized("Show only part of the frame")) { cropOpen = true },
            SheetAction(icon: "ic_video", title: transTitle, subtitle: localized("Now: %@", localized(Transitions.names[c.trans]))) {
                transitionSheet(c, title: transTitle)
            },
            SheetAction(icon: "ic_crop", title: localized("Auto reframe 9:16"),
                        subtitle: c.reframeOn ? localized("On: the frame follows faces") : localized("Follow faces in a vertical frame")) { reframeOpen = true },
            SheetAction(icon: "ic_cut", title: localized("Cut pauses"), subtitle: localized("Found by sound, shows how much goes away")) { pausesSheet() },
            SheetAction(icon: "ic_back", title: localized("Move left")) { ed.moveClip(-1) },
            SheetAction(icon: "ic_forward", title: localized("Move right")) { ed.moveClip(1) },
        ])
    }

    private func transitionSheet(_ c: Clip, title: String) {
        ed.sheet = ActionSheetContent(title: title, actions: Transitions.names.indices.map { k in
            SheetAction(icon: "ic_video", title: localized(Transitions.names[k]), selected: k == c.trans) {
                if k == 0 {
                    ed.setTransition(0)
                    return
                }
                ed.sheet = ActionSheetContent(title: localized("Length"), actions: Transitions.lengths.indices.map { q in
                    SheetAction(icon: "ic_speed", title: localized(Transitions.lengthNames[q]),
                                selected: abs(Transitions.lengths[q] - c.transDur) < 0.01 && c.trans == k) {
                        ed.setTransition(k, length: Transitions.lengths[q])
                    }
                })
            }
        })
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
        NavigationStack {
            List {
                ForEach(choice.words, id: \.self) { w in
                    let weak = SmartCut.isWeak(w)
                    Toggle(isOn: Binding(get: { on.contains(w) }, set: { v in if v { on.insert(w) } else { on.remove(w) } })) {
                        VStack(alignment: .leading, spacing: 2) {
                            MText(w == SmartCut.hesitation ? localized(w) : "«\(w)»", size: 15, bold: true)
                            MText(localized("%d times", choice.counts[w] ?? 0) + (weak ? " · " + localized("often needed by meaning") : ""),
                                  size: 12, color: Theme.text2)
                        }
                    }
                    .tint(Theme.accent)
                    .listRowBackground(Theme.surface)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.bg)
            .navigationTitle(localized("Which words to remove?"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(localized("Cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(localized("Next")) {
                        dismiss()
                        if !on.isEmpty { ed.prepareFillerCuts(on) }
                    }
                }
            }
            .safeAreaInset(edge: .top) {
                if choice.words.contains(where: SmartCut.isWeak) {
                    MText(localized("Check the words marked \"by meaning\" yourself."), size: 12, color: Theme.text2).padding(.horizontal, 16)
                }
            }
        }
        .preferredColorScheme(.dark)
        .onAppear { on = Set(choice.words.filter { !SmartCut.isWeak($0) }) }
    }
}

// MARK: - Frame crop

/// What the frame screen crops: the part under the playhead or a window over the video.
enum CropTarget {
    case clip
    case overlay(Int)
}

struct CropScreen: View {
    @ObservedObject var ed: Editor
    var target: CropTarget = .clip
    @Environment(\.dismiss) private var dismiss
    @State private var frame: UIImage?
    @State private var rect: [Double] = [0, 0, 1, 1]
    @State private var lock: Double = 0
    @State private var all = false
    @State private var dragStart: [Double]?

    /// The video being cropped: its file, frame size, current crop and the source time to show.
    private struct Source {
        let url: URL
        let dispW: Double
        let dispH: Double
        let crop: [Double]
        let time: Double
        let sharedFileParts: Int
        var isPhoto = false
    }

    private var clip: Source? {
        switch target {
        case .clip:
            guard let i = ed.selectedClipIndex else { return nil }
            let c = ed.project.clips[i]
            return Source(url: c.url, dispW: c.dispW, dispH: c.dispH, crop: [c.cropL, c.cropT, c.cropR, c.cropB],
                          time: c.timeMap.source(local: ed.pos - ed.offset(of: i)),
                          sharedFileParts: ed.project.clips.filter { $0.file == c.file }.count, isPhoto: c.isPhoto)
        case .overlay(let i):
            guard let o = ed.project.overlays[safe: i] else { return nil }
            return Source(url: o.url, dispW: o.dispW, dispH: o.dispH, crop: [o.cropL, o.cropT, o.cropR, o.cropB],
                          time: o.srcStart + max(0, min(o.duration, ed.pos - o.start)) * o.speed, sharedFileParts: 1)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                IconButton(icon: "ic_close") { dismiss() }
                MText(localized("Frame"), size: 18, bold: true)
                Spacer()
            }
            .padding(.leading, 4)
            .frame(height: 56)
            GeometryReader { geo in
                if let c = clip {
                    let aspect = c.dispW / max(1, c.dispH)
                    let fit = geo.size.width / max(1, geo.size.height) > aspect
                        ? CGSize(width: geo.size.height * aspect, height: geo.size.height)
                        : CGSize(width: geo.size.width, height: geo.size.width / aspect)
                    ZStack(alignment: .topLeading) {
                        if let frame {
                            Image(uiImage: frame).resizable().frame(width: fit.width, height: fit.height)
                        } else {
                            Color.black.frame(width: fit.width, height: fit.height)
                        }
                        cropOverlay(size: fit)
                    }
                    .frame(width: fit.width, height: fit.height)
                    .position(x: geo.size.width / 2, y: geo.size.height / 2)
                }
            }
            .padding(16)
            VStack(alignment: .leading, spacing: 8) {
                MText(localized("Drag the corners and sides of the frame, or move it whole. Proportions can be locked:"), size: 12, color: Theme.text2)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        let names = [localized("Free"), localized("As is"), "9:16", "1:1", "4:5", "16:9", localized("Reset")]
                        let vals: [Double] = [0, (clip?.dispW ?? 1) / max(1, clip?.dispH ?? 1), 9.0 / 16, 1, 0.8, 16.0 / 9, -1]
                        ForEach(names.indices, id: \.self) { k in
                            Chip(label: names[k], selected: vals[k] >= 0 && abs(lock - vals[k]) < 0.001 && k > 0) {
                                if vals[k] < 0 {
                                    rect = [0, 0, 1, 1]
                                    lock = 0
                                } else {
                                    lock = vals[k]
                                    applyLock()
                                }
                            }
                        }
                    }
                }
                if let c = clip, c.sharedFileParts > 1 {
                    Chip(label: localized("For all parts of this video"), selected: all) { all.toggle() }
                }
                PrimaryButton(label: localized("Done"), height: 46, fullWidth: true) {
                    switch target {
                    case .clip: ed.setCrop(rect, all: all)
                    case .overlay(let i): ed.updateOverlay(i) { o in
                        o.cropL = rect[0]
                        o.cropT = rect[1]
                        o.cropR = rect[2]
                        o.cropB = rect[3]
                    }
                    }
                    dismiss()
                }
                .padding(.top, 4)
            }
            .padding(14)
        }
        .background(Theme.bg.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .onAppear(perform: load)
    }

    private func load() {
        guard let c = clip else { return }
        rect = c.crop
        all = c.sharedFileParts > 1
        let t = c.time
        Task {
            if c.isPhoto {
                let url = c.url
                if let img = await Task.detached(operation: { PhotoCache.decode(url, maxSide: 1280) }).value {
                    frame = UIImage(cgImage: img)
                }
                return
            }
            let gen = AVAssetImageGenerator(asset: AVURLAsset(url: c.url))
            gen.appliesPreferredTrackTransform = true
            gen.maximumSize = CGSize(width: 1280, height: 1280)
            gen.requestedTimeToleranceBefore = .zero
            gen.requestedTimeToleranceAfter = .zero
            if let img = try? await gen.image(at: CMTime(seconds: t, preferredTimescale: 600)).image {
                frame = UIImage(cgImage: img)
            }
        }
    }

    /// Keeps the crop at the locked aspect (in frame pixels), centered on the current crop.
    private func applyLock() {
        guard lock > 0, let c = clip else { return }
        let fw = c.dispW, fh = c.dispH
        var w = (rect[2] - rect[0]) * fw, h = (rect[3] - rect[1]) * fh
        if w / h > lock { w = h * lock } else { h = w / lock }
        if w > fw { w = fw; h = w / lock }
        if h > fh { h = fh; w = h * lock }
        let cx = (rect[0] + rect[2]) / 2 * fw, cy = (rect[1] + rect[3]) / 2 * fh
        let l = max(0, min(fw - w, cx - w / 2)), t = max(0, min(fh - h, cy - h / 2))
        rect = [l / fw, t / fh, (l + w) / fw, (t + h) / fh]
    }

    private func cropOverlay(size: CGSize) -> some View {
        let r = CGRect(x: rect[0] * size.width, y: rect[1] * size.height,
                       width: (rect[2] - rect[0]) * size.width, height: (rect[3] - rect[1]) * size.height)
        return ZStack(alignment: .topLeading) {
            // Darken outside the crop.
            Path { p in
                p.addRect(CGRect(origin: .zero, size: size))
                p.addRect(r)
            }
            .fill(Color.black.opacity(0.55), style: FillStyle(eoFill: true))
            Rectangle()
                .stroke(Color.white, lineWidth: 2)
                .frame(width: r.width, height: r.height)
                .offset(x: r.minX, y: r.minY)
                .contentShape(Rectangle())
                .gesture(drag(size: size, edges: [true, true, true, true]))
            ForEach(0..<4, id: \.self) { k in
                let left = k == 0 || k == 3, top = k < 2
                Circle()
                    .fill(Theme.accent)
                    .frame(width: 22, height: 22)
                    .overlay(Circle().stroke(Color.white, lineWidth: 2))
                    .offset(x: (left ? r.minX : r.maxX) - 11, y: (top ? r.minY : r.maxY) - 11)
                    .gesture(drag(size: size, edges: [left, top, !left, !top]))
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
    }

    /// edges: which of left, top, right, bottom move. All four means moving the whole frame.
    private func drag(size: CGSize, edges: [Bool]) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { v in
                if dragStart == nil { dragStart = rect }
                guard let s = dragStart else { return }
                let dx = Double(v.translation.width / size.width), dy = Double(v.translation.height / size.height)
                var n = s
                let minSize = 0.08
                if edges.allSatisfy({ $0 }) {
                    let w = s[2] - s[0], h = s[3] - s[1]
                    let l = max(0, min(1 - w, s[0] + dx)), t = max(0, min(1 - h, s[1] + dy))
                    n = [l, t, l + w, t + h]
                } else {
                    if edges[0] { n[0] = max(0, min(s[2] - minSize, s[0] + dx)) }
                    if edges[1] { n[1] = max(0, min(s[3] - minSize, s[1] + dy)) }
                    if edges[2] { n[2] = min(1, max(s[0] + minSize, s[2] + dx)) }
                    if edges[3] { n[3] = min(1, max(s[1] + minSize, s[3] + dy)) }
                    if lock > 0, let c = clip {
                        // Keep proportions: the height follows the width.
                        let w = (n[2] - n[0]) * c.dispW
                        let h = w / lock / c.dispH
                        if edges[1] { n[1] = max(0, n[3] - h) } else { n[3] = min(1, n[1] + h) }
                    }
                }
                rect = n
            }
            .onEnded { _ in dragStart = nil }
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

    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                ZStack {
                    RoundedRectangle(cornerRadius: 14).fill(selected ? Theme.accent : Theme.surface2)
                    if Filters.isStyle(id) {
                        Text(verbatim: Filters.styleIcons[id - Filters.styleBase]).font(.system(size: 26))
                    } else if let img = id == 0 ? image : preview {
                        Image(decorative: img, scale: 1)
                            .resizable()
                            .scaledToFill()
                            .frame(width: selected ? 52 : 58, height: selected ? 52 : 58)
                            .clipShape(RoundedRectangle(cornerRadius: selected ? 11 : 14))
                    }
                }
                .frame(width: 58, height: 58)
                MText(localized(Filters.name(id)), size: 11, color: selected ? Theme.text : Theme.text2, bold: selected)
                    .lineLimit(1)
                    .frame(width: 66)
            }
        }
        .buttonStyle(PressStyle())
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
                          size: 11, color: Theme.text2)
                }
            } else {
                MText(localized("Add a video first."), size: 14, color: Theme.text2)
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
    @State private var cropOpen = false
    @State private var effect: OverlayEffect?

    private enum OverlayEffect: String, Identifiable {
        case color, chroma, mask
        var id: String { rawValue }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if ed.project.overlays.isEmpty {
                MText(localized("Add a second video in a small window over the main one: a reaction, a face in the corner, an insert. You can move it, change its shape and size, trim, split and apply filters."),
                      size: 13, color: Theme.text2)
                PrimaryButton(label: localized("Add a video from the gallery"), height: 46, fullWidth: true, action: onPick)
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
        .sheet(item: $effect) { e in
            if let i = current {
                switch e {
                case .color: ColorSheet(ed: ed, target: .overlay(i))
                case .chroma: ChromaSheet(ed: ed, index: i)
                case .mask: MaskSheet(ed: ed, target: .overlay(i))
                }
            }
        }
        .fullScreenCover(isPresented: $cropOpen) {
            if let i = current { CropScreen(ed: ed, target: .overlay(i)) }
        }
    }

    @ViewBuilder private func overlayMotion(_ i: Int, _ o: OverlayItem) -> some View {
        let t = ed.pos - o.start
        SectionLabel(text: localized("Window motion"))
        HStack(spacing: 8) {
            BigAction(icon: "ic_add", label: o.hasKey(near: t) ? localized("Update key") : localized("Key here")) { ed.setOverlayKey(i) }
            if o.hasKey(near: t) {
                BigAction(icon: "ic_close", label: localized("Remove key"), danger: true) { ed.removeOverlayKey(i) }
            }
            if !o.keys.isEmpty {
                BigAction(icon: "ic_delete", label: localized("Remove motion"), danger: true) { ed.clearOverlayMotion(i) }
            }
        }
        MText(o.keys.isEmpty
              ? localized("Set a key, move further in time and move the window: it travels between the keys by itself.")
              : localized("Keys: %d. Move, resize or turn the window at any moment: a key is created by itself.", o.keys.count),
              size: 11, color: Theme.text2)
        TileGrid(columns: 3) {
            let names = [localized("Fly in from the left"), localized("Fly in from the right"), localized("Float up"), localized("Zoom in"), localized("Blink")]
            let icons = ["ic_forward", "ic_back", "ic_up", "ic_add", "ic_overlay"]
            ForEach(names.indices, id: \.self) { k in
                Tile(icon: icons[k], label: names[k]) { ed.overlayMotionPreset(i, kind: k) }
            }
        }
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

    private func fmt(_ v: Double) -> String { String(format: "%.2f", v).replacingOccurrences(of: ".", with: ",") + " " + localized("s") }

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
              size: 12, color: Theme.text2)
        ContextBar(title: localized("Window %d", i + 1), actions: [
            ContextAction(id: "split", icon: "ic_cut", label: localized("Split")) { ed.splitOverlay(i) },
            ContextAction(id: "start", icon: "ic_back", label: localized("Start here")) {
                ed.updateOverlay(i) { $0.start = min(ed.pos, max(0, ed.total - 0.2)) }
            },
            ContextAction(id: "color", icon: "ic_filter", label: localized("Adjust")) { effect = .color },
            ContextAction(id: "chroma", icon: "ic_style", label: localized(o.chroma.on ? "Chroma: on" : "Chroma key")) { effect = .chroma },
            ContextAction(id: "mask", icon: "ic_crop", label: localized("Mask")) { effect = .mask },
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
        MText(localized("Drag the window on the video with a finger; pinch to resize, turn with two fingers."), size: 11, color: Theme.text2)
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
        HStack(spacing: 8) {
            BigAction(icon: "ic_speed", label: localized("Speed %@", SpeedFmt.label(o.speed))) {
                ed.sheet = ActionSheetContent(title: localized("Window speed"), actions: SpeedFmt.values.map { v in
                    SheetAction(icon: "ic_speed", title: v == 1 ? localized("Normal speed") : SpeedFmt.label(v),
                                selected: abs(o.speed - v) < 0.001) { ed.setOverlaySpeed(i, v) }
                })
            }
            BigAction(icon: "ic_crop", label: o.hasCrop ? localized("Frame changed") : localized("Window frame")) { cropOpen = true }
        }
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
    let index: Int
    @Binding var cropOpen: Bool
    var onEffect: (String) -> Void = { _ in }
    let onTransition: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            MText(localized("Photo, part %d of %d", index + 1, ed.project.clips.count) + " · " + TimeFmt.clock(clip.duration)
                  + " · \(Int(clip.effW))×\(Int(clip.effH))", size: 13, color: Theme.text2)
            ContextBar(title: localized("Photo"), actions: [
                ContextAction(id: "split", icon: "ic_cut", label: localized("Split")) { ed.splitClip() },
                ContextAction(id: "duplicate", icon: "ic_overlay", label: localized("Duplicate")) { ed.duplicateClip() },
                ContextAction(id: "frame", icon: "ic_crop", label: localized("Frame")) { cropOpen = true },
                ContextAction(id: "filters", icon: "ic_filter", label: localized("Filters")) { ed.panel = .filters },
                ContextAction(id: "color", icon: "ic_filter", label: localized("Adjust")) { onEffect("color") },
                ContextAction(id: "mask", icon: "ic_crop", label: localized("Mask")) { onEffect("mask") },
                ContextAction(id: "delete", icon: "ic_delete", label: localized("Delete"), danger: true) { ed.deleteClip() },
            ])
            PhotoLengthSliders(ed: ed, clip: clip).id(clip.id)
            MText(localized("Fit"), size: 13, color: Theme.text2)
            HStack(spacing: 8) {
                Chip(label: localized("Fill the frame"), selected: clip.photoFill) { ed.updatePhoto { $0.photoFill = true } }
                Chip(label: localized("Whole photo"), selected: !clip.photoFill) { ed.updatePhoto { $0.photoFill = false } }
            }
            MText(localized("Motion"), size: 13, color: Theme.text2)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(PhotoMotion.names.indices, id: \.self) { k in
                        Chip(label: localized(PhotoMotion.names[k]), selected: clip.photoMotion == k) {
                            ed.setPhotoMotion(k, duration: clip.photoMotionDuration)
                        }
                    }
                }
            }
            HStack(spacing: 8) {
                ActionChip(icon: "ic_video", label: localized("Transition: %@", localized(Transitions.names[clip.trans])), action: onTransition)
                IconButton(icon: "ic_back", label: localized("Move left")) { ed.moveClip(-1) }
                IconButton(icon: "ic_forward", label: localized("Move right")) { ed.moveClip(1) }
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
                      format: { localized("%@ s", String(format: "%.1f", $0)) }) {
                ed.setPhotoDuration(length)
                motion = min(motion, length)
            }
            .accessibilityLabel(localized("Photo duration"))
            if clip.photoMotion != 0 {
                SliderRow(title: localized("Motion length"), range: 0.5...max(1, clip.duration), step: 0.5, value: $motion,
                          format: { localized("%@ s", String(format: "%.1f", $0)) }) {
                    ed.setPhotoMotion(clip.photoMotion, duration: motion)
                }
                .accessibilityLabel(localized("Motion length"))
            }
        }
    }
}
