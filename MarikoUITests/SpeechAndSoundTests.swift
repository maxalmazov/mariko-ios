import XCTest

/// Subtitles, speech tools, sound and typing.
@MainActor
final class SpeechAndSoundTests: AppTestCase {
    private var cues: [[String: Any]] { clips.first?["cues"] as? [[String: Any]] ?? [] }

    private func loadSubtitles() throws {
        try openMore("Загрузить .srt", in: "Субтитры")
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

    /// A title is written in its window: lines, a list, the look of the whole text and of its parts.
    func testTypingATitle() throws {
        try launch(with: ["second.mp4"])
        try openLayers()
        app.buttons["action.layer.text"].tap()
        try waitFor("the window") { self.titleField.exists }
        try expectVisible(titleField, "new-title")
        XCTAssertTrue(list("titles").isEmpty, "Nothing is added before the text is written")
        titleField.typeText("Купить\n")
        app.buttons["title.bullets"].tap()
        XCTAssertTrue(app.buttons["title.bullets"].isSelected)
        titleField.typeText("хлеб\nмолоко\n\n")
        // An empty line has ended the list.
        XCTAssertFalse(app.buttons["title.bullets"].isSelected)
        titleField.typeText("и сыр")
        app.buttons["title.italic"].tap()
        app.buttons["title.larger"].tap()
        XCTAssertTrue(app.buttons["title.italic"].isSelected)
        let button = app.buttons["title.done"].frame, keyboard = app.keyboards.firstMatch.frame
        XCTAssertLessThanOrEqual(button.maxY, keyboard.minY + 1, "The main button is under the keyboard")
        try expectVisible(titleField, "written-title")
        app.buttons["title.done"].tap()
        try waitForProject("the title") { self.list("titles").count == 1 }
        let title = list("titles")[0], text = "Купить\n• хлеб\n• молоко\nи сыр"
        XCTAssertEqual(title["text"] as? String, text)
        let runs = ((title["rich"] as? [String: Any])?["runs"] as? [[String: Any]]) ?? []
        XCTAssertTrue(!runs.isEmpty && runs.allSatisfy { ($0["look"] as? [String: Any])?["isItalic"] as? Bool == true })
        try waitFor("the title on the video") { self.app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Надпись: Купить'")).firstMatch.exists }
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        screenshot("title-on-the-video")

        // The same window again: one step of undo for all that is done in it.
        app.buttons["action.text"].tap()
        try write(" и чай")
        try waitForProject("the longer text") { self.list("titles").first?["text"] as? String == text + " и чай" }
        app.buttons["Отменить"].tap()
        try waitForProject("undo of the writing") { self.list("titles").first?["text"] as? String == text }
        app.buttons["Отменить"].tap()
        try waitForProject("undo of the title") { self.list("titles").isEmpty }
        // Closing the window adds nothing.
        try openLayers()
        app.buttons["action.layer.text"].tap()
        try waitFor("the window") { self.titleField.exists }
        app.buttons["Закрыть"].firstMatch.tap()
        try waitFor("the closed window") { !self.titleField.exists }
        XCTAssertTrue(list("titles").isEmpty)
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
        try tap("Монтаж по тексту")
        try tap("заработали")
        screenshot("transcript")
        try tap("Вырезать слова")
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
        // A slow simulator starts the sound several seconds after the tap.
        try waitFor("the playback", 60) { self.playhead > 0.5 }
    }

    /// A song longer than the video: seen whole, heard after the end of the video, cut, shortened, moved, and one piece deleted.
    func testALongSong() throws {
        // The song has 8 seconds, the video 4.
        try launch(with: ["second.mp4"], files: ["audio": ["music.m4a"]])
        try open("Звук")
        try tap("Музыка из файла")
        try waitForProject("the music") { self.list("audios").count == 1 }
        func track(_ i: Int) -> (start: Double, length: Double) {
            let all = list("audios")
            guard all.indices.contains(i) else { return (.nan, .nan) }
            let a = all[i]
            return (number(a, "start"), number(a, "duration"))
        }
        XCTAssertEqual(track(0).length, 8, accuracy: 0.1, "All of the song")
        XCTAssertEqual(list("audios")[0]["loop"] as? Bool, false, "It would end with the video")
        // The video plays to its own end, not on into the song.
        app.buttons["Воспроизвести"].tap()
        try waitFor("the end of the video", 60) { self.playhead > 3.5 && self.app.buttons["Воспроизвести"].exists }
        XCTAssertEqual(playhead, 4, accuracy: 0.15)
        // After the video there is the rest of the song.
        try seek(to: 6)
        screenshot("after-the-video")
        app.buttons["action.split"].tap()
        try waitForProject("two pieces") { self.list("audios").count == 2 }
        XCTAssertEqual(track(0).length + track(1).length, 8, accuracy: 0.1)
        XCTAssertEqual(track(1).start, track(0).length, accuracy: 0.01)
        // Deleting the right piece closed the app before.
        app.buttons["action.delete"].tap()
        try waitForProject("one piece") { self.list("audios").count == 1 }
        XCTAssertEqual(app.state, .runningForeground)
        screenshot("one-piece")
        app.buttons["Отменить"].tap()
        try waitForProject("both pieces") { self.list("audios").count == 2 }

        /// A place on the lane of the sound, which is the last one.
        func place(_ time: Double) -> XCUICoordinate {
            let t = timeline.frame
            return timeline.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: t.width / 2 + CGFloat((time - playhead) * 60), dy: t.height - 18))
        }
        func drag(from time: Double, by seconds: Double) {
            let from = place(time)
            from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: seconds * 60, dy: 0)), withVelocity: 200, thenHoldForDuration: 0.2)
        }
        // The left piece is shortened by its right edge, then moved.
        let cut = track(0).length
        try seek(to: 5)
        place(4.5).tap()
        try waitFor("the actions of the piece") { self.app.buttons["action.split"].exists }
        screenshot("left-piece")
        drag(from: cut, by: -2)
        try waitForProject("a shorter piece") { abs(track(0).length - (cut - 2)) < 0.4 }
        XCTAssertEqual(track(0).start, 0, accuracy: 0.001)
        drag(from: track(0).length - 1, by: 1)
        try waitForProject("a moved piece") { abs(track(0).start - 1) < 0.4 }
        XCTAssertEqual(track(0).length, cut - 2, accuracy: 0.4)
        XCTAssertEqual(track(1).start, cut, accuracy: 0.01, "The other piece stays")
        screenshot("moved-piece")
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
        try openMore("Слова-паразиты")
        screenshot("fillers")
    }
}
