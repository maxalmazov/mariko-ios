import Foundation
import Testing
@testable import Mariko

@Suite("Overlay window trimming")
struct OverlayItemTests {
    private func makeOverlay() -> OverlayItem {
        var item = OverlayItem(file: "w.mov", name: "W", duration: 4, srcDuration: 10, dispW: 1080, dispH: 1920, hasAudio: true)
        item.start = 3
        item.srcStart = 2
        return item
    }

    @Test func trimStartKeepsTheRightEdge() {
        var item = makeOverlay()
        let end = item.end
        item.trimStart(by: 1)
        #expect(item.start == 4)
        #expect(item.srcStart == 3)
        #expect(item.duration == 3)
        #expect(item.end == end)
    }

    @Test func trimStartCanExtendBackToTheSourceStart() {
        var item = makeOverlay()
        item.trimStart(by: -10)
        // Limited by the source (2 s before) and the timeline (3 s before): the source wins.
        #expect(item.srcStart == 0)
        #expect(item.start == 1)
        #expect(item.duration == 6)
    }

    @Test func trimStartLeavesTheShortestWindow() {
        var item = makeOverlay()
        item.trimStart(by: 100)
        #expect(abs(item.duration - OverlayItem.minimumDuration) < 1e-9)
    }

    @Test func trimEndIsLimitedBySourceAndTimeline() {
        var item = makeOverlay()
        item.trimEnd(by: 100, timelineLength: 20)
        #expect(item.duration == 8)
        item.trimEnd(by: 100, timelineLength: 5)
        #expect(item.duration == 2)
        item.trimEnd(by: -100, timelineLength: 20)
        #expect(abs(item.duration - OverlayItem.minimumDuration) < 1e-9)
    }
}
