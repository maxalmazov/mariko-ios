import XCTest

/// Finished files, minimizing, conversion and projects.
@MainActor
final class ExportAndProjectTests: AppTestCase {
    /// Every frame of the source once, in order. The numbers in the pictures have ten bits.
    private func expectAllFrames(_ v: FinishedVideo, count: Int, file: StaticString = #filePath, line: UInt = #line) {
        let wrong = v.codes.enumerated().filter { $0.element != $0.offset % 1024 }.map { "\($0.offset)→\($0.element.map(String.init) ?? "?")" }
        XCTAssertTrue(wrong.isEmpty, "\(wrong.count) wrong frames: \(wrong.prefix(12).joined(separator: " "))", file: file, line: line)
        XCTAssertEqual(v.codes.count, count, accuracy: 1, file: file, line: line)
        for (a, b) in zip(v.times, v.times.dropFirst()) { XCTAssertEqual(b - a, 1.0 / 30, accuracy: 0.002, file: file, line: line) }
    }

    func testExportInEveryMode() async throws {
        try launch(with: ["second.mp4"], files: ["srt": ["subs.srt"]])
        try open("Субтитры")
        try tap("Загрузить .srt")
        try waitForProject("the lines") { (self.clips.first?["cues"] as? [Any])?.count ?? 0 >= 2 }

        let plain = try export(["720p", "30 к/с", "H.264", "Нет субтитров"], name: "h264")
        var v = try await FinishedVideo.read(plain)
        XCTAssertEqual(v.codec, "avc1")
        XCTAssertEqual(v.size, CGSize(width: 1280, height: 720))
        XCTAssertFalse(v.hasSubtitleTrack)
        expectAllFrames(v, count: 120)
        XCTAssertGreaterThan(v.loudness.first ?? 0, 0.01)

        let track = try export(["720p", "H.264", "Отдельной дорожкой"], name: "track")
        v = try await FinishedVideo.read(track)
        XCTAssertTrue(v.hasSubtitleTrack)
        expectAllFrames(v, count: 120)

        if app.buttons["editor.export"].exists {
            app.buttons["editor.export"].tap()
            let hevc = find("HEVC")
            try reveal(hevc, "HEVC")
            let can = hevc.isEnabled
            try tap("Отмена")
            if can {
                v = try await FinishedVideo.read(try export(["720p", "HEVC", "Впечатать в видео"], name: "hevc"))
                XCTAssertEqual(v.codec, "hvc1")
                expectAllFrames(v, count: 120)
            } else {
                print("UITEST skipped HEVC: this simulator cannot encode it")
            }
        }
        // Another shape: the landscape picture in the middle of a vertical frame.
        let vertical = try export(["720p", "H.264", "9:16", "Нет субтитров"], name: "vertical")
        v = try await FinishedVideo.read(vertical, picture: FrameCode.inVerticalFrame)
        XCTAssertEqual(v.size.width / v.size.height, 9.0 / 16, accuracy: 0.01)
        expectAllFrames(v, count: 120)
    }

    func testQuickCheck() throws {
        try launch(with: ["second.mp4"])
        app.buttons["editor.export"].tap()
        app.buttons["export.check"].tap()
        try waitFor("the draft", 300) { self.text("Проверка (черновое").exists }
        // The draft plays by itself.
        try waitFor("the picture of the draft", 20) {
            guard let image = XCUIScreen.main.screenshot().image.cgImage, let p = Pixels(image) else { return false }
            return stride(from: 0.3, through: 0.7, by: 0.05).contains { p.brightness(at: CGPoint(x: 0.5, y: $0)) > 40 }
        }
        screenshot("draft")
        try tap("Закрыть")
        XCTAssertTrue(app.buttons["editor.export"].waitForExistence(timeout: 10))
    }

    func testMinimizingAndContinuing() async throws {
        try launch(with: ["long.mp4"])
        app.buttons["editor.export"].tap()
        for o in ["720p", "30 к/с", "H.264"] { try tap(o) }
        app.buttons["export.save"].tap()
        // Segments are ten seconds long: at least one is ready.
        try waitFor("the first segments", 600) {
            let done = self.app.staticTexts.matching(NSPredicate(format: "label ENDSWITH %@", "%")).allElementsBoundByIndex
                .compactMap { Int($0.label.dropLast()) }.max() ?? 0
            return done >= 15
        }
        screenshot("exporting")
        XCUIDevice.shared.press(.home)
        RunLoop.current.run(until: Date().addingTimeInterval(4))
        app.activate()
        try waitFor("the offer to continue") { self.app.alerts.firstMatch.exists }
        screenshot("continue")
        app.alerts.firstMatch.buttons["Продолжить"].tap()
        let v = try await FinishedVideo.read(try finishedFile("continued", seconds: 900))
        expectAllFrames(v, count: 2700)
        XCTAssertEqual(v.duration, 90, accuracy: 0.1)
    }

    func testConversionOfProRes() async throws {
        try launch(with: ["prores.mov"])
        screenshot("converted")
        XCTAssertEqual(number(clips[0], "duration"), 3, accuracy: 0.1)
        try seek(to: 1)
        try expectPreview(Int(playhead * 30))
        let v = try await FinishedVideo.read(try export(["720p", "30 к/с", "H.264"], name: "prores"))
        expectAllFrames(v, count: 90)
    }

    func testTurnedHEVC() throws {
        try launch(with: ["turned_hevc.mp4"])
        XCTAssertGreaterThan(number(clips[0], "dispH"), number(clips[0], "dispW"))
        screenshot("turned")
    }

    func testProjectsAndRestart() throws {
        try launch(with: ["speech.mp4"])
        try seek(to: 2)
        try open("Видео")
        try tap("Разрезать")
        try waitForParts(2)
        let first = project["id"] as? String
        // The app is killed in the middle of the work: the project opens again.
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        app.terminate()
        launch(reset: false, files: ["video": ["second.mp4"]])
        try open("Видео")
        try waitFor("the restored project") { self.text("Часть 2 из 2").exists || self.text("Часть 1 из 2").exists }
        screenshot("restored")
        closePanel()

        app.buttons["editor.projects"].tap()
        screenshot("projects")
        try tap("Новый проект")
        try tap("Выбрать видео из галереи")
        try tap("Из «Файлов»")
        try waitForParts(1)
        XCTAssertNotEqual(project["id"] as? String, first)
        app.buttons["editor.projects"].tap()
        let actions = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Действия с проектом'"))
        try waitFor("two projects") { actions.count == 2 }
        screenshot("two-projects")
        actions.element(boundBy: 1).tap()
        try tap("Переименовать")
        let name = app.alerts.textFields.firstMatch
        try waitFor("the name field") { name.exists }
        name.typeText(" старый")
        app.alerts.buttons["Сохранить"].tap()
        actions.element(boundBy: 0).tap()
        try tap("Удалить")
        app.alerts.buttons["Удалить"].tap()
        try waitFor("one project") { actions.count == 1 }
        screenshot("one-project")
    }
}
