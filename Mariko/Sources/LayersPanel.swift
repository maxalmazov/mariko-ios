import SwiftUI

/// The tab "Layers": what can be put over the video. Each tile leads to the panel of its kind.
struct LayersPanel: View {
    @ObservedObject var ed: Editor

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            MText(localized("What to put over the video"), size: TextSize.secondary, color: Theme.text2)
            ActionGrid(actions: [
                tile("overlay", "ic_overlay", "Video on top", ed.project.overlays.count, .overlay),
                tile("text", "ic_title", "Text", ed.project.titles.count, .titles),
                tile("sticker", "ic_sticker", "Sticker", ed.project.stickers.count, .stickers),
            ])
            MText(localized("A layer can also be chosen on the video or on the timeline."), size: TextSize.secondary, color: Theme.text2)
        }
    }

    private func tile(_ id: String, _ icon: String, _ name: String, _ count: Int, _ panel: Panel) -> ContextAction {
        ContextAction(id: "layer." + id, icon: icon, label: localized(name) + (count > 0 ? " · \(count)" : "")) { ed.panel = panel }
    }
}
