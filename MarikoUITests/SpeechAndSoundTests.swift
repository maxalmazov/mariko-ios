import XCTest

/// Subtitles, speech tools, sound and typing.
@MainActor
final class SpeechAndSoundTests: AppTestCase {
    private var cues: [[String: Any]] { clips.first?["cues"] as? [[String: Any]] ?? [] }

    private func loadSubtitles() throws {
        try open("Субтитры")
        try tap("Загрузить .srt")
        try waitForProject("the lines of the file") { self.cues.count == 3 }
    }

    func testSubtitlesFromAFileAndKeywords() throws {
        try launch(with: ["speech.mp4"], files: ["srt": ["subs.srt"]])
        try loadSubtitles()
        XCTAssertEqual(cues[0]["text"] as? String, "Мы заработали 100 рублей")
        try seek(to: 1)
        screenshot("subtitles")
        try tap("Найти ключевые слова")
        try waitForProject("keywords") { self.cues.allSatisfy { ($0["marks"] as? [Any])?.isEmpty == false } }
        XCTAssertEqual(number((cues[0]["marks"] as? [[String: Any]])?.first, "word"), 2)
        screenshot("keywords")
        app.buttons["Отменить"].tap()
        try waitForProject("undo of the keywords") { self.cues.allSatisfy { ($0["marks"] as? [Any])?.isEmpty ?? true } }
        // By hand: a tap marks the word, an emoji is offered.
        try tap("рублей")
        try waitForProject("a marked word") { self.number((self.cues.first?["marks"] as? [[String: Any]])?.first, "word") == 3 }
        try tap("💰")
        try waitForProject("the emoji") { (self.cues.first?["marks"] as? [[String: Any]])?.first?["emoji"] as? String == "💰" }
        screenshot("emoji")
        // The style of the subtitles.
        try tap("Оформление")
        try tap("Подсветка")
        screenshot("highlight")
    }

    /// While the keyboard is open, the whole field is between the top of the screen and the keyboard.
    private func expectVisible(_ field: XCUIElement, _ what: String, file: StaticString = #filePath, line: UInt = #line) throws {
        try waitFor("the keyboard for \(what)", 30, file: file, line: line) { self.app.keyboards.firstMatch.exists }
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        screenshot("typing-" + what)
        let keyboard = app.keyboards.firstMatch.frame, f = field.frame
        XCTAssertGreaterThan(f.height, 20, what, file: file, line: line)
        XCTAssertLessThanOrEqual(f.maxY, keyboard.minY + 1, "\(what): the field \(f) is under the keyboard \(keyboard)", file: file, line: line)
        XCTAssertGreaterThanOrEqual(f.minY, 0, what, file: file, line: line)
    }

    private func field(_ label: String?) -> XCUIElement {
        for q in [app.textViews, app.textFields] {
            let e = label.map { l in q.matching(NSPredicate(format: "label == %@ OR placeholderValue == %@", l, l)).firstMatch } ?? q.firstMatch
            if e.exists { return e }
        }
        return app.textFields.firstMatch
    }

    func testTypingASubtitle() throws {
        try launch(with: ["speech.mp4"], files: ["srt": ["subs.srt"]])
        try loadSubtitles()
        try seek(to: 1)
        let f = field(nil)
        try reveal(f, "the subtitle field")
        f.tap()
        try expectVisible(f, "subtitle")
        f.typeText(" и ещё немного слов чтобы строка стала длиннее")
        try expectVisible(f, "long-subtitle")
        try waitForProject("the typed text", 90) { (self.cues.first?["text"] as? String ?? "").contains("длиннее") }
    }

    func testTypingATitle() throws {
        try launch(with: ["second.mp4"])
        try open("Текст")
        try tap("Добавить текст")
        try waitForProject("a title") { self.list("titles").count == 1 }
        let f = field("Текст надписи")
        try reveal(f, "the title field")
        f.tap()
        try expectVisible(f, "title")
        // Opening the keyboard is not an edit: Undo takes the title itself away.
        app.buttons["Отменить"].tap()
        try waitForProject("undo of the title") { self.list("titles").isEmpty }
        try tap("Добавить текст")
        try waitForProject("another title") { self.list("titles").count == 1 }
        if !app.keyboards.firstMatch.exists { f.tap() }
        f.typeText("Привет всем")
        try waitForProject("the typed title", 90) { (self.list("titles").first?["text"] as? String ?? "").contains("Привет всем") }
        try expectVisible(f, "typed-title")
        // All of the typing is one step.
        app.buttons["Отменить"].tap()
        try waitForProject("undo of the typing") { (self.list("titles").first?["text"] as? String).map { !$0.contains("Привет") } ?? false }
    }

    func testTypingAnEmoji() throws {
        try launch(with: ["speech.mp4"], files: ["srt": ["subs.srt"]])
        try loadSubtitles()
        try seek(to: 1)
        try tap("рублей")
        let f = field("Другой эмодзи")
        try waitFor("the emoji field") { self.field("Другой эмодзи").exists }
        try reveal(f, "the emoji field")
        f.tap()
        try expectVisible(f, "emoji")
        f.typeText("🎉")
        try waitForProject("the typed emoji", 90) { (self.cues.first?["marks"] as? [[String: Any]])?.first?["emoji"] as? String == "🎉" }
    }

    func testPausesFillersAndTranscript() throws {
        try launch(with: ["speech.mp4"], files: ["srt": ["subs.srt"]])
        let before = number(clips[0], "duration")
        try openMore("Вырезать паузы")
        try tap("Обычные паузы")
        try waitFor("the found pauses", 120) { self.app.buttons["cuts.apply"].exists }
        screenshot("pauses")
        app.buttons["cuts.apply"].tap()
        try waitForProject("a shorter video") { self.clips.reduce(0) { $0 + self.number($1, "duration") } < before - 0.8 }
        screenshot("cut")
        // No frame of the kept speech is lost: the parts go on where the cuts end.
        for (a, b) in zip(clips, clips.dropFirst()) {
            XCTAssertGreaterThan(number(b, "srcStart"), number(a, "srcStart") + number(a, "duration") - 0.001)
        }
        app.buttons["Отменить"].tap()
        try waitForParts(1)
        try loadSubtitles()
        try tap("Расшифровка")
        try tap("заработали")
        screenshot("transcript")
        try tap("Убрать выделенное")
        try waitFor("the review") { self.app.buttons["cuts.apply"].exists }
        app.buttons["cuts.apply"].tap()
        try waitForProject("the word cut out") {
            self.clips.count == 2 && !self.clips.contains { ($0["cues"] as? [[String: Any]] ?? []).contains { ($0["text"] as? String ?? "").contains("заработали") } }
        }
        screenshot("word-cut")
    }

    func testMusicAndSoundProcessing() throws {
        try launch(with: ["speech.mp4"], files: ["audio": ["music.m4a"]])
        try open("Звук")
        try tap("Музыка из файла")
        try waitForProject("the music") { self.list("audios").count == 1 }
        screenshot("music")
        try tap("Обработка звука видео")
        try tap("Выровнять громкость")
        try waitForProject("the processing") { self.number(self.project, "videoFx") == 2 }
        try finishTool()
        try tap("Эквалайзер и шум")
        screenshot("equalizer")
        try setSlider("Сила шумоподавления", to: 0.6)
        try waitForProject("the noise reduction") { self.number(self.project, "videoNoiseReduction") > 0.4 }
        try finishTool()
        try tap("Проверить звук")
        try waitFor("the sound check", 120) { self.app.staticTexts["Проверка звука"].exists || self.text("Проблем не найдено").exists }
        screenshot("sound-check")
        try tap("Закрыть")
        app.buttons["Воспроизвести"].tap()
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        XCTAssertGreaterThan(playhead, 0.5)
        // On a slow machine the short video is over by now.
        if app.buttons["Пауза"].exists { app.buttons["Пауза"].tap() }
    }

    /// Needs the 225 MB model from the internet; without it the test says so and is skipped.
    func testRecognition() throws {
        try launch(with: ["speech.mp4"])
        try open("Субтитры")
        try tap("Создать субтитры по речи")
        try waitFor("the offer of the model") { self.isDialogOpen }
        try answer("Скачать")
        let end = Date().addingTimeInterval(900)
        while Date() < end, cues.isEmpty {
            allowSystemRequests(0.2)
            if !app.staticTexts["Отмена"].exists, !text("GigaAM").exists, !text("реч").exists, text("загруз").exists { break }
            RunLoop.current.run(until: Date().addingTimeInterval(3))
        }
        screenshot("recognized")
        try XCTSkipIf(cues.isEmpty, "The model could not be downloaded or does not run on this simulator")
        let all = cues.compactMap { $0["text"] as? String }.joined(separator: " ").lowercased()
        print("UITEST recognized: \(all)")
        XCTAssertTrue(all.contains("погода") || all.contains("парк"), all)
        // The filler words of the speech can be cut now.
        try openMore("Убрать слова-паразиты")
        screenshot("fillers")
    }
}
