import Combine
import CoreGraphics
import Foundation
import Testing
@testable import Mariko

@Suite("Two fingers on the video")
@MainActor
struct FingerPairTests {
    private func opened(from start: CGFloat, to end: CGFloat) -> [Double] {
        var pair = FingerPair(CGPoint(x: 100 - start / 2, y: 50), CGPoint(x: 100 + start / 2, y: 50)), out: [Double] = []
        for k in 1...20 {
            let d = start + (end - start) * CGFloat(k) / 20
            pair.move(CGPoint(x: 100 - d / 2, y: 50), CGPoint(x: 100 + d / 2, y: 50))
            out.append(pair.magnification)
        }
        #expect(pair.degrees == 0)
        return out
    }

    @Test func theSizeFollowsTheDistance() throws {
        #expect(abs(try #require(opened(from: 100, to: 200).last) - 2) < 0.001)
        #expect(abs(try #require(opened(from: 200, to: 100).last) - 0.5) < 0.001)
    }

    /// Five points between the fingers must not make a text forty times as large.
    @Test func fingersThatStartCloseDoNotJump() throws {
        let sizes = opened(from: 5, to: 125)
        #expect(abs(try #require(sizes.last) - 3) < 0.001)
        #expect(zip([1] + sizes, sizes).allSatisfy { $1 > $0 && $1 - $0 < 0.2 })
    }

    @Test func aSmallTurnIsNotMeant() {
        var pair = FingerPair(CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 0))
        func turn(_ degrees: Double) { pair.move(.zero, CGPoint(x: 100 * cos(degrees * .pi / 180), y: 100 * sin(degrees * .pi / 180))) }
        turn(5)
        #expect(pair.degrees == 0)
        turn(-6)
        #expect(pair.degrees == 0)
        for d in stride(from: 0.0, through: 98, by: 7) { turn(d) }
        #expect(abs(pair.degrees - 90) < 0.01, "\(pair.degrees)")
        // Over the half circle, without a leap back.
        for d in stride(from: 98.0, through: 208, by: 10) { turn(d) }
        #expect(abs(pair.degrees - 200) < 0.01, "\(pair.degrees)")
        #expect(abs(pair.magnification - 1) < 0.001)
    }

    @Test func theSelectedObjectIsMeant() {
        let text = LayerRef.title(UUID())
        func at(_ layer: LayerRef, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> PlacedLayer {
            PlacedLayer(layer: layer, center: CGPoint(x: x, y: y), size: CGSize(width: w, height: h), rotation: 0)
        }
        let placed = [at(.window(0), 100, 300, 180, 100), at(text, 100, 100, 60, 20)]
        func between(_ a: CGPoint, _ b: CGPoint, _ selected: LayerRef?) -> LayerRef? { Editor.layer(between: a, b, selected: selected, placed: placed) }
        // Around a small text and nowhere near it.
        #expect(between(CGPoint(x: 100, y: 20), CGPoint(x: 100, y: 180), text) == text)
        #expect(between(CGPoint(x: 10, y: 190), CGPoint(x: 190, y: 190), text) == text)
        // Both fingers on another object.
        #expect(between(CGPoint(x: 60, y: 300), CGPoint(x: 140, y: 300), text) == .window(0))
        // Nothing is selected: what is between the fingers.
        #expect(between(CGPoint(x: 20, y: 100), CGPoint(x: 180, y: 100), nil) == text)
        #expect(between(CGPoint(x: 10, y: 190), CGPoint(x: 190, y: 190), nil) == nil)
        // The selected one is not on the screen now.
        #expect(between(CGPoint(x: 60, y: 300), CGPoint(x: 140, y: 300), .subtitle) == .window(0))
    }
}

@Suite("A pinch on the main screen", .serialized)
@MainActor
struct PinchTests {
    private func editor() -> (Editor, UUID) {
        let ed = Editor()
        ed.project = TestMedia.project(file: "a.mp4", duration: 8)
        ed.project.titles = [TextTitle(RichText("Hi"), start: 0, end: 6)]
        let id = ed.project.titles[0].id
        ed.openLayer(.title(id))
        return (ed, id)
    }

    @Test func itIsToldFromItsBeginningAndIsNotATap() {
        let (ed, id) = editor(), size = CGSize(width: 300, height: 500)
        var told: [String] = []
        let listener = ed.layerTouches.sink { touch in
            guard touch.layer == .title(id) else { return }
            switch touch.phase {
            case .pinch(let m, _): told.append(String(format: "%.1f", m ?? 0))
            case .end: told.append("end")
            default: told.append("other")
            }
        }
        defer { listener.cancel() }
        #expect(ed.startPinch(CGPoint(x: 100, y: 400), CGPoint(x: 200, y: 400), on: size, scale: 2) && ed.pinched == .title(id))
        #expect(told.isEmpty && !ed.isTapOfAPinch)
        var pair = FingerPair(CGPoint(x: 100, y: 400), CGPoint(x: 200, y: 400))
        pair.move(CGPoint(x: 50, y: 400), CGPoint(x: 250, y: 400))
        ed.movePinch(pair)
        #expect(ed.isTapOfAPinch)
        ed.endPinch()
        ed.endPinch()
        #expect(told == ["1.0", "2.0", "end"] && ed.pinched == nil && ed.isTapOfAPinch)
    }

    @Test func theModesHaveTheirOwnFingers() {
        let (ed, _) = editor()
        ed.open(.arrange)
        #expect(!ed.startPinch(CGPoint(x: 100, y: 100), CGPoint(x: 200, y: 100), on: CGSize(width: 300, height: 500), scale: 2))
        ed.closeFocus(.keep)
        ed.isPanelExpanded = true
        #expect(!ed.startPinch(CGPoint(x: 100, y: 100), CGPoint(x: 200, y: 100), on: CGSize(width: 300, height: 500), scale: 2), "The panel lies over the video")
    }
}

@Suite("Zoom of a text")
struct TextZoomTests {
    @Test func theZoomEndsWhereTheTextLeavesTheFrame() throws {
        for canvas in [CGSize(width: 1080, height: 1920), CGSize(width: 1920, height: 1080)] {
            for text in ["Привет", "A", "Several lines\nof a text\nof a title", Array(repeating: "line", count: 40).joined(separator: "\n")] {
                let t = RichText(text), most = t.usefulScale(canvas: canvas)
                #expect(most <= t.maxScale(canvas: canvas) && most > 0.2)
                var s = TextTitle.defaultStyle
                s.scale = most
                let size = try #require(t.render(style: s, canvas: canvas)).size
                #expect(size.width <= canvas.width * 1.51 && (size.height <= canvas.height * 1.51 || most == 0.4), "\(text) \(size)")
            }
        }
        // A title from before that is larger stays as it is.
        var old = TextTitle(RichText("Привет"), start: 0, end: 3)
        old.style.scale = old.maxScale(canvas: CGSize(width: 1080, height: 1920))
        #expect(old.usefulScale(canvas: CGSize(width: 1080, height: 1920)) == old.style.scale)
    }

    /// Every size has its own picture, whatever is in the cache already.
    @Test func aPictureOfAnotherSizeIsNeverShown() throws {
        let canvas = CGSize(width: 300, height: 500)
        for rich in [nil, RichText("Size \(UUID().uuidString.prefix(4))")] {
            var t = TextTitle(text: rich?.text ?? "Old \(UUID().uuidString.prefix(4))", start: 0, end: 3)
            t.rich = rich
            t.style.scale = 1
            let one = try #require(TitleImages.render(t, canvas: canvas)).size
            for scale in [1.25, 1.37, 2, 0.5, 0.75, 1.25] {
                t.style.scale = scale
                let size = try #require(TitleImages.render(t, canvas: canvas)).size
                #expect(abs(size.width / one.width - scale) < 0.03, "\(scale): \(one) → \(size)")
            }
        }
        // The look of the letters far into the text.
        var t = TextTitle(RichText(runs: [.init(text: "aaaaaaaaaaaa ", look: .init()), .init(text: "bbb", look: .init())]), start: 0, end: 3)
        let before = try #require(TitleImages.render(t, canvas: canvas))
        t.rich?.runs[1].look.size = 64
        #expect(try #require(TitleImages.render(t, canvas: canvas)).image !== before.image)
    }

    /// The picture is drawn again a few times, not on every step, and is never seen stretched much.
    @Test func aGestureDrawsFewPictures() {
        var drawn = Set<Double>()
        for k in 0...400 {
            let now = 0.2 * pow(20, Double(k) / 400), zoom = LiveTransform.drawnZoom(from: 0.2, now: now)
            drawn.insert(zoom)
            #expect(now / zoom <= 1.5001)
        }
        #expect(drawn.count <= 5)
        #expect(LiveTransform.drawnZoom(from: 2, now: 0.3) == 2, "A smaller text needs no new picture")
    }
}
