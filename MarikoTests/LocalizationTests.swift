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
        #expect(AppInfo.guide.count == 21)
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

    @Test func overlayToolIsCalledNalozhenie() {
        #expect(localized("Overlay") == "\u{41D}\u{430}\u{43B}\u{43E}\u{436}\u{435}\u{43D}\u{438}\u{435}")
        // The old name of the tool ("Поверх" as a label) appears nowhere.
        let old = "\u{41F}\u{43E}\u{432}\u{435}\u{440}\u{445}"
        #expect(!allRussianTexts.contains { $0.contains(old) })
    }

    @Test func noGenericMoreLabels() {
        // "Ещё" as a menu label: at the start of a text or as «Ещё».
        let more = "\u{415}\u{449}\u{451}"
        #expect(!allRussianTexts.contains { $0.hasPrefix(more) || $0.contains("\u{AB}" + more + "\u{BB}") })
        #expect(!allRussianTexts.isEmpty)
    }
}
