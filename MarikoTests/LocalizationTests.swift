import Foundation
import Testing
@testable import Mariko

@Suite("Localization")
struct LocalizationTests {
    @Test func interfaceIsRussian() {
        #expect(localized("Cancel") == "Отмена")
        #expect(localized("Stickers") != "Stickers")
    }

    @Test func formatsUseRussianLocale() {
        #expect(localized("Version %@ (build %@)", "1.0.4", "7") == "Версия 1.0.4 (сборка 7)")
    }

    @Test func guideAndLicenseAreBundled() {
        #expect(AppInfo.guide.count == 22)
        #expect(AppInfo.license.contains("FFmpeg"))
    }

    /// Every Russian interface text, including the guide.
    private var allRussianTexts: [String] {
        var out: [String] = []
        if let url = Bundle.main.url(forResource: "Localizable", withExtension: "strings", subdirectory: nil, localization: "ru"),
           let dict = NSDictionary(contentsOf: url) as? [String: String] {
            out += dict.values
        }
        out += AppInfo.guide.flatMap { [$0.title, $0.body] }
        return out
    }

    @Test func aVideoOverTheMainOneIsNamedInOneWay() {
        #expect(localized("Video on top") == "\u{412}\u{438}\u{434}\u{435}\u{43E}" && localized("Photo on top") == "\u{424}\u{43E}\u{442}\u{43E}")
        // The old name of the tool ("Поверх" as a label) appears nowhere.
        let old = "\u{41F}\u{43E}\u{432}\u{435}\u{440}\u{445}"
        #expect(!allRussianTexts.contains { $0.contains(old) })
    }

    /// The Video tab hides its less used actions behind three dots; no label is as vague as "More".
    @Test func noLabelSaysMore() {
        let more = "\u{415}\u{449}\u{451}"
        #expect(allRussianTexts.filter { $0.hasPrefix(more) }.isEmpty)
        #expect(localized("Other actions") == "\u{414}\u{440}\u{443}\u{433}\u{438}\u{435} \u{434}\u{435}\u{439}\u{441}\u{442}\u{432}\u{438}\u{44F}")
    }
}
