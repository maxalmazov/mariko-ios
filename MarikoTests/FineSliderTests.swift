import Foundation
import Testing
@testable import Mariko

@Suite("Fine size slider")
struct FineSliderTests {
    @Test func sliderValuesSnapToTenths() {
        #expect(FineSliderRow.snapped(8.04, step: 0.1, in: 2...30) == 8.0)
        #expect(FineSliderRow.snapped(8.06, step: 0.1, in: 2...30) == 8.1)
        #expect(FineSliderRow.snapped(12.349, step: 0.1, in: 2...30) == 12.3)
    }

    @Test func buttonsMoveByOneStep() {
        #expect(FineSliderRow.stepped(8.0, by: 1, step: 0.1, in: 2...30) == 8.1)
        #expect(FineSliderRow.stepped(8.0, by: -1, step: 0.1, in: 2...30) == 7.9)
        // A value left between steps by an older version moves to the next tenth, not by a big jump.
        #expect(FineSliderRow.stepped(7.5, by: 1, step: 0.1, in: 2...16) == 7.6)
    }

    @Test func valuesStayInsideTheRange() {
        #expect(FineSliderRow.stepped(30, by: 1, step: 0.1, in: 2...30) == 30)
        #expect(FineSliderRow.stepped(2, by: -1, step: 0.1, in: 2...30) == 2)
        #expect(FineSliderRow.snapped(40, step: 0.1, in: 2...16) == 16)
    }

    @Test func tenPressesAddExactlyOne() {
        var v = 5.0
        for _ in 0..<10 { v = FineSliderRow.stepped(v, by: 1, step: 0.1, in: 2...30) }
        #expect(v == 6.0)
    }
}
