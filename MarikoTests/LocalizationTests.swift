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
        #expect(AppInfo.guide.count == 12)
        #expect(AppInfo.license.contains("FFmpeg"))
    }
}
