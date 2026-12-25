import Foundation
import Testing
@testable import Mariko

@Suite("Design tokens and themes")
struct DesignTokenTests {
    @Test(arguments: 0..<6)
    func everyThemeIsReadable(theme: Int) {
        let t = Theme.themes[theme]
        // Main text on every background, secondary text on cards, text on accent fills.
        for bg in t[0...2] { #expect(Theme.contrast(t[5], bg) >= 7) }
        #expect(Theme.contrast(t[6], t[2]) >= 4.5)
        #expect(Theme.contrast(Theme.onAccentARGB(theme: theme), t[3]) >= 3)
        // The accent stands out from panels (selected states, icons).
        #expect(Theme.contrast(t[3], t[1]) >= 3)
    }

    @Test func marikoPinkKeepsWhiteText() {
        #expect(Theme.onAccentARGB(theme: 0) == 0xFFFFFFFF)
        #expect(Theme.onAccentARGB(theme: 5) == Theme.themes[5][0])
    }

    @Test func touchTargetsAndTextSizes() {
        #expect(Metrics.touch >= 44)
        #expect(TextSize.caption >= 11)
        #expect(Metrics.radiusSmall < Metrics.radius && Metrics.radius < Metrics.radiusLarge)
    }

    /// Five equal tabs on the narrowest iPhone: every name is whole.
    @Test func toolTabsShowWholeNames() {
        let room = (CGFloat(375) - 12) / 5
        for name in ["Video", "Subtitles", "Sound", "Layers", "Filters"] {
            #expect(TileLayout.fits(localized(name), in: room - 4), "\(localized(name))")
            #expect(!localized(name).contains(" "))
        }
    }

    @Test func buttonsHaveTheSizesOfTheSpec() {
        #expect(PrimaryButton.height == 52 && SecondaryButton.height == 46 && Chip.height == 40 && Segmented.height == 48)
        #expect(ActionTile.minHeight == 64 && Metrics.radiusTile == 14 && Metrics.radius == 16 && Metrics.radiusLarge == 24)
        #expect(Metrics.padding == 14 && Metrics.gap == 8 && PressStyle.pressedOpacity == 0.6 && Metrics.disabledOpacity == 0.4)
        #expect(ToolTabs<Int>.height(compact: true) == 58)
    }
}

@Suite("Action tiles")
struct TileLayoutTests {
    /// Content width of a panel on iPhone SE, 15 and 15 Pro Max.
    private static let widths: [CGFloat] = [375 - 28, 393 - 28, 430 - 28]

    @Test func aLongWordTakesThreeColumns() {
        #expect(TileLayout.columns(for: ["Да", "Нет", "Звук"], width: 347) == 4)
        #expect(TileLayout.columns(for: ["Да", "Стабилизация"], width: 347) == 3)
        #expect(!TileLayout.fits("слово слово слово слово", in: 60))
        #expect(TileLayout.fits("Два слова", in: 60))
    }

    /// Every action of a part is a whole word on every iPhone.
    @Test func noNameOfAnActionIsBroken() {
        let names = ["Split", "Speed %@", "Volume %d%%", "Frame", "Frame: changed", "Filters", "Duplicate", "Delete", "Adjust", "Adjust: on", "Mask", "Mask: on",
                     "Stabilize", "Stabilized", "Zoom the picture", "Zoom: on", "Auto reframe 9:16", "9:16 faces: on", "Cut pauses", "Remove filler words",
                     "Edit by text", "Check the sound", "Move left", "Move right", "Freeze frame", "Transition", "Background", "Background: on", "Dissolve",
                     "List of all subtitles", "Edit all text", "Transcript", "Word highlight shift", "Save .srt", "Load .srt", "Recognize speech again",
                     "Clear all subtitles", "Add", "Join next", "Style", "Start here", "End here", "Chroma key", "Chroma: on", "Music from a file",
                     "Record voice", "Video on top", "Text", "Sticker", "Key here", "Update key", "Remove key", "Remove motion", "Fly in from the left",
                     "Fly in from the right", "Float up", "Zoom in", "Blink", "Window frame", "Frame changed", "Create from speech", "Create again", "Remove"]
        for name in names.map({ NSLocalizedString($0, comment: "") }) {
            for width in Self.widths {
                let n = CGFloat(TileLayout.columns(for: [name], width: width))
                let room = (width - (n - 1) * TileLayout.spacing) / n - 2 * ActionTile.inset
                #expect(TileLayout.fits(name, in: room), "\(name) at \(width)")
            }
        }
    }
}

@Suite("Short screens")
struct TimelineFocusTests {
    @Test func theLaneOfTheOpenPanelStays() {
        #expect(TimelineFocus(panel: nil) == nil)
        #expect(TimelineFocus(panel: .video) == .video && TimelineFocus(panel: .filters) == .video)
        #expect(TimelineFocus(panel: .captions) == .subtitles && TimelineFocus(panel: .style) == .subtitles)
        #expect(TimelineFocus(panel: .sound) == .lane(.audio) && TimelineFocus(panel: .titles) == .lane(.titles))
    }

    @MainActor @Test func layersOfEveryKindBelongToOneTab() {
        let ed = Editor()
        for p in [Panel.layers, .overlay, .titles, .stickers] {
            ed.panel = p
            #expect(ed.openTab == .layers)
            ed.toggleTool(.layers)
            #expect(ed.panel == nil, "a second tap closes the panel")
        }
        ed.panel = .style
        #expect(ed.openTab == .captions)
    }
}

@Suite("Export presets")
struct ExportPresetTests {
    @Test func presetsUseExistingSettings() {
        #expect(ExportPreset.all.count == 3)
        for p in ExportPreset.all {
            #expect((0..<4).contains(p.quality))
            #expect((0..<3).contains(p.fps))
            #expect(Exporter.compressionNames.indices.contains(p.compression))
            #expect(localized(p.name) != p.name)
            #expect(localized(p.note) != p.note)
        }
    }

    @Test func presetsDiffer() {
        let all = ExportPreset.all
        #expect(Set(all.map(\.quality)).count == 3)
        // Small size really is the smallest, high quality the largest.
        let size = CGSize(width: 1080, height: 1920)
        let bytes = all.map { Exporter.estimatedBytes(size: size, fps: 30, compression: $0.compression, duration: 10) }
        #expect(bytes[2] < bytes[0] && bytes[0] < bytes[1])
    }
}
