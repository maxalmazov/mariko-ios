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

    @Test func toolTabsKeepTheLongestLabelReadable() {
        // "Наложение" at 12 pt needs about 60 pt.
        #expect(ToolTabs<Int>.minWidth >= 64)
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
