import SwiftUI
import Testing
@testable import Mariko

/// Renders the main screens at three iPhone widths and two themes into PNG files for a visual review.
/// Runs only when CI sets SCREENS_DIR; the PNGs are uploaded as the "screens" artifact.
@MainActor
@Suite("Screenshots", .serialized)
struct ScreenshotTests {
    private static let dir = ProcessInfo.processInfo.environment["SCREENS_DIR"].map { URL(fileURLWithPath: $0) }
    /// iPhone SE / mini, iPhone 15, iPhone 15 Pro Max.
    private static let sizes: [(String, CGSize)] = [("se", CGSize(width: 320, height: 568)), ("std", CGSize(width: 393, height: 852)),
                                                    ("max", CGSize(width: 430, height: 932))]
    private static let themes = [0, 5]

    private func save<V: View>(_ view: V, name: String, size: CGSize) {
        guard let dir = Self.dir else { return }
        let r = ImageRenderer(content: view.frame(width: size.width, height: size.height).environment(\.colorScheme, .dark))
        r.scale = 2
        if let img = r.uiImage, let png = img.pngData() {
            try? png.write(to: dir.appendingPathComponent(name + ".png"))
        }
    }

    private func withTheme(_ t: Int, _ body: () -> Void) {
        let old = UserDefaults.standard.integer(forKey: Theme.themeKey)
        UserDefaults.standard.set(t, forKey: Theme.themeKey)
        body()
        UserDefaults.standard.set(old, forKey: Theme.themeKey)
    }

    /// An editor with a project of two parts, subtitles, a title and no music.
    private func editor(panel: Panel?) -> Editor {
        let ed = Editor()
        var p = TestMedia.project(file: "a.mp4", duration: 8)
        p.name = "A rather long project name that should be cut off neatly"
        p.clips[0].cues = [Cue(start: 0.5, end: 2, text: "hello there", wordStarts: [0.5, 1.1],
                               marks: [WordMark(word: 1, emoji: "\u{1F525}")]),
                           Cue(start: 3, end: 4.5, text: "umm second line", wordStarts: [3, 3.5, 4])]
        var photo = PhotoImporter.makeClip(file: "p.jpg", name: "P", size: CGSize(width: 400, height: 300))
        photo.duration = 3
        p.clips.append(photo)
        p.titles = [TextTitle(text: "Title", start: 1, end: 4)]
        ed.project = p
        ed.panel = panel
        return ed
    }

    @Test func editorScreens() {
        guard Self.dir != nil else { return }
        let panels: [(String, Panel?)] = [("closed", nil), ("video", .video), ("captions", .captions), ("sound", .sound),
                                          ("overlay", .overlay), ("text", .titles)]
        for t in Self.themes {
            withTheme(t) {
                for (sn, size) in Self.sizes {
                    for (pn, panel) in panels where t == 0 || pn == "video" {
                        save(EditorView(editor: self.editor(panel: panel)), name: "editor-\(pn)-\(sn)-theme\(t)", size: size)
                    }
                }
            }
        }
    }

    @Test func sheets() {
        guard Self.dir != nil else { return }
        for t in Self.themes {
            withTheme(t) {
                for (sn, size) in Self.sizes {
                    let ed = editor(panel: nil)
                    save(ExportSheet(ed: ed), name: "export-\(sn)-theme\(t)", size: size)
                    let c = ed.project.clips[0]
                    save(MoreActionsSheet(groups: PartActionLayout.more(isPhoto: c.isPhoto).map { g in
                        (title: g.group.title, actions: g.actions.map { ContextAction(id: $0.rawValue, icon: "ic_cut", label: $0.rawValue) {} })
                    }), name: "more-\(sn)-theme\(t)", size: size)
                    save(TourCard(ed: ed, index: 0), name: "tour-\(sn)-theme\(t)", size: size)
                    ed.project.clips[0].zoomKeys = [ZoomKey(t: 0, zoom: 1), ZoomKey(t: 1, zoom: 1.4)]
                    save(ZoomSheet(ed: ed), name: "zoom-\(sn)-theme\(t)", size: size)
                    save(ProjectsView(ed: ed), name: "projects-\(sn)-theme\(t)", size: size)
                    save(TimelineOptionsSheet(ed: ed), name: "timeline-options-\(sn)-theme\(t)", size: size)
                }
            }
        }
    }

    @Test func toolTabsAtEveryWidth() {
        guard Self.dir != nil else { return }
        let items = ["Video", "Subtitles", "Sound", "Overlay", "Stickers", "Text", "Filters"].enumerated().map {
            ToolTabs<Int>.Item(id: $0.offset, icon: "ic_video", label: localized($0.element))
        }
        for (sn, size) in Self.sizes {
            save(ToolTabs(items: items, selected: 3, compact: false) { _ in }.background(Theme.bg),
                 name: "tooltabs-\(sn)", size: CGSize(width: size.width, height: 70))
        }
    }
}
