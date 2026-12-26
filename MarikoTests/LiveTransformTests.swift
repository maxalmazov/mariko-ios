import CoreGraphics
import Foundation
import Testing
@testable import Mariko

@Suite("Two-finger resize and turn")
struct LiveTransformTests {
    @Test func sizeFollowsTheFingersAndStaysInRange() {
        #expect(LiveTransform.size(from: 8, magnification: 1.5, in: 2...30) == 12)
        #expect(LiveTransform.size(from: 8, magnification: 10, in: 2...30) == 30)
        #expect(LiveTransform.size(from: 8, magnification: 0.01, in: 2...16) == 2)
    }

    @Test func drawnSizeTimesRemainderIsTheSizeUnderTheFingers() {
        // Smooth growth: the picture at the rounded size, scaled by the remainder, is exactly the finger size.
        for size in stride(from: 2.0, through: 30.0, by: 0.037) {
            let shown = LiveTransform.rounded(size) * LiveTransform.remainder(of: size)
            #expect(abs(shown - size) < 1e-9)
            #expect(abs(LiveTransform.remainder(of: size) - 1) < 0.03)
        }
    }

    @Test func sizeIsSavedInTenths() {
        #expect(LiveTransform.rounded(8.04) == 8.0)
        #expect(LiveTransform.rounded(8.06) == 8.1)
    }

    @Test func angleIsWholeDegreesAndSnapsToStraight() {
        #expect(LiveTransform.angle(from: 0, turn: 3.2) == 0)
        #expect(LiveTransform.angle(from: 0, turn: -3.9) == 0)
        #expect(LiveTransform.angle(from: 10, turn: 5.4) == 15)
        #expect(LiveTransform.angle(from: 170, turn: 20) == -170)
        #expect(LiveTransform.angle(from: -170, turn: -20) == 170)
        #expect(LiveTransform.angle(from: 0, turn: 725) == 5)
    }

    @Test func positionMovesWithTheFingerInsideTheFrame() {
        #expect(LiveTransform.position(from: 50, moved: 100, length: 400) == 75)
        #expect(LiveTransform.position(from: 90, moved: 400, length: 400) == 100)
        #expect(LiveTransform.position(from: 10, moved: -400, length: 400) == 0)
        #expect(LiveTransform.position(from: 30, moved: 50, length: 0) == 30)
    }
}

@Suite("Subtitle preview picture", .serialized)
@MainActor
struct SubtitlePreviewTests {
    @Test func movingOrTurningTheSubtitleReusesThePicture() throws {
        let cache = SubtitleImageCache.shared
        cache.clear()
        let canvas = CGSize(width: 320, height: 640)
        var s = StyleSettings()
        let a = try #require(cache.render("Hello world", style: s, canvas: canvas, active: -1))
        s.posXPct = 25
        s.posPct = 10
        s.rotDeg = 20
        let b = try #require(cache.render("Hello world", style: s, canvas: canvas, active: -1))
        #expect(a.image === b.image)
        #expect(b.center == CGPoint(x: 80, y: 64))
        #expect(b.rotation == 20)
        // The same place as the export renderer.
        let full = try #require(SubtitleRenderer.render("Hello world", style: s, canvas: canvas, active: -1))
        #expect(full.center == b.center)
        #expect(full.size == b.size)
        cache.clear()
    }

    @Test func aPictureDrawnInTheBackgroundIsReusedOnRelease() throws {
        let cache = SubtitleImageCache.shared
        cache.clear()
        let canvas = CGSize(width: 320, height: 640)
        var s = StyleSettings()
        s.sizePct = 9.3
        let drawn = try #require(SubtitleRenderer.render("Hello", style: s, canvas: canvas, active: -1))
        s.posPct = 30
        cache.store(drawn, text: "Hello", style: s, canvas: canvas, active: -1)
        let shown = try #require(cache.render("Hello", style: s, canvas: canvas, active: -1))
        #expect(shown.image === drawn.image)
        #expect(shown.center == CGPoint(x: 160, y: 192))
        cache.clear()
    }

    @Test func titlePictureIsOnlyLookedUpWhileResizing() throws {
        let canvas = CGSize(width: 320, height: 640)
        var t = TextTitle(text: "Cached only \(UUID().uuidString)", start: 0, end: 3)
        t.style.sizePct = 11.7
        #expect(TitleImages.cached(t, canvas: canvas) == nil)
        let drawn = try #require(TitleImages.render(t, canvas: canvas))
        t.style.posPct = 20
        let found = try #require(TitleImages.cached(t, canvas: canvas))
        #expect(found.image === drawn.image)
        #expect(found.center.y == 128)
    }

    @Test func aNewSizeDrawsANewPicture() throws {
        let cache = SubtitleImageCache.shared
        cache.clear()
        let canvas = CGSize(width: 320, height: 640)
        var s = StyleSettings()
        let a = try #require(cache.render("Hello", style: s, canvas: canvas, active: -1))
        s.sizePct += 2
        let b = try #require(cache.render("Hello", style: s, canvas: canvas, active: -1))
        #expect(a.image !== b.image)
        #expect(b.size.height > a.size.height)
        cache.clear()
    }
}

@Suite("Text fits the frame")
struct TextFitTests {
    private let canvas = CGSize(width: 1080, height: 1920)

    private func style(_ size: Double) -> StyleSettings {
        var s = StyleSettings()
        s.sizePct = size
        s.hlMode = 0
        return s
    }

    @Test func smallTextFits() {
        #expect(SubtitleRenderer.fits("Hello world", style: style(6), canvas: canvas))
        #expect(SubtitleRenderer.fittingSize("Hello world", style: style(6), canvas: canvas, upTo: 8) == 8)
    }

    @Test func aLongWordStopsTheSize() throws {
        let text = "Extraordinarily"
        #expect(!SubtitleRenderer.fits(text, style: style(30), canvas: canvas))
        let largest = SubtitleRenderer.fittingSize(text, style: style(30), canvas: canvas, upTo: 30)
        #expect(largest < 30)
        #expect(largest >= 2)
        #expect(SubtitleRenderer.fits(text, style: style(largest), canvas: canvas))
        #expect(!SubtitleRenderer.fits(text, style: style(largest + 0.2), canvas: canvas))
        // Tenths, so the saved size matches what is drawn.
        #expect(abs(largest * 10 - (largest * 10).rounded()) < 1e-9)
    }

    @Test func tooLargeTextIsDrawnAtTheLargestSizeThatFits() throws {
        let text = "Extraordinarily long words everywhere"
        let largest = SubtitleRenderer.fittingSize(text, style: style(30), canvas: canvas, upTo: 30)
        let big = try #require(SubtitleRenderer.render(text, style: style(30), canvas: canvas, active: -1))
        let fitted = try #require(SubtitleRenderer.render(text, style: style(largest), canvas: canvas, active: -1))
        #expect(big.size == fitted.size)
        #expect(big.size.width <= canvas.width)
        #expect(big.size.height <= canvas.height)
    }

    @Test func manyLinesStopTheSizeByHeight() {
        let text = Array(repeating: "word", count: 40).joined(separator: " ")
        let largest = SubtitleRenderer.fittingSize(text, style: style(16), canvas: canvas, upTo: 16)
        #expect(largest < 16)
        #expect(SubtitleRenderer.fits(text, style: style(largest), canvas: canvas))
    }
}

@Suite("Zoom like Instagram stories")
struct ZoomTests {
    private let canvas = CGSize(width: 1080, height: 1920)

    @Test func zoomFollowsTheFingersInWholePercent() {
        #expect(LiveTransform.zoom(from: 1, magnification: 1.5, upTo: 8) == 1.5)
        #expect(LiveTransform.zoom(from: 1, magnification: 1.23456, upTo: 8) == 1.23)
        #expect(LiveTransform.zoom(from: 2, magnification: 10, upTo: 3) == 3)
        #expect(LiveTransform.zoom(from: 1, magnification: 0.01, upTo: 8) == 0.2)
    }

    @Test func zoomKeepsTheLineBreaks() throws {
        var s = StyleSettings()
        s.hlMode = 0
        s.sizePct = 5
        let text = "One two three four five six seven eight nine ten"
        let one = try #require(SubtitleRenderer.render(text, style: s, canvas: canvas, active: -1))
        s.scale = 2
        let two = try #require(SubtitleRenderer.render(text, style: s, canvas: canvas, active: -1))
        // Twice as large in both directions: the same lines, only enlarged.
        #expect(abs(two.size.width / one.size.width - 2) < 0.05)
        #expect(abs(two.size.height / one.size.height - 2) < 0.05)
        // The same number of lines as at the base size.
        s.scale = 1
        let lines = SubtitleRenderer.lineCount(text, style: s, canvas: canvas)
        #expect(lines >= 2)
    }

    @Test func zoomedTextMayBeWiderThanTheFrame() throws {
        var s = StyleSettings()
        s.hlMode = 0
        s.sizePct = 6
        s.scale = 3
        let r = try #require(SubtitleRenderer.render("Wide subtitle text here", style: s, canvas: canvas, active: -1))
        #expect(r.size.width > canvas.width)
    }

    @Test func zoomIsCappedToKeepThePictureReasonable() throws {
        var s = StyleSettings()
        s.hlMode = 0
        s.sizePct = 6
        let cap = SubtitleRenderer.maxScale("Some words", style: s, canvas: canvas)
        #expect(cap > 1)
        #expect(cap <= 8)
        s.scale = 100
        let r = try #require(SubtitleRenderer.render("Some words", style: s, canvas: canvas, active: -1))
        #expect(r.size.width <= 2 * canvas.height + 2)
    }

    @Test func olderStylesWithoutZoomOpenAtOneHundredPercent() throws {
        var s = StyleSettings()
        s.sizePct = 9
        var json = try #require(String(data: JSONEncoder().encode(s), encoding: .utf8))
        json = json.replacingOccurrences(of: #","scale":1"#, with: "").replacingOccurrences(of: #""scale":1,"#, with: "")
        #expect(!json.contains("scale"))
        let decoded = try JSONDecoder().decode(StyleSettings.self, from: Data(json.utf8))
        #expect(decoded.scale == 1)
        #expect(decoded.sizePct == 9)
        // A style missing several fields still opens with defaults.
        let partial = try JSONDecoder().decode(StyleSettings.self, from: Data(#"{"sizePct":7}"#.utf8))
        #expect(partial.sizePct == 7)
        #expect(partial == { var d = StyleSettings(); d.sizePct = 7; return d }())
    }
}

@Suite("The way of fingers")
struct FingerWayTests {
    @Test func aWholeGestureIsUsedAsItIs() {
        var way = FingerWay()
        #expect(way.magnified(1.01) == 1.01 && way.magnified(2) == 2)
        #expect(way.turned(1) == 1 && way.turned(-40) == -40)
        #expect(way.moved(CGSize(width: 3, height: 0)) == CGSize(width: 3, height: 0) && way.moved(CGSize(width: 90, height: 8)).width == 90)
    }

    /// The gesture goes on after the object was saved and taken again: only what comes from now on is applied. Before, the whole way was
    /// applied once more, and a text at 200 % jumped to 400 %.
    @Test func aGestureBrokenOffInTheMiddleDoesNotJump() {
        var scale = 1.0, way = FingerWay()
        for m in stride(from: 1.0, through: 2, by: 0.02) { scale = LiveTransform.zoom(from: 1, magnification: way.magnified(m), upTo: 8) }
        #expect(abs(scale - 2) < 0.03)
        let taken = scale
        way = FingerWay()
        var last = taken
        for m in stride(from: 2.02, through: 3, by: 0.02) {
            let now = LiveTransform.zoom(from: taken, magnification: way.magnified(m), upTo: 8)
            #expect(abs(now - last) < 0.06, "\(last) → \(now)")
            last = now
        }
        #expect(abs(last - 3) < 0.05)
        way = FingerWay()
        #expect(way.moved(CGSize(width: 120, height: -50)) == .zero && way.moved(CGSize(width: 125, height: -50)) == CGSize(width: 5, height: 0))
        #expect(way.turned(80) == 0 && way.turned(85) == 5)
    }
}
