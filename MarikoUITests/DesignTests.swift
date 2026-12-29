import XCTest

/// The look of the main screen by docs/design.md, and the pictures shared with the Android version.
@MainActor
final class DesignTests: AppTestCase {
    private static let tabs = ["ic_video", "ic_text", "ic_music", "ic_layers", "ic_filter"]

    private func checkTabs(file: StaticString = #filePath, line: UInt = #line) {
        // The system zooms the app in when it starts.
        settle(app.buttons["tool.ic_video"])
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
        try openMore("Загрузить .srt", in: "Субтитры")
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
        try tap("Монтаж по тексту")
        try tap("заработали")
        designShot("24-transcript")
        try tap("Закрыть")
        try openMore("Вырезать паузы")
        try tap("Обычные паузы")
        try waitFor("the pauses", 120) { self.app.buttons["cuts.apply"].exists }
        designShot("23-pauses")
        try tap("Отмена")
    }

    private func waitForStage(_ what: String, _ fits: @escaping (Pixels) -> Bool) throws {
        try waitFor(what, 60) { self.stage.screenshot().image.cgImage.flatMap(Pixels.init).map(fits) ?? false }
    }

    /// Takes a picture while a finger is on the screen: when it touches is not known, so of several ones the most different is kept.
    private func shot(_ name: String, during press: () -> Void) {
        let places: [CGPoint] = (0..<120).map { (n: Int) -> CGPoint in
            CGPoint(x: 0.05 + 0.1 * Double(n % 10), y: 0.04 + 0.08 * Double(n / 10))
        }
        func look(_ s: XCUIScreenshot) -> [Double] {
            guard let image = s.image.cgImage, let p = Pixels(image) else { return places.map { _ in 0 } }
            return places.map { Double(p.brightness(at: $0)) }
        }
        let before: [Double] = look(XCUIScreen.main.screenshot())
        func difference(_ s: XCUIScreenshot) -> Double {
            var sum = 0.0
            for (now, then) in zip(look(s), before) { sum += abs(now - then) }
            return sum
        }
        var shots: [XCUIScreenshot] = []
        let timer = Timer(timeInterval: 0.7, repeats: true) { _ in MainActor.assumeIsolated { shots.append(XCUIScreen.main.screenshot()) } }
        RunLoop.main.add(timer, forMode: .common)
        press()
        timer.invalidate()
        let best = shots.max { difference($0) < difference($1) }
        XCTAssertNotNil(best, "No picture was taken in time: \(name)")
        if let best { designShot(name, of: best) }
    }

    /// What every mode leaves of the screen for the picture.
    func testModes() throws {
        try launch(with: ["speech.mp4"], files: ["overlay": ["green.mp4"]])
        try waitForPicture()
        app.buttons["editor.format"].tap()
        try tap("9:16")
        // The paused video takes the new shape by itself, with bars.
        try waitForStage("the video with bars") { $0.brightness(at: CGPoint(x: 0.5, y: 0.08)) < 20 && $0.brightness(at: CGPoint(x: 0.5, y: 0.4)) > 30 }
        designShot("31-small-window")
        XCTAssertLessThanOrEqual(stage.frame.maxY, app.frame.height * 0.62, "A window lies over the video")
        try closeWindow()
        try open("Видео")
        try tap("Скорость")
        designShot("05-speed")
        try closeWindow()

        let open = stage.frame.height
        app.buttons["panel.handle"].tap()
        designShot("33-panel-folded")
        XCTAssertGreaterThan(stage.frame.height, open * 1.5)
        checkTabs()
        app.buttons["panel.handle"].tap()
        try waitFor("the panel") { abs(self.stage.frame.height - open) < 1 }

        try openMore("Маска")
        try waitForFocusMode()
        try tap("Эллипс")
        try waitForStage("the masked video") { $0.brightness(at: CGPoint(x: 0.04, y: 0.42)) < 20 && $0.brightness(at: CGPoint(x: 0.96, y: 0.58)) < 20 }
        designShot("06-mask")
        XCTAssertGreaterThanOrEqual(stage.frame.height, app.frame.height * 0.6)
        app.buttons["focus.close"].tap()
        try openMore("Приближение")
        try waitForFocusMode()
        stage.pinch(withScale: 1.6, velocity: 1)
        designShot("28-zoom")
        XCTAssertGreaterThanOrEqual(stage.frame.height, app.frame.height * 0.6)
        app.buttons["focus.close"].tap()
        try tap("Кадр")
        try waitForFocusMode()
        try tap("1:1")
        designShot("29-frame")
        app.buttons["focus.close"].tap()

        try openMore("Коррекция")
        let slider = app.sliders.firstMatch
        try waitFor("the sliders") { slider.exists && slider.isHittable }
        let thumb = slider.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        shot("30-slider-held") { thumb.press(forDuration: 0.3, thenDragTo: thumb.withOffset(CGVector(dx: 60, dy: 0)), withVelocity: 200, thenHoldForDuration: 4) }
        try finishTool()

        try addLayer("Видео")
        app.buttons["stage.expand"].tap()
        try waitForFocusMode()
        designShot("32-arrange")
        XCTAssertGreaterThanOrEqual(stage.frame.height, app.frame.height * 0.6)
        app.buttons["focus.done"].tap()
        try tap("Другие действия")
        try tap("Хромакей")
        try tap("Убрать цвет фона")
        try tap("Взять цвет с видео")
        let surface = app.descendants(matching: .any)["chroma.surface"]
        try waitFor("the frame of the window") { surface.exists }
        RunLoop.current.run(until: Date().addingTimeInterval(4))
        surface.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.45)).tap()
        designShot("25-chroma-pick")
        let place = surface.coordinate(withNormalizedOffset: CGVector(dx: 0.55, dy: 0.5))
        shot("26-chroma-pick-loupe") { place.press(forDuration: 0.3, thenDragTo: place.withOffset(CGVector(dx: 30, dy: 10)), withVelocity: 200, thenHoldForDuration: 4) }
        surface.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.45)).tap()
        app.buttons["chroma.result"].tap()
        designShot("27-chroma-result")
        app.buttons["focus.done"].tap()
        try finishTool()
    }

    /// The page "Слои" with every kind of layer, and what opens for each of them.
    func testLayerScreens() throws {
        try launch(with: ["speech.mp4"], files: ["overlay": ["green.mp4"], "photo": ["photo.jpg"]])
        try waitForPicture()
        try addLayer("Видео")
        checkButtons("a video on top")
        try waitForPicture()
        designShot("13-layer-video")
        try addLayer("Фото")
        checkButtons("a photo on top")
        designShot("34-layer-photo")
        try openLayers()
        app.buttons["action.layer.text"].tap()
        try waitFor("the window of the text") { self.titleField.exists && self.app.keyboards.firstMatch.exists }
        try type("Сегодня\n")
        app.buttons["title.numbers"].tap()
        try type("Кофе\nПрогулка")
        // The fonts and the colors scroll sideways; everything else is on the screen, over the keyboard.
        for id in ["bullets", "numbers", "bold", "italic", "underline", "align", "smaller", "larger", "done"] {
            let b = app.buttons["title." + id]
            XCTAssertTrue(b.isHittable && b.frame.minX >= 0 && b.frame.maxX <= app.frame.maxX, "\(id): \(b.frame)")
            XCTAssertLessThanOrEqual(b.frame.maxY, app.keyboards.firstMatch.frame.minY + 1, id)
        }
        XCTAssertGreaterThan(titleField.frame.height, 55, "No room to write")
        designShot("37-text-window", after: 1)
        app.buttons["title.done"].tap()
        try waitFor("the title") { self.app.buttons["panel.back"].exists && !self.titleField.exists }
        checkButtons("a title")
        designShot("14-layer-text", after: 1)
        try addLayer("Стикер")
        try waitFor("the stickers") { self.app.buttons.matching(identifier: "sticker").firstMatch.exists }
        designShot("16-sticker-library", after: 3)
        app.buttons.matching(identifier: "sticker").firstMatch.tap()
        try waitForProject("a sticker") { self.list("stickers").count == 1 }
        checkButtons("a sticker")
        designShot("15-layer-sticker")
        try openLayers()
        XCTAssertEqual(layerRows.count, 4)
        checkButtons("the layers")
        designShot("12-layers-list")
        // A row opens its layer.
        try reveal(layerRows.element(boundBy: 0), "the first layer")
        layerRows.element(boundBy: 0).tap()
        try waitFor("the opened layer") { self.app.buttons["panel.back"].exists }
    }

    func testWindows() throws {
        try launch(with: ["speech.mp4"])
        try waitForPicture()
        app.buttons["editor.export"].tap()
        try waitFor("the export window") { self.app.buttons["export.save"].exists }
        settle(app.buttons["export.save"])
        checkButtons("the export")
        designShot("19-export")
        try tap("Отмена")
        app.buttons["editor.projects"].tap()
        try waitFor("the projects") { self.app.buttons["project.rename"].exists }
        checkButtons("the projects")
        designShot("20-projects")
        try tap("Закрыть")
        try tap("Настройки")
        try waitFor("the settings") { self.text("Распознавание речи").exists }
        checkButtons("the settings")
        designShot("21-settings")
    }

    /// The panel over the video and the timeline: opened by a swipe or its button, closed by a choice, a swipe or a tap beside it.
    func testExpandedPanel() throws {
        try launch(with: ["speech.mp4"])
        try waitForPicture()
        try open("Фильтры")
        let button = app.buttons["panel.expand"], done = app.buttons["panel.done"]
        settle(done)
        let picture = stage.frame, usual = done.frame
        func isUsual() -> Bool { abs(done.frame.minY - usual.minY) < 2 }
        // The check mark has its place and is drawn there, not cut off.
        func isLarge() -> Bool {
            let f = done.frame, screen = app.frame.size
            guard abs(f.minY / screen.height - 0.2) < 0.08, let image = XCUIScreen.main.screenshot().image.cgImage, let p = Pixels(image) else { return false }
            return stride(from: 0.2, to: 0.8, by: 0.02).contains { x in
                stride(from: 0.2, to: 0.8, by: 0.02).contains { y in
                    let c = p.color(at: CGPoint(x: (f.minX + f.width * x) / screen.width, y: (f.minY + f.height * y) / screen.height))
                    return c.r > 180 && c.g < 110
                }
            }
        }
        button.tap()
        try waitFor("the large panel") { isLarge() }
        checkTabs()
        checkButtons("the large panel")
        designShot("35-panel-expanded")
        // A choice shows the video and the timeline, which have not moved.
        let filter = app.buttons.matching(NSPredicate(format: "label == 'Ч/Б'")).firstMatch
        try reveal(filter, "a filter")
        filter.tap()
        try waitFor("the usual panel after a choice") { isUsual() }
        XCTAssertEqual(stage.frame, picture)
        // Fingers on the header.
        func swipeHeader(_ dy: CGFloat) {
            let from = done.coordinate(withNormalizedOffset: CGVector(dx: -1.8, dy: 0.7))
            from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: dy)))
        }
        swipeHeader(-120)
        try waitFor("the large panel after a swipe") { isLarge() }
        swipeHeader(120)
        try waitFor("the usual panel after a swipe") { isUsual() }
        // A tap on what is seen of the video.
        button.tap()
        try waitFor("the large panel again") { isLarge() }
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)).tap()
        try waitFor("the usual panel after a tap beside it") { isUsual() }
        // The other tabs open in the large panel too, and a tool has the same button.
        button.tap()
        try waitFor("the large panel") { isLarge() }
        app.buttons["tool.ic_text"].tap()
        try waitFor("the subtitles in it") { isLarge() && self.app.buttons["tool.ic_text"].isSelected }
        designShot("36-subtitles-expanded")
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
