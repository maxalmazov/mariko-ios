import XCTest

/// The look of the main screen by docs/design.md, and the pictures shared with the Android version.
@MainActor
final class DesignTests: AppTestCase {
    private static let tabs = ["ic_video", "ic_text", "ic_music", "ic_layers", "ic_filter"]

    private func checkTabs(file: StaticString = #filePath, line: UInt = #line) {
        let frames = Self.tabs.map { app.buttons["tool." + $0].frame }
        for (name, f) in zip(Self.tabs, frames) {
            XCTAssertTrue(app.frame.insetBy(dx: -1, dy: -1).contains(f), "\(name) is outside the screen: \(f)", file: file, line: line)
            XCTAssertEqual(f.width, frames[0].width, accuracy: 1, name, file: file, line: line)
            XCTAssertGreaterThanOrEqual(f.height, 44, name, file: file, line: line)
        }
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'tool.'")).count, 5, file: file, line: line)
    }

    /// No button goes past a side of the screen. A row of five or more tiles scrolls sideways and shows a part of the next one.
    private func checkButtons(_ place: String, file: StaticString = #filePath, line: UInt = #line) {
        let frames = app.buttons.allElementsBoundByIndex.filter(\.isHittable).map { (label: $0.label, frame: $0.frame) }
        for b in frames where frames.filter({ abs($0.frame.minY - b.frame.minY) < 1 }).count < 5 {
            XCTAssertGreaterThanOrEqual(b.frame.minX, -1, "\(place): \(b.label) \(b.frame)", file: file, line: line)
            XCTAssertLessThanOrEqual(b.frame.maxX, app.frame.maxX + 1, "\(place): \(b.label) \(b.frame)", file: file, line: line)
        }
    }

    /// The video is drawn a moment after it has been added.
    private func waitForPicture() throws {
        try waitFor("the picture", 60) {
            guard let image = self.stage.screenshot().image.cgImage, let p = Pixels(image) else { return false }
            return [0.15, 0.3, 0.7, 0.85].contains { p.brightness(at: CGPoint(x: $0, y: 0.2)) > 40 }
        }
        RunLoop.current.run(until: Date().addingTimeInterval(2))
    }

    func testMainScreen() throws {
        try launch(with: ["speech.mp4"], files: ["srt": ["subs.srt"], "audio": ["music.m4a"]])
        try waitForPicture()
        checkTabs()
        designShot("01-main")
        XCTAssertEqual(app.buttons["editor.format"].value as? String, "Авто")
        XCTAssertEqual(app.buttons["editor.format"].label, "Формат кадра")

        for tool in ["Видео", "Субтитры", "Звук", "Слои", "Фильтры"] {
            try open(tool)
            checkTabs()
            checkButtons(tool)
            XCTAssertGreaterThanOrEqual(stage.frame.width * 9 / 16, 130, "The video is too small with the panel «\(tool)»: \(stage.frame)")
            screenshot("panel-" + tool)
            if tool == "Видео" { designShot("03-video") }
            if tool == "Фильтры" { designShot("17-filters") }
        }
        // A second tap closes the panel.
        app.buttons["tool.ic_filter"].tap()
        try waitFor("the closed panel") { !self.app.buttons["panel.done"].exists }

        try open("Видео")
        try tap("Другие действия")
        designShot("04-video-more")
        checkButtons("the other actions")
        try tap("Закрыть")

        app.buttons["Вид таймлайна"].tap()
        designShot("18-timeline-view")
        try tap("Закрыть")

        try open("Звук")
        designShot("10-sound")
        try tap("Музыка из файла")
        try waitForProject("the music") { self.list("audios").count == 1 }
        designShot("11-sound-selected")
    }

    func testSubtitleScreens() throws {
        try launch(with: ["speech.mp4"], files: ["srt": ["subs.srt"]])
        try open("Субтитры")
        try tap("Загрузить .srt")
        try waitForProject("the lines") { (self.clips.first?["cues"] as? [Any])?.count == 3 }
        // The message lies at the top of the video, over no button.
        designShot("22-message")
        closePanel()
        try seek(to: 1)
        try open("Субтитры")
        designShot("07-subtitles")
        let field = app.textFields.firstMatch.exists ? app.textFields.firstMatch : app.textViews.firstMatch
        field.tap()
        try waitFor("the keyboard") { self.app.keyboards.firstMatch.exists }
        designShot("08-subtitles-typing")
        closePanel()
        try open("Субтитры")
        try tap("Оформление")
        designShot("09-subtitle-style")
        try tap("Текст и время")
        try tap("Расшифровка")
        try tap("заработали")
        designShot("24-transcript")
        try tap("Закрыть")
        try openMore("Вырезать паузы")
        try tap("Обычные паузы")
        try waitFor("the pauses", 120) { self.app.buttons["cuts.apply"].exists }
        designShot("23-pauses")
        try tap("Отмена")
    }

    func testEmptyScreenAndThemes() throws {
        launch()
        try waitFor("the empty screen") { self.find("Выбрать видео из галереи").exists }
        checkTabs()
        designShot("02-main-empty")
        for (theme, name) in [("3", "forest"), ("5", "creamy")] {
            try launch(with: ["speech.mp4"], extra: ["-app.theme", theme])
            try waitForPicture()
            designShot("01-main-" + name)
            try open("Видео")
            designShot("03-video-" + name)
        }
    }
}
