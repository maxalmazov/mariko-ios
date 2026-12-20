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
        #expect(SubtitleRenderer.fittingSize("Hello world", style: style(6), canvas: canvas, upTo: 16) == 16)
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

    @MainActor
    @Test func titleSizeIsLimitedToTheFrame() {
        let ed = Editor()
        let short = TextTitle(text: "Hi", start: 0, end: 3)
        let long = TextTitle(text: "Supercalifragilistic", start: 0, end: 3)
        #expect(ed.largestSize(of: long) < 30)
        #expect(ed.largestSize(of: long) < ed.largestSize(of: short))
    }
}
