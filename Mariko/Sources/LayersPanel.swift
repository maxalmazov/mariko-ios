import PhotosUI
import SwiftUI

/// Everything that lies over the video, in one list: what it is and when it is seen.
struct LayerInfo: Identifiable, Equatable {
    let layer: LayerRef
    let name: String
    let start: Double
    let end: Double

    var id: LayerRef { layer }
}

extension Editor {
    /// Windows, titles and stickers by the time they start; those that start together stay in the order they lie in.
    var layers: [LayerInfo] {
        let windows = project.overlays.enumerated().map { i, o in LayerInfo(layer: .window(i), name: windowTitle(i), start: o.start, end: o.end) }
        let titles = project.titles.map { LayerInfo(layer: .title($0.id), name: "«" + $0.text.replacingOccurrences(of: "\n", with: " ") + "»", start: $0.start, end: $0.end) }
        let stickers = project.stickers.map { LayerInfo(layer: .sticker($0.id), name: StickerStore.kind($0.key), start: $0.start, end: $0.end) }
        return (windows + titles + stickers).enumerated().sorted { ($0.element.start, $0.offset) < ($1.element.start, $1.offset) }.map(\.element)
    }

    /// The selected layer, if it is still in the project.
    var openLayer: LayerRef? {
        switch selectedLayer {
        case .window(let i): return project.overlays.indices.contains(i) ? selectedLayer : nil
        case .title(let id): return project.titles.contains { $0.id == id } ? selectedLayer : nil
        case .sticker(let id): return project.stickers.contains { $0.id == id } ? selectedLayer : nil
        case .subtitle, nil: return nil
        }
    }

    /// The page of layers shows this layer.
    func isOpen(_ layer: LayerRef) -> Bool { panel == .layers && selectedLayer == layer }

    /// The selected window over the video (index in `project.overlays`).
    var selectedOverlay: Int? {
        get { if case .window(let i) = selectedLayer { return i } else { return nil } }
        set { change(selection: newValue.map { .window($0) }, wasSet: selectedOverlay != nil) }
    }

    var selectedTitle: UUID? {
        get { if case .title(let id) = selectedLayer { return id } else { return nil } }
        set { change(selection: newValue.map { .title($0) }, wasSet: selectedTitle != nil) }
    }

    var selectedSticker: UUID? {
        get { if case .sticker(let id) = selectedLayer { return id } else { return nil } }
        set { change(selection: newValue.map { .sticker($0) }, wasSet: selectedSticker != nil) }
    }

    /// Taking away the selection of one kind leaves a selected layer of another kind.
    private func change(selection layer: LayerRef?, wasSet: Bool) {
        if layer != nil || wasSet, selectedLayer != layer { selectedLayer = layer }
    }

    /// Selects a layer of the list and moves the playhead into it.
    func show(_ layer: LayerInfo) {
        if pos < layer.start || pos >= layer.end { seek(to: layer.start + min(0.05, (layer.end - layer.start) / 2)) }
        openLayer(layer.layer)
    }

    /// "Video 1", "Photo 2": videos and photos are counted apart.
    func windowName(_ i: Int) -> String {
        guard let o = project.overlays[safe: i] else { return "" }
        let n = project.overlays[...i].filter { $0.isPhoto == o.isPhoto }.count
        return o.isPhoto ? localized("Photo %d", n) : localized("Video %d", n)
    }

    /// The name with that of the file, when the file has one of its own.
    private func windowTitle(_ i: Int) -> String {
        let o = project.overlays[i], name = windowName(i)
        let isGiven = o.name.isEmpty || o.name == localized("Window") || o.isPhoto && o.name.hasPrefix(localized("Photo"))
        return isGiven ? name : name + " · " + o.name
    }
}

/// The page of all layers: what can be added, and the list; or the selected layer with its actions; or the library of stickers.
struct LayersPanel: View {
    @ObservedObject var ed: Editor
    let onPickVideo: () -> Void

    /// Title of the page, for the header of the panel.
    static func title(_ ed: Editor) -> String {
        if ed.isStickerLibraryOpen { return localized("Sticker") }
        switch ed.openLayer {
        case .window(let i): return localized(ed.project.overlays[i].isPhoto ? "Photo on top" : "Video on top")
        case .title: return localized("Text")
        case .sticker: return localized("Sticker")
        case .subtitle, nil: return localized("Layers")
        }
    }

    /// An inner page has a way back to the list.
    static func isInnerPage(_ ed: Editor) -> Bool { ed.isStickerLibraryOpen || ed.openLayer != nil }

    var body: some View {
        if ed.isStickerLibraryOpen {
            StickerLibrary(ed: ed)
        } else {
            switch ed.openLayer {
            case .window(let i): WindowPanel(ed: ed, index: i)
            case .title: TitlePanel(ed: ed)
            case .sticker: StickerPanel(ed: ed)
            case .subtitle, nil: LayerList(ed: ed, onPickVideo: onPickVideo)
            }
        }
    }
}

private struct LayerList: View {
    @ObservedObject var ed: Editor
    let onPickVideo: () -> Void
    @State private var photos: [PhotosPickerItem] = []
    @State private var isGalleryOpen = false
    @State private var areFilesOpen = false

    var body: some View {
        let layers = ed.layers
        VStack(alignment: .leading, spacing: Metrics.gap) {
            MText(localized("What to put over the video"), size: TextSize.secondary, color: Theme.text2)
            ActionGrid(actions: [
                ContextAction(id: "layer.overlay", icon: "ic_overlay", label: localized("Video on top")) { if ed.hasVideoForLayer() { onPickVideo() } },
                ContextAction(id: "layer.photo", icon: "ic_photo", label: localized("Photo on top")) { if ed.hasVideoForLayer() { choosePhoto() } },
                ContextAction(id: "layer.text", icon: "ic_title", label: localized("Text")) { ed.addTitle() },
                ContextAction(id: "layer.sticker", icon: "ic_sticker", label: localized("Sticker")) { ed.isStickerLibraryOpen = true },
            ])
            if layers.isEmpty {
                MText(localized("No layers yet. A new one appears at the playhead."), size: TextSize.secondary, color: Theme.text2)
            } else {
                SectionLabel(text: localized("In the project")).padding(.top, 4)
                ForEach(layers) { layer in
                    ListRow(title: layer.name, subtitle: TimeFmt.tenths(layer.start) + " – " + TimeFmt.tenths(layer.end)) { ed.show(layer) } leading: {
                        LayerPicture(ed: ed, layer: layer.layer)
                    }
                    .accessibilityIdentifier("layer.row")
                }
            }
        }
        .photosPicker(isPresented: $isGalleryOpen, selection: $photos, maxSelectionCount: 10, matching: .images)
        .onChange(of: photos) { _, items in
            guard !items.isEmpty else { return }
            ed.addPhotoOverlays(items)
            photos = []
        }
        .fileImporter(isPresented: $areFilesOpen, allowedContentTypes: [.image], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { ed.addPhotoOverlayFiles(urls) }
        }
    }

    private func choosePhoto() {
        ed.sheet = ActionSheetContent(title: localized("Photo over the video"), actions: [
            SheetAction(icon: "ic_photo", title: localized("From the gallery")) { isGalleryOpen = true },
            SheetAction(icon: "ic_folder", title: localized("From files")) {
                #if DEBUG
                if let urls = DebugMedia.files(.photo) {
                    ed.addPhotoOverlayFiles(urls)
                    return
                }
                #endif
                areFilesOpen = true
            },
        ])
    }
}

/// A small picture of a layer, or the icon of its kind.
private struct LayerPicture: View {
    @ObservedObject var ed: Editor
    @ObservedObject private var film = FilmStrip.shared
    let layer: LayerRef

    init(ed: Editor, layer: LayerRef) {
        _ed = ObservedObject(wrappedValue: ed)
        self.layer = layer
    }

    var body: some View {
        content.frame(width: 44, height: 32).accessibilityHidden(true)
    }

    @ViewBuilder private var content: some View {
        switch layer {
        case .window(let i):
            if let o = ed.project.overlays[safe: i], let image = film.frame(file: o.file, url: o.url, seconds: o.isPhoto ? 0 : o.srcStart + min(0.5, o.srcSpan / 2)) {
                Image(decorative: image, scale: 1).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 4))
            } else {
                MIcon(name: "ic_overlay", size: 22)
            }
        case .sticker(let id):
            if let s = ed.project.stickers.first(where: { $0.id == id }) { StickerThumb(key: s.key, size: 32) }
        case .title, .subtitle: MIcon(name: "ic_title", size: 22)
        }
    }
}
