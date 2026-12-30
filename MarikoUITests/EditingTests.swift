import AVFoundation
import XCTest

/// Everything that changes the picture and the timeline.
@MainActor
final class EditingTests: AppTestCase {
    func testFirstStartShowsTheIntroduction() throws {
        launch(isNew: true, files: ["video": ["speech.mp4"]])
        try waitFor("the introduction") { self.app.buttons["tour.next"].exists }
        screenshot("tour-1")
        for _ in 0..<4 { app.buttons["tour.next"].tap() }
        screenshot("tour-last")
        app.buttons["tour.next"].tap()
        try waitFor("the end of the introduction") { !self.app.buttons["tour.next"].exists }
        screenshot("empty")
        // A new user's first video: speech is recognized at once, and the better model is offered.
        try tap("Выбрать видео из галереи")
        try tap("Из «Файлов»")
        try waitFor("the offer of the model", 60) { self.isDialogOpen }
        screenshot("model-offer")
        try answer("Отмена")
        try waitForParts(1)
        app.terminate()
        launch(reset: false)
        XCTAssertFalse(app.buttons["tour.next"].waitForExistence(timeout: 3), "The introduction is shown once")
    }

    func testImportPlaySplitDeleteUndo() throws {
        try launch(with: ["speech.mp4", "second.mp4"])
        screenshot("imported")
        try expectPreview(0)
        // Playback moves the playhead and the picture.
        app.buttons["Воспроизвести"].tap()
        RunLoop.current.run(until: Date().addingTimeInterval(2.5))
        app.buttons["Пауза"].tap()
        let t = playhead
        XCTAssertGreaterThan(t, 0.7)
        try expectPreview(Int(t * 30), tolerance: 9)

        try seek(to: 2)
        try expectPreview(Int(playhead * 30))
        try open("Видео")
        let whole = number(clips[0], "duration")
        try tap("Разрезать")
        try waitForParts(3)
        XCTAssertEqual(number(clips[0], "duration") + number(clips[1], "duration"), whole, accuracy: 0.001)
        XCTAssertEqual(number(clips[1], "srcStart"), number(clips[0], "duration"), accuracy: 0.001)
        screenshot("split")
        try tap("Удалить")
        try waitForParts(2)
        // The part under the playhead is gone: the next one starts there.
        try expectPreview(0, tolerance: 8)
        app.buttons["Отменить"].tap()
        try waitForParts(3)
        app.buttons["Отменить"].tap()
        try waitForParts(2)
        XCTAssertEqual(number(clips[0], "duration"), whole, accuracy: 0.001)
        app.buttons["Повторить"].tap()
        try waitForParts(3)
        screenshot("redone")
    }

    func testSpeedAndCurve() throws {
        try launch(with: ["second.mp4"])
        let length = number(clips[0], "duration")
        try open("Видео")
        try tap("Скорость")
        screenshot("speed-list")
        try tap("2×")
        try waitForProject("double speed") { abs(self.number(self.clips.first, "duration") - length / 2) < 0.02 }
        try closeWindow()
        try seek(to: 1)
        try expectPreview(Int(playhead * 60), tolerance: 7)
        try tap("Скорость")
        try tap("Кривая скорости")
        try tap("Монтаж")
        screenshot("speed-curve")
        try waitForProject("a speed curve") { (self.clips.first?["speedCurve"] as? [Any])?.count ?? 0 >= 2 }
        try finishTool()
        app.buttons["Отменить"].tap()
        try waitForProject("undo of the curve") { (self.clips.first?["speedCurve"] as? [Any])?.isEmpty ?? true }
        app.buttons["Отменить"].tap()
        try waitForProject("undo of the speed") { abs(self.number(self.clips.first, "duration") - length) < 0.02 }
    }

    func testCropFiltersAndColor() throws {
        try launch(with: ["second.mp4"])
        try open("Видео")
        try tap("Кадр")
        try tap("1:1")
        screenshot("crop")
        try finishTool()
        try waitForProject("a square crop") {
            let c = self.clips.first
            return abs((self.number(c, "cropR") - self.number(c, "cropL")) * 1280 - (self.number(c, "cropB") - self.number(c, "cropT")) * 720) < 4
        }
        screenshot("cropped")
        app.buttons["Отменить"].tap()
        try waitForProject("undo of the crop") { self.number(self.clips.first, "cropL") == 0 }

        try open("Фильтры")
        try tap("Ч/Б")
        try waitForProject("a filter") { self.number(self.clips.first, "filter") > 0 }
        try waitFor("the black and white preview", 60) {
            guard let image = self.stage.screenshot().image.cgImage, let grey = Pixels(image) else { return false }
            return stride(from: 0.1, to: 0.9, by: 0.1).allSatisfy {
                let c = grey.color(at: CGPoint(x: $0, y: 0.25))
                return max(c.r, c.g, c.b) - min(c.r, c.g, c.b) < 14
            }
        }
        screenshot("black-and-white")
        app.buttons["Отменить"].tap()

        try openMore("Коррекция")
        let before = try XCTUnwrap(Pixels(stage.screenshot().image.cgImage!)).brightness(at: CGPoint(x: 0.5, y: 0.2))
        try setSlider("Экспозиция", to: 0.9)
        try waitForProject("the exposure") { self.number(self.clips.first?["color"] as? [String: Any], "exposure") > 0.8 }
        try waitFor("the brighter picture", 20) {
            Pixels(self.stage.screenshot().image.cgImage!).map { $0.brightness(at: CGPoint(x: 0.5, y: 0.2)) > before + 20 } ?? false
        }
        screenshot("color")
        try finishTool()
    }

    func testMaskByFinger() throws {
        try launch(with: ["second.mp4"])
        try openMore("Маска")
        try tap("Прямоугольник")
        try waitForProject("a mask") { self.number(self.clips.first?["mask"] as? [String: Any], "kind") == 1 }
        let s = stage
        let middle = s.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        middle.press(forDuration: 0.05, thenDragTo: s.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.5)), withVelocity: 200, thenHoldForDuration: 0.1)
        try waitForProject("a moved mask") { self.number(self.clips.first?["mask"] as? [String: Any], "cx") < 0.42 }
        screenshot("mask-moved")
        let w = number(clips[0]["mask"] as? [String: Any], "w")
        s.pinch(withScale: 0.6, velocity: -1)
        try waitForProject("a smaller mask") { self.number(self.clips.first?["mask"] as? [String: Any], "w") < w * 0.92 }
        screenshot("mask-pinched")
        // The next touch is a new gesture. It begins away from the dots on the sides.
        s.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.42)).press(forDuration: 0.05, thenDragTo: s.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.42)), withVelocity: 200, thenHoldForDuration: 0.1)
        try waitForProject("a mask moved again") { self.number(self.clips.first?["mask"] as? [String: Any], "cx") > 0.45 }
        try finishTool()
        // Everything done in the tool is one step.
        app.buttons["Отменить"].tap()
        try waitForProject("undo of the mask") { self.number(self.clips.first?["mask"] as? [String: Any], "kind") == 0 }
        // Close takes back what was changed.
        try openMore("Маска")
        try tap("Эллипс")
        try waitForProject("another mask") { self.number(self.clips.first?["mask"] as? [String: Any], "kind") == 2 }
        app.buttons["focus.close"].tap()
        try waitForProject("the project from before") { self.number(self.clips.first?["mask"] as? [String: Any], "kind") == 0 }
    }

    func testZoomByFinger() throws {
        try launch(with: ["second.mp4"])
        try seek(to: 1)
        try openMore("Приближение")
        try waitForFocusMode()
        screenshot("zoom-open")
        stage.pinch(withScale: 1.8, velocity: 1)
        try waitForProject("a zoom point") { (self.clips.first?["zoomKeys"] as? [Any])?.count == 1 }
        let key = (clips[0]["zoomKeys"] as? [[String: Any]])?.first
        XCTAssertGreaterThan(number(key, "zoom"), 1.1)
        screenshot("zoomed")
        let s = stage
        s.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.5))
            .press(forDuration: 0.05, thenDragTo: s.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.5)), withVelocity: 200, thenHoldForDuration: 0.1)
        try waitForProject("a moved zoom") {
            self.number((self.clips.first?["zoomKeys"] as? [[String: Any]])?.first, "cx") < self.number(key, "cx") - 0.02
        }
        try finishTool()
        app.buttons["Отменить"].tap()
        try waitForProject("undo of the zoom") { (self.clips.first?["zoomKeys"] as? [Any])?.isEmpty ?? true }
    }

    func testFreezeFrameAndPhoto() throws {
        try launch(with: ["second.mp4"], files: ["photo": ["photo.jpg"]])
        try seek(to: 2)
        let shown = Int(playhead * 30)
        try openMore("Стоп-кадр")
        try waitForParts(3)
        XCTAssertEqual(clips[1]["isPhoto"] as? Bool, true)
        try expectPreview(shown)
        screenshot("freeze")
        try seek(to: playhead + 1)
        try expectPreview(shown)
        try open("Видео")
        try tap("Добавить фото из Файлов")
        try waitForParts(4)
        screenshot("photo")
        // The photo is turned by its orientation tag: red is at the top left.
        try waitFor("the photo", 60) {
            Pixels(self.stage.screenshot().image.cgImage!).map { let c = $0.color(at: CGPoint(x: 0.3, y: 0.3)); return c.r > c.g + 60 && c.r > c.b + 60 } ?? false
        }
    }

    func testWindowWithChromaKey() throws {
        try launch(with: ["second.mp4"], files: ["overlay": ["green.mp4"]])
        try addLayer("Видео")
        screenshot("window")
        let o = list("overlays")[0]
        // A corner of the window is green until the key is on.
        let w = number(o, "scale"), corner = CGPoint(x: number(o, "cx") - w * 0.35, y: number(o, "cy"))
        try waitFor("the green window", 20) {
            Pixels(self.stage.screenshot().image.cgImage!).map { let c = $0.color(at: corner); return c.g > c.r + 60 } ?? false
        }
        XCTAssertTrue(app.buttons["Кадр"].exists && !app.buttons["Хромакей"].exists, "The crop is on the panel, the key behind the dots")
        try tap("Другие действия")
        try tap("Хромакей")
        try tap("Убрать цвет фона")
        try waitForProject("the key") { (self.list("overlays").first?["chroma"] as? [String: Any])?["on"] as? Bool == true }
        try tap("Взять цвет с видео")
        let surface = app.descendants(matching: .any)["chroma.surface"]
        try waitFor("the frame of the window") { surface.exists }
        // The window alone, as large as the screen: its left side is green.
        try waitFor("the green frame", 30) {
            Pixels(XCUIScreen.main.screenshot().image.cgImage!).map { let c = $0.color(at: CGPoint(x: 0.15, y: 0.4)); return c.g > c.r + 60 } ?? false
        }
        screenshot("picking")
        surface.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.45)).tap()
        try waitForProject("the picked color") {
            let c = Int(self.number((self.list("overlays").first?["chroma"] as? [String: Any]), "color"))
            return c != 0x00B140 && (c >> 8) & 0xFF > 120
        }
        app.buttons["chroma.result"].tap()
        screenshot("result")
        app.buttons["focus.done"].tap()
        try waitFor("the tool in the panel") { self.app.buttons["panel.done"].isHittable }
        try waitFor("the window without its green", 20) {
            Pixels(self.stage.screenshot().image.cgImage!).map { let c = $0.color(at: corner); return c.g - c.r < 60 } ?? false
        }
        screenshot("keyed")
        try finishTool()
    }

    /// A photo over the video: drawn, moved, undone, saved with the project and exported.
    func testPhotoOverTheVideo() throws {
        try launch(with: ["second.mp4"], files: ["photo": ["photo.jpg"]])
        try addLayer("Фото")
        let o = list("overlays")[0]
        XCTAssertEqual(o["isPhoto"] as? Bool, true)
        XCTAssertEqual(clips.count, 1, "It is not a part of the video")
        // The photo is turned by its orientation tag: red is at the top left.
        let w = number(o, "scale"), place = CGPoint(x: number(o, "cx") - w * 0.3, y: number(o, "cy") - 0.05)
        func isRed(_ p: Pixels, _ at: CGPoint) -> Bool { let c = p.color(at: at); return c.r > c.g + 60 && c.r > c.b + 60 }
        try waitFor("the photo", 60) { self.stage.screenshot().image.cgImage.flatMap(Pixels.init).map { isRed($0, place) } ?? false }
        screenshot("photo-layer")
        let s = stage
        s.coordinate(withNormalizedOffset: CGVector(dx: number(o, "cx"), dy: number(o, "cy")))
            .press(forDuration: 0.05, thenDragTo: s.coordinate(withNormalizedOffset: CGVector(dx: number(o, "cx") - 0.15, dy: number(o, "cy"))), withVelocity: 200, thenHoldForDuration: 0.1)
        try waitForProject("a moved photo") { self.number(self.list("overlays").first, "cx") < self.number(o, "cx") - 0.08 }
        app.buttons["Отменить"].tap()
        try waitForProject("undo of the move") { abs(self.number(self.list("overlays").first, "cx") - self.number(o, "cx")) < 0.001 }
        // The project opens again with the photo, and the finished video has it.
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        app.terminate()
        launch(reset: false)
        try openLayers()
        try waitFor("the layer") { self.layerRows.count == 1 }
        layerRows.firstMatch.tap()
        try waitFor("the photo again", 60) { self.stage.screenshot().image.cgImage.flatMap(Pixels.init).map { isRed($0, place) } ?? false }
        closePanel()
        let file = try export(["720p", "30 к/с", "H.264"], name: "photo")
        let images = AVAssetImageGenerator(asset: AVURLAsset(url: file))
        let frame = try images.copyCGImage(at: CMTime(seconds: number(o, "start") + 1, preferredTimescale: 600), actualTime: nil)
        XCTAssertTrue(isRed(try XCTUnwrap(Pixels(frame)), place), "The finished video has no photo")
    }

    /// A small window is moved, resized and turned on the large picture without touching it.
    func testArrangeByFinger() throws {
        try launch(with: ["second.mp4"], files: ["overlay": ["green.mp4"]])
        try addLayer("Видео")
        try tap("Вид")
        try setSlider("Размер", to: 0.07)
        try waitForProject("a small window") { self.number(self.list("overlays").first, "scale") < 0.16 }
        try finishTool()
        settle(stage)
        let before = list("overlays")[0], small = stage.frame
        app.buttons["stage.expand"].tap()
        let surface = app.descendants(matching: .any)["arrange.surface"]
        try waitFor("the arrangement") { surface.exists }
        try waitForFocusMode()
        XCTAssertGreaterThanOrEqual(stage.frame.width, app.frame.width - 1)
        XCTAssertGreaterThan(stage.frame.width, small.width)
        let picture = stage.frame
        // From an empty place in the lower left corner.
        let from = stage.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.85))
        from.press(forDuration: 0.1, thenDragTo: from.withOffset(CGVector(dx: picture.width * 0.2, dy: -picture.height * 0.2)), withVelocity: 200, thenHoldForDuration: 0.2)
        try waitForProject("a moved window") { abs(self.number(self.list("overlays").first, "cx") - self.number(before, "cx") - 0.2) < 0.06 }
        let moved = list("overlays")[0]
        surface.pinch(withScale: 2, velocity: 1)
        try waitForProject("a larger window") { self.number(self.list("overlays").first, "scale") > self.number(moved, "scale") * 1.3 }
        XCTAssertEqual(stage.frame, picture, "The picture stays in its place")
        screenshot("arranged")
        // Each gesture is a step of its own.
        app.buttons["focus.undo"].tap()
        try waitForProject("undo of the pinch") { abs(self.number(self.list("overlays").first, "scale") - self.number(moved, "scale")) < 0.001 }
        app.buttons["focus.done"].tap()
        try waitFor("the same panel") { self.app.buttons["panel.back"].exists }
        settle(stage)
        XCTAssertEqual(stage.frame, small)
        XCTAssertEqual(number(list("overlays").first, "cx"), number(moved, "cx"), accuracy: 0.0001)
    }

    func testTitleStickerAndUndo() throws {
        try launch(with: ["second.mp4"], files: ["sticker": ["anim.gif"]])
        try addLayer("Текст")
        try waitForProject("a title") { self.list("titles").count == 1 }
        screenshot("title")
        // Two fingers: the size is written dark on pink, and the text grows with them.
        let before = number(list("titles")[0]["style"] as? [String: Any], "scale")
        let title = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Надпись: Привет'")).firstMatch
        try waitFor("the title on the video") { title.exists }
        func size() -> Double { number(list("titles").first?["style"] as? [String: Any], "scale") }
        title.pinch(withScale: 1.6, velocity: 0.8)
        // The fingers of the simulator start very close together and open further than is asked for.
        try waitForProject("a larger title") { size() > before * 1.2 && size() < before * 3.5 }
        screenshot("title-larger")
        app.buttons["Отменить"].tap()
        try waitForProject("undo of the pinch") { abs(size() - before) < 0.001 }
        // The fingers are around the text, not on it: the selected title is meant all the same.
        stage.pinch(withScale: 0.5, velocity: -0.8)
        try waitForProject("a smaller title") { size() < before * 0.85 && size() > before * 0.25 }
        screenshot("title-smaller")
        app.buttons["Отменить"].tap()
        try waitForProject("undo of the second pinch") { abs(size() - before) < 0.001 }
        try tap("Другие действия")
        try tap("Вид")
        try setSlider("Масштаб", to: 0.9)
        try waitForProject("a larger title by the slider") { size() > before * 1.5 }
        screenshot("title-slider")
        app.buttons["panel.done"].tap()
        app.buttons["Отменить"].tap()
        try waitForProject("undo of the slider") { size() < before * 1.5 }
        try addLayer("Стикер")
        try tap("Мои / GIF")
        try tap("Добавить картинку или GIF")
        try tap("Из «Файлов»")
        try waitForProject("a sticker") { self.list("stickers").count == 1 }
        let x = number(list("stickers")[0], "cx")
        let s = stage
        // A GIF is unpacked before it is drawn; its first picture is blue. There is nothing to drag until then.
        let middle = CGPoint(x: x, y: number(list("stickers")[0], "cy"))
        try waitFor("the drawn sticker", 120) {
            self.stage.screenshot().image.cgImage.flatMap(Pixels.init).map { let c = $0.color(at: middle); return c.b > c.g + 80 && c.b > c.r + 80 } ?? false
        }
        screenshot("sticker")
        s.coordinate(withNormalizedOffset: CGVector(dx: x, dy: number(list("stickers")[0], "cy")))
            .press(forDuration: 0.05, thenDragTo: s.coordinate(withNormalizedOffset: CGVector(dx: x - 0.2, dy: 0.25)), withVelocity: 200, thenHoldForDuration: 0.1)
        try waitForProject("a moved sticker") { self.number(self.list("stickers").first, "cx") < x - 0.1 }
        app.buttons["Отменить"].tap()
        try waitForProject("undo of the move") { abs(self.number(self.list("stickers").first, "cx") - x) < 0.001 }
        app.buttons["Отменить"].tap()
        try waitForProject("undo of the sticker") { self.list("stickers").isEmpty }
    }

    func testStabilization() throws {
        try launch(with: ["shaky.mp4"])
        try openMore("Стабилизация")
        screenshot("stabilization")
        app.buttons.matching(NSPredicate(format: "label == 'Стабилизация'")).allElementsBoundByIndex.last?.tap()
        try waitForProject("the correction", 240) { (self.clips.first?["stabilization"] as? [Any])?.count ?? 0 > 20 }
        let keys = clips[0]["stabilization"] as? [[String: Any]] ?? []
        let largest = keys.map { max(abs(number($0, "dx")), abs(number($0, "dy"))) }.max() ?? 0
        // The video shakes by 16 of 1280 and 12 of 720 pixels.
        XCTAssertGreaterThan(largest, 0.005)
        XCTAssertLessThan(largest, 0.05)
        screenshot("stabilized")
    }

    func testFacesInVerticalFrame() throws {
        try launch(with: ["face.mp4"])
        try openMore("Следить за лицом")
        try tap("Найти лица")
        try waitForProject("a path", 240) { (self.clips.first?["reframe"] as? [Any])?.isEmpty == false }
        XCTAssertEqual(number(project, "aspectIdx"), 1)
        let found = (clips[0]["faces"] as? [[String: Any]] ?? []).contains { !(($0["faces"] as? [Any]) ?? []).isEmpty }
        print("UITEST faces found on the simulator: \(found)")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        screenshot("reframe")
    }

    func testBackgroundAndDissolve() async throws {
        try launch(with: ["second.mp4", "speech.mp4"])
        let whole = number(clips[0], "duration") + number(clips[1], "duration")
        app.buttons["editor.format"].tap()
        try tap("9:16")
        try waitForProject("the vertical format") { self.number(self.project, "aspectIdx") == 1 }
        try closeWindow()
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        func bar() throws -> (r: Int, g: Int, b: Int) {
            let c = try XCTUnwrap(Pixels(stage.screenshot().image.cgImage!)).color(at: CGPoint(x: 0.5, y: 0.1))
            return (Int(c.r), Int(c.g), Int(c.b))
        }
        // A project starts with black bars.
        try waitFor("the black bars", 60) { ((try? bar()).map { $0.r + $0.g + $0.b } ?? 999) < 24 }
        try openMore("Фон")
        try tap("Размытый")
        try waitForProject("the blurred background") { (self.project["backdrop"] as? [String: Any])?["kind"] as? String == "blur" }
        // The first blur is slow without a graphics chip.
        try waitFor("the blurred bars", 60) { ((try? bar()).map { $0.r + $0.g + $0.b } ?? 0) > 90 }
        screenshot("blurred")
        try setSlider("Сила размытия", to: 1)
        try waitForProject("the strength") { self.number(self.project["backdrop"] as? [String: Any], "strength") > 0.9 }
        try finishTool()

        // The second part appears through the first one.
        try seek(to: number(clips[0], "duration") + 0.5)
        try openMore("Переход")
        try tap("Наплыв")
        try tap("0,8 с")
        try waitForProject("the dissolve") { self.number(self.clips.last, "trans") == 5 && abs(self.number(self.clips.last, "transDur") - 0.8) < 0.001 }
        try closeWindow()
        XCTAssertEqual(number(clips[0], "duration") + number(clips[1], "duration"), whole, accuracy: 0.001)
        // In its middle the preview still draws a full frame.
        try seek(to: number(clips[0], "duration") - 0.05)
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        XCTAssertGreaterThan(try bar().r + bar().g + bar().b, 60)
        screenshot("dissolve")

        // A color for this part only.
        try openMore("Фон")
        try tap("Только для этой части")
        try tap("Цвет")
        try waitForProject("the own background") { (self.clips.first?["backdrop"] as? [String: Any])?["kind"] as? String == "color" }
        XCTAssertEqual((project["backdrop"] as? [String: Any])?["kind"] as? String, "blur")
        screenshot("own-color")
        try finishTool()

        let v = try await FinishedVideo.read(try export(["720p", "30 к/с", "H.264"], name: "dissolve"), picture: FrameCode.inVerticalFrame)
        keep(v.unreadable, as: "unreadable")
        XCTAssertEqual(v.duration, whole, accuracy: 0.1)
        // Outside the transition every frame of both files is at its place.
        let cut = Int((number(clips[0], "duration") * 30).rounded())
        for i in stride(from: 0, to: min(v.codes.count, cut + 60), by: 1) where abs(i - cut) > 13 {
            XCTAssertEqual(v.codes[i], i < cut ? i : i - cut, "frame \(i)")
        }
    }
}
