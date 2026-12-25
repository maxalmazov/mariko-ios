import CoreGraphics
import Foundation
import Testing
@testable import Mariko

@Suite("Formatting and output size")
struct FormattingTests {
    @Test func timeFormats() {
        #expect(TimeFmt.clock(65.9) == "1:05")
        #expect(TimeFmt.tenths(65.42) == "1:05,4")
        #expect(TimeFmt.precise(65.427) == "1:05,42")
        #expect(TimeFmt.clock(-3) == "0:00")
        #expect(TimeFmt.decimal(1.44) == "1,4")
        #expect(TimeFmt.decimal(-0.5, places: 2) == "-0,50")
    }

    @Test func speedLabels() {
        #expect(SpeedFmt.label(2) == "2×")
        #expect(SpeedFmt.label(0.5) == "0,5×")
    }

    @Test func autoAspectFollowsTheVideo() {
        #expect(OutputSpec.aspect(dispW: 1920, dispH: 1080, index: 0) == 1920.0 / 1080.0)
        #expect(OutputSpec.aspect(dispW: 1920, dispH: 1080, index: 1) == 9.0 / 16.0)
    }

    @Test func outputSizeUsesTheShortSide() {
        #expect(OutputSpec.size(dispW: 1080, dispH: 1920, index: 1, quality: 1080) == CGSize(width: 1080, height: 1920))
        #expect(OutputSpec.size(dispW: 1920, dispH: 1080, index: 2, quality: 720) == CGSize(width: 1280, height: 720))
    }

    @Test func autoSizeNeverUpscales() {
        #expect(OutputSpec.size(dispW: 640, dispH: 360, index: 0, quality: 2160) == CGSize(width: 640, height: 360))
    }

    @Test func outputSizeIsEven() {
        let size = OutputSpec.size(dispW: 1001, dispH: 999, index: 0, quality: 1080)
        #expect(Int(size.width) % 2 == 0 && Int(size.height) % 2 == 0)
    }

    @Test func easingIsClampedAndSmooth() {
        #expect(Transitions.ease(-1) == 0)
        #expect(Transitions.ease(2) == 1)
        #expect(Transitions.ease(0.5) == 0.5)
        #expect(Transitions.ease(0.1) < 0.1)
    }

    @Test func safeSubscript() {
        let list = [1, 2, 3]
        #expect(list[safe: 1] == 2)
        #expect(list[safe: 3] == nil)
        #expect(list[safe: -1] == nil)
    }
}
