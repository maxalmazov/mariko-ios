import CoreImage
import Foundation
import Testing
@testable import Mariko

@Suite("Filters")
struct FilterTests {
    @Test func originalIsTheIdentity() {
        #expect(Filters.matrix(0) == Filters.identity)
    }

    @Test func mixingBlendsMatrices() {
        let target = Filters.matrix(4)
        #expect(Filters.mix(Filters.identity, target, 0) == Filters.identity)
        #expect(Filters.mix(Filters.identity, target, 1) == target)
    }

    @Test func chainWithIdentityChangesNothing() {
        let m = Filters.sat(0.5)
        let chained = Filters.chain(m, Filters.identity)
        for (a, b) in zip(chained, m) { #expect(abs(a - b) < 1e-9) }
    }

    @Test func everyFilterHasAName() {
        for id in Filters.colorNames.indices { #expect(!Filters.name(id).isEmpty) }
        for id in Filters.stylizedIDs {
            #expect(Filters.isStyle(id))
            #expect(!Filters.name(id).isEmpty)
        }
    }

    @Test func filtersKeepTheImageSize() {
        let input = CIImage(color: CIColor(red: 0.6, green: 0.3, blue: 0.2)).cropped(to: CGRect(x: 0, y: 0, width: 64, height: 48))
        for id in Array(Filters.colorNames.indices) + Filters.stylizedIDs {
            let out = FilterRenderer.apply(id, pct: 100, to: input)
            #expect(out.extent.width <= 64.5 && out.extent.height <= 48.5, "filter \(id)")
        }
        #expect(FilterRenderer.apply(3, pct: 0, to: input) === input)
    }
}
