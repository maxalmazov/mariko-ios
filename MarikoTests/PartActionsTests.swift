import Foundation
import Testing
@testable import Mariko

@Suite("Actions of a part")
struct PartActionsTests {
    @Test func everyActionOfAVideoPartIsReachable() {
        let shown = PartActionLayout.all(isPhoto: false)
        #expect(Set(shown) == Set(PartAction.allCases))
        #expect(shown.count == Set(shown).count)
    }

    @Test func everyActionOfAPhotoPartIsReachable() {
        let shown = PartActionLayout.all(isPhoto: true)
        #expect(shown.count == Set(shown).count)
        // What a photo cannot have: zoom points (it has its own motion), its own speed and volume, shake, faces to follow, speech, a frame to freeze.
        let impossible: Set<PartAction> = [.zoom, .speed, .volume, .stabilize, .reframe, .pauses, .fillers, .transcript, .soundCheck, .freeze]
        #expect(Set(shown) == Set(PartAction.allCases).subtracting(impossible))
    }

    @Test func theMostUsedActionsComeFirst() {
        #expect(PartActionLayout.main(isPhoto: false) == [.split, .speed, .volume, .frame, .filters, .duplicate, .delete])
        #expect(PartActionLayout.main(isPhoto: true) == [.split, .frame, .filters, .duplicate, .delete])
        #expect(PartActionLayout.more(isPhoto: false).map(\.group) == [.picture, .speech, .order])
    }

    @Test func tilesAreLargeEnoughToTouch() {
        #expect(ActionGrid.minTile.width >= 44 && ActionGrid.minTile.height >= 44)
    }

    @Test func groupsHaveRussianTitles() {
        for g in PartActionLayout.Group.allCases { #expect(g.title.range(of: "[А-Яа-я]", options: .regularExpression) != nil) }
    }
}
