import XCTest

/// Drives the app the way a person does: finds things by the text on the screen, taps, drags and types, and
/// checks the saved project and the finished files.
@MainActor
class AppTestCase: XCTestCase {
    struct NotFound: Error, CustomStringConvertible { let description: String }

    let app = XCUIApplication()
    private static let environment = ProcessInfo.processInfo.environment
    private static let mediaFolder = environment["MEDIA_DIR"] ?? ""
    private static let screensFolder = environment["SCREENS_DIR"]
    private var shot = 0

    override func setUp() async throws {
        continueAfterFailure = false
    }

    override func tearDown() async throws {
        // The last thing on the screen says most about a failure.
        if (testRun?.totalFailureCount ?? 0) > 0 {
            screenshot("FAILED")
            print("UITEST-TREE \(name)\n" + app.debugDescription.split(separator: "\n").prefix(140).joined(separator: "\n"))
        }
        app.terminate()
    }

    static func media(_ name: String) -> String { mediaFolder + "/" + name }

    // MARK: Start

    /// - Parameters:
    ///   - isNew: starts with the introduction, as after the installation.
    ///   - reset: removes everything the app has saved.
    ///   - files: what the file picker gives, by kind.
    func launch(isNew: Bool = false, reset: Bool = true, files: [String: [String]] = [:], extra: [String] = []) {
        var arguments = (reset ? ["-uitest-reset"] : []) + extra
        if !isNew { arguments.append("-uitest-ready") }
        for (kind, names) in files { arguments += ["-uitest-" + kind, names.map(Self.media).joined(separator: "|")] }
        app.launchArguments = arguments
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 60))
    }

    /// Starts with videos added through the button of the empty screen.
    func launch(with videos: [String], files: [String: [String]] = [:], extra: [String] = []) throws {
        var all = files
        all["video"] = videos
        launch(files: all, extra: extra)
        try pickVideos()
        // Right after the simulator has started, its media services can stall on the first video. Only then: once more.
        if !Self.hasImported, !wait(120, { self.clips.count == videos.count }), let cancel = try? app.buttons["Отмена"].snapshot().frame {
            // It may end by itself just now, so the button can be gone: a tap on a place needs no button.
            app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: cancel.midX, dy: cancel.midY)).tap()
            // Then either the videos are there, or the button that adds the first one is.
            _ = wait(60) { self.clips.count == videos.count || self.find("Выбрать видео из галереи").exists }
            if !wait(10, { self.clips.count == videos.count }) {
                print("UITEST the first import after the start of the simulator was repeated")
                try pickVideos()
            }
        }
        // The simulators of the CI check and decode the videos without a graphics chip.
        try waitForParts(videos.count, 400)
        // The same media services draw the first picture. What it shows is for the tests to check.
        if !Self.hasImported {
            let hasPicture = wait(120) {
                guard let image = self.stage.screenshot().image.cgImage, let p = Pixels(image) else { return false }
                return stride(from: 0.1, to: 0.95, by: 0.1).contains { p.brightness(at: CGPoint(x: $0, y: 0.25)) > 40 }
            }
            if !hasPicture { print("UITEST no first picture in 120 s") }
        }
        Self.hasImported = true
    }

    private static var hasImported = false

    private func pickVideos() throws {
        // A busy simulator sometimes loses the first tap after the launch.
        for _ in 0..<3 where !find("Из «Файлов»").exists {
            try tap("Выбрать видео из галереи")
            _ = wait(6) { self.find("Из «Файлов»").exists }
        }
        try tap("Из «Файлов»")
    }

    // MARK: Finding

    /// The first element of a kind whose text starts with `text`, on the screen or not.
    func find(_ text: String, in query: XCUIElementQuery? = nil) -> XCUIElement {
        let kinds = query.map { [$0] } ?? [app.buttons, app.switches]
        for format in ["label == %@", "label BEGINSWITH %@"] {
            for q in kinds {
                let found = q.matching(NSPredicate(format: format, text)), e = found.firstMatch
                guard e.exists else { continue }
                // A window can lie over a panel with a button of the same name.
                if found.count > 1, !e.isHittable, let top = found.allElementsBoundByIndex.first(where: { $0.isHittable }) { return top }
                return e
            }
        }
        return kinds[0].matching(NSPredicate(format: "label == %@", text)).firstMatch
    }

    func text(_ text: String) -> XCUIElement { app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch }

    func wait(_ seconds: Double, _ condition: () -> Bool) -> Bool {
        let start = Date()
        while !condition() {
            let waited = Date().timeIntervalSince(start)
            if waited > seconds { return false }
            // Asking all the time (above all for screenshots) leaves a busy simulator no time to draw.
            RunLoop.current.run(until: Date().addingTimeInterval(waited < 4 ? 0.25 : 2))
        }
        return true
    }

    @discardableResult
    func waitFor(_ what: String, _ seconds: Double = 30, file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool) throws -> Bool {
        if wait(seconds, condition) { return true }
        screenshot("missing")
        XCTFail("Waited \(Int(seconds)) s for \(what)", file: file, line: line)
        throw NotFound(description: what)
    }

    // MARK: Acting

    /// Taps a button by its text, scrolling the open panel to it when needed.
    func tap(_ label: String, in query: XCUIElementQuery? = nil, seconds: Double = 20, file: StaticString = #filePath, line: UInt = #line) throws {
        // A long panel makes its buttons only when they come near the screen.
        if !wait(4, { self.find(label, in: query).exists }) {
            for step in 0..<28 where !find(label, in: query).exists {
                scroll(step, isDown: step < 14)
            }
        }
        try waitFor("«\(label)»", seconds, file: file, line: line) { self.find(label, in: query).exists }
        let e = find(label, in: query)
        try reveal(e, label, file: file, line: line)
        settle(e)
        e.tap()
    }

    /// Waits until the element stands still: a tap on a window that is still rising goes past it.
    func settle(_ e: XCUIElement) {
        var last = CGRect.null
        _ = wait(10) {
            let now = e.exists ? e.frame : .null
            defer { last = now }
            return !now.isNull && now == last
        }
    }

    /// Waits until a tool has the whole screen, and the picture its place.
    func waitForFocusMode(file: StaticString = #filePath, line: UInt = #line) throws {
        try waitFor("the tool on the whole screen", file: file, line: line) { self.app.buttons["focus.done"].exists }
        settle(stage)
    }

    /// Scrolls the panel or window until the middle of the element can be touched.
    func reveal(_ e: XCUIElement, _ label: String, file: StaticString = #filePath, line: UInt = #line) throws {
        for step in 0..<42 {
            if e.exists, e.isHittable, isClear(e) { return }
            // A text field that has been scrolled up has no place at all.
            let below = e.exists ? e.frame.midY.isFinite && e.frame.midY > visibleTop : step < 14
            let shown = e.exists && e.frame.midY > visibleTop && isClear(e) && e.frame.midY < app.frame.height
            if shown, e.frame.midX < 0 || e.frame.midX > app.frame.width {
                let y = e.frame.midY / app.frame.height
                drag(from: CGVector(dx: e.frame.midX > 0 ? 0.8 : 0.2, dy: y), to: CGVector(dx: e.frame.midX > 0 ? 0.3 : 0.7, dy: y))
            } else {
                scroll(step, isDown: below)
            }
        }
        screenshot("unreachable")
        XCTFail("Cannot reach «\(label)»: \(e.exists ? "\(e.frame)" : "gone")", file: file, line: line)
        throw NotFound(description: label)
    }

    /// Scrolls what is open by about a tenth of the screen. The column changes: a slider or a row under the finger may take a drag.
    private func scroll(_ step: Int, isDown: Bool) {
        // The list of a small window: a pull down on its title would close it.
        let window = app.descendants(matching: .any)["window"]
        if window.exists {
            let f = window.frame, h = app.frame.height
            let list = (top: (f.minY + 75) / h, bottom: (min(f.maxY, h) - 40) / h)
            return drag(from: CGVector(dx: 0.6, dy: isDown ? list.bottom : list.top), to: CGVector(dx: 0.6, dy: isDown ? list.top : list.bottom))
        }
        // A half-high window grows only after a long pull, and its list scrolls only then.
        if isSheetOpen, isDown, step == 0 { drag(from: CGVector(dx: 0.5, dy: 0.9), to: CGVector(dx: 0.5, dy: 0.25)) }
        let x = [0.35, 0.65, 0.22, 0.8][step % 4], screen = app.frame.size
        let sliders = app.sliders.allElementsBoundByIndex.map(\.frame)
        // A slider keeps a drag that begins on it or close to it.
        let places = isDown ? [0.05, 0.01, -0.03, -0.07] : [-0.06, -0.1, -0.02, 0.02]
        let starts = places.indices.map { scrollable + places[($0 + step / 2) % places.count] }
        let from = starts.first { y in
            !sliders.contains { $0.insetBy(dx: 0, dy: -30).contains(CGPoint(x: x * screen.width, y: y * screen.height)) }
        } ?? starts[0]
        drag(from: CGVector(dx: x, dy: from), to: CGVector(dx: x, dy: from + (isDown ? -0.11 : 0.11)))
    }

    /// Height where a finger scrolls what is open: the tool panel at the bottom, or the export window above its buttons.
    private var scrollable: Double { app.buttons["export.save"].exists ? 0.5 : isSheetOpen ? 0.7 : 0.8 }

    /// A window over the editor: the buttons of the top bar cannot be touched.
    private var isSheetOpen: Bool {
        let top = app.buttons["editor.projects"]
        return !(top.exists && top.isHittable) && !app.buttons["export.save"].exists
    }

    /// Upper edge of what scrolls: elements above it have been scrolled away.
    private var visibleTop: Double {
        let window = app.descendants(matching: .any)["window"]
        if window.exists { return window.frame.minY + 48 }
        let done = app.buttons["panel.done"]
        return !isSheetOpen && done.exists ? done.frame.maxY : app.frame.height * 0.3
    }

    /// Not hidden behind the tool tabs at the bottom.
    private func isClear(_ e: XCUIElement) -> Bool {
        let tabs = app.buttons["tool.ic_video"]
        let save = app.buttons["export.save"]
        if save.exists, e.identifier.hasPrefix("export.") == false { return e.frame.midY < save.frame.minY - 110 || e.frame.minY > save.frame.minY }
        guard tabs.exists, tabs.isHittable, e.identifier.hasPrefix("tool.") == false else { return true }
        return e.frame.midY < tabs.frame.minY || e.frame.midY > tabs.frame.maxY
    }

    /// Slow in a panel, so that a busy simulator still sees the whole way; in a window that would only scroll its list and not pull it up.
    func drag(from a: CGVector, to b: CGVector) {
        let isSlow = !isSheetOpen
        app.coordinate(withNormalizedOffset: a).press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: b),
                                                      withVelocity: isSlow ? 200 : 500, thenHoldForDuration: isSlow ? 0.2 : 0.1)
    }

    func open(_ tool: String) throws {
        let ids = ["Видео": "ic_video", "Субтитры": "ic_text", "Звук": "ic_music", "Слои": "ic_layers", "Фильтры": "ic_filter"]
        let tab = app.buttons["tool." + (ids[tool] ?? tool)]
        try waitFor("the tab «\(tool)»") { tab.exists }
        XCTAssertLessThanOrEqual(tab.frame.maxY, app.frame.maxY + 1, "The tool tabs are below the screen")
        if !tab.isSelected {
            settle(tab)
            tab.tap()
        }
        try waitFor("the panel «\(tool)»") { self.app.buttons["panel.done"].exists }
    }

    /// The page of all layers: the tab "Слои" without a selected layer.
    func openLayers() throws {
        try open("Слои")
        if app.buttons["panel.back"].exists { app.buttons["panel.back"].tap() }
        try waitFor("the list of layers", 10) { self.app.buttons["action.layer.overlay"].exists }
    }

    /// Adds a layer with a tile of the page "Слои". A new layer opens at once; of the stickers the library is opened.
    func addLayer(_ kind: String, text: String = "Привет") throws {
        let tiles = ["Видео": "overlay", "Фото": "photo", "Текст": "text", "Стикер": "sticker"]
        try openLayers()
        let tile = app.buttons["action.layer." + (tiles[kind] ?? kind)]
        try reveal(tile, kind)
        tile.tap()
        if kind == "Текст" { try write(text) }
        guard ["Видео", "Фото"].contains(kind) else {
            try waitFor("the page «\(kind)»") { self.app.buttons["panel.back"].exists }
            return
        }
        let count = list("overlays").count
        try tap("Из «Файлов»")
        try waitForProject("a window", 240) { self.list("overlays").count == count + 1 }
        try waitFor("the page «\(kind)»") { self.app.buttons["panel.back"].exists }
    }

    /// The window where a title is written.
    var titleField: XCUIElement { app.textViews["title.text"] }

    /// Types into the open window of a title. On a slow simulator the letters arrive later than the next tap would.
    func type(_ text: String, file: StaticString = #filePath, line: UInt = #line) throws {
        func letters(_ s: String) -> Int { s.filter(\.isLetter).count }
        let before = letters(titleField.value as? String ?? "")
        titleField.typeText(text)
        try waitFor("the typed letters", 60, file: file, line: line) { letters(self.titleField.value as? String ?? "") == before + letters(text) }
    }

    /// Types into the open window of a title and puts it on the video.
    func write(_ text: String) throws {
        try waitFor("the window of the text", 20) { self.titleField.exists }
        try waitFor("the keyboard", 30) { self.app.keyboards.firstMatch.exists }
        try type(text)
        settle(app.buttons["title.done"])
        app.buttons["title.done"].tap()
        try waitFor("the closed window") { !self.titleField.exists }
    }

    /// The rows of the list of layers.
    var layerRows: XCUIElementQuery { app.buttons.matching(identifier: "layer.row") }

    /// The check mark of the open tool: on the picture, or in the panel.
    func finishTool(file: StaticString = #filePath, line: UInt = #line) throws {
        let done = app.buttons["focus.done"].exists ? app.buttons["focus.done"] : app.buttons["panel.done"]
        try waitFor("the check mark of the tool", 10, file: file, line: line) { done.exists && done.isHittable }
        done.tap()
        try waitFor("the tabs after the tool", 10, file: file, line: line) { self.app.buttons["tool.ic_video"].isHittable }
    }

    /// Closes the small window with choices; what was chosen in it is applied already.
    func closeWindow(file: StaticString = #filePath, line: UInt = #line) throws {
        try tap("Закрыть", file: file, line: line)
        try waitFor("the closed window", 10, file: file, line: line) { !self.app.descendants(matching: .any)["window"].exists }
    }

    /// The less used actions of an object, behind the three dots.
    func openMore(_ action: String, in tool: String = "Видео") throws {
        try open(tool)
        try tap("Другие действия")
        try tap(action)
    }

    /// Answers the question of a dialog of the app.
    func answer(_ label: String, seconds: Double = 30, file: StaticString = #filePath, line: UInt = #line) throws {
        // Not a button of the same name on the screen under it.
        let button = app.descendants(matching: .any)["dialog"].buttons[label].firstMatch
        try waitFor("the dialog with «\(label)»", seconds, file: file, line: line) { button.exists }
        button.tap()
    }

    var isDialogOpen: Bool { app.descendants(matching: .any)["dialog"].exists }

    func closePanel() { app.buttons["panel.done"].tap() }

    func setSlider(_ title: String, to position: Double, file: StaticString = #filePath, line: UInt = #line) throws {
        let s = app.sliders.matching(NSPredicate(format: "label == %@", title)).firstMatch
        try waitFor("the slider «\(title)»", 10, file: file, line: line) { s.exists }
        try reveal(s, title, file: file, line: line)
        // The system puts the thumb only near the asked place.
        for _ in 0..<4 {
            settle(s)
            s.adjust(toNormalizedSliderPosition: position)
            if wait(3, { abs(s.normalizedSliderPosition - position) < 0.06 }) { return }
        }
    }

    /// Answers the permission windows of the system.
    func allowSystemRequests(_ seconds: Double = 4) {
        let board = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        _ = wait(seconds) {
            for name in ["Allow Full Access", "Allow", "OK", "Разрешить", "Разрешить полный доступ"] where board.alerts.buttons[name].exists {
                board.alerts.buttons[name].tap()
                return true
            }
            return false
        }
    }

    // MARK: Preview and timeline

    var stage: XCUIElement { app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Предпросмотр")).firstMatch }
    var timeline: XCUIElement { app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Таймлайн")).firstMatch }

    /// The playhead time, as the timeline says it.
    var playhead: Double {
        let value = timeline.value as? String ?? ""
        let clock = value.split(separator: " ").first.map { $0.replacingOccurrences(of: ",", with: ".") } ?? ""
        let parts = clock.split(separator: ":")
        guard parts.count == 2, let m = Double(parts[0]), let s = Double(parts[1]) else { return -1 }
        return m * 60 + s
    }

    /// Drags the ruler until the playhead is close to `time`.
    func seek(to time: Double, within: Double = 0.15, file: StaticString = #filePath, line: UInt = #line) throws {
        for _ in 0..<12 {
            let rest = time - playhead
            if abs(rest) <= within { return }
            let t = timeline, w = t.frame.width
            // 60 points are a second; the first few points only start the drag.
            let dx = max(-w * 0.8, min(w * 0.8, CGFloat(-rest * 60)))
            let from = t.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0)).withOffset(CGVector(dx: dx < 0 ? w * 0.9 : w * 0.1, dy: 8))
            from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: dx, dy: 0)), withVelocity: 300, thenHoldForDuration: 0.2)
        }
        screenshot("seek")
        XCTFail("The playhead is at \(playhead), not at \(time)", file: file, line: line)
        throw NotFound(description: "seek")
    }

    /// The frame number shown by the preview.
    func previewCode(in picture: CGRect = FrameCode.whole) -> Int? {
        Pixels(stage.screenshot().image.cgImage!)?.code(in: picture)
    }

    /// The preview shows source frame `number` (a paused player may be a frame or two off).
    func expectPreview(_ number: Int, in picture: CGRect = FrameCode.whole, tolerance: Int = 5, file: StaticString = #filePath, line: UInt = #line) throws {
        // With no panel open the play sign lies over the picture.
        if !app.buttons["panel.done"].exists { try open("Видео") }
        var last: Int?
        if wait(15, { last = self.previewCode(in: picture); return last.map { abs($0 - number) <= tolerance } ?? false }) { return }
        screenshot("preview")
        XCTFail("The preview shows frame \(last.map(String.init) ?? "none"), not \(number)", file: file, line: line)
        throw NotFound(description: "frame \(number)")
    }

    // MARK: What is saved

    /// Folder of the app's data. The simulator keeps it next to that of the test runner.
    private var container: URL? {
        let all = URL(fileURLWithPath: NSHomeDirectory()).deletingLastPathComponent()
        let folders = (try? FileManager.default.contentsOfDirectory(at: all, includingPropertiesForKeys: nil)) ?? []
        return folders.first { FileManager.default.fileExists(atPath: $0.appendingPathComponent("Documents/Media").path) }
    }

    /// The project saved last.
    var project: [String: Any] {
        guard let root = container?.appendingPathComponent("Documents/Projects"),
              let folders = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return [:] }
        let files = folders.map { $0.appendingPathComponent("project.json") }.filter { FileManager.default.fileExists(atPath: $0.path) }
        func date(_ u: URL) -> Date { (try? FileManager.default.attributesOfItem(atPath: u.path)[.modificationDate] as? Date) ?? .distantPast }
        guard let newest = files.max(by: { date($0) < date($1) }), let data = try? Data(contentsOf: newest) else { return [:] }
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }

    func list(_ key: String) -> [[String: Any]] { project[key] as? [[String: Any]] ?? [] }
    var clips: [[String: Any]] { list("clips") }
    func number(_ item: [String: Any]?, _ key: String) -> Double { (item?[key] as? NSNumber)?.doubleValue ?? .nan }

    /// Waits until the saved project fits (it is saved a second and a half after a change).
    func waitForProject(_ what: String, _ seconds: Double = 20, file: StaticString = #filePath, line: UInt = #line, _ fits: () -> Bool) throws {
        do {
            try waitFor(what, seconds, file: file, line: line, fits)
        } catch {
            print("UITEST-PROJECT \(name): \(String(describing: project).prefix(3000))")
            throw error
        }
    }

    func waitForParts(_ count: Int, _ seconds: Double = 60, file: StaticString = #filePath, line: UInt = #line) throws {
        try waitForProject("\(count) parts", seconds, file: file, line: line) { self.clips.count == count }
    }

    // MARK: Export

    /// Exports with the chosen options and returns a copy of the finished file.
    func export(_ options: [String] = ["720p"], name: String, seconds: Double = 600) throws -> URL {
        app.buttons["editor.export"].tap()
        for o in options { try tap(o) }
        screenshot("export-options")
        app.buttons["export.save"].tap()
        return try finishedFile(name, seconds: seconds)
    }

    /// Waits for the window with the result and takes the file from it.
    func finishedFile(_ name: String, seconds: Double) throws -> URL {
        let end = Date().addingTimeInterval(seconds)
        while !app.descendants(matching: .any)["result.share"].exists {
            allowSystemRequests(0.2)
            if Date() > end {
                screenshot("export-missing")
                XCTFail("No finished video after \(Int(seconds)) s")
                throw NotFound(description: "export")
            }
            RunLoop.current.run(until: Date().addingTimeInterval(1))
        }
        screenshot("result-" + name)
        let folder = try XCTUnwrap(container?.appendingPathComponent("tmp"))
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter { $0.lastPathComponent.hasPrefix("Mariko-") }
        func date(_ u: URL) -> Date { (try? FileManager.default.attributesOfItem(atPath: u.path)[.modificationDate] as? Date) ?? .distantPast }
        let file = try XCTUnwrap(files.max { date($0) < date($1) })
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent(name + "." + file.pathExtension)
        try? FileManager.default.removeItem(at: copy)
        try FileManager.default.copyItem(at: file, to: copy)
        // Not the button of the panel under this window.
        let done = app.buttons["result.done"]
        try waitFor("the button that closes the result") { done.exists }
        try reveal(done, "Готово")
        done.tap()
        try waitFor("the editor") { !self.app.descendants(matching: .any)["result.share"].exists }
        return copy
    }

    // MARK: Pictures

    func screenshot(_ title: String) { save(XCUIScreen.main.screenshot().pngRepresentation, as: title) }

    /// Keeps a frame of a finished file beside the screenshots.
    func keep(_ frame: CGImage?, as title: String) { if let frame { save(UIImage(cgImage: frame).pngData(), as: title) } }

    private func save(_ picture: Data?, as title: String) {
        shot += 1
        guard let folder = Self.screensFolder else { return }
        let test = name.split(whereSeparator: { " ]".contains($0) }).last.map(String.init) ?? "test"
        try? picture?.write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(test)-\(String(format: "%02d", shot))-\(title).png"))
    }

    /// A picture for docs/design-screens, under the name shared with the Android version.
    func designShot(_ name: String, after seconds: Double = 1, of image: XCUIScreenshot? = nil) {
        guard let folder = Self.screensFolder else { return }
        if image == nil, seconds > 0 { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }
        let dir = URL(fileURLWithPath: folder).appendingPathComponent("design")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? (image ?? XCUIScreen.main.screenshot()).pngRepresentation.write(to: dir.appendingPathComponent(name + ".png"))
    }
}
