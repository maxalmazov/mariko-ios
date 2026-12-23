import Foundation
import Testing
@testable import Mariko

@Suite("Introduction", .serialized)
@MainActor
struct TourTests {
    @Test func onlyNewUsersWithNothingOpenSeeIt() {
        #expect(Tour.isOffered(seen: false, savedProjects: 0, projectIsEmpty: true))
        #expect(!Tour.isOffered(seen: true, savedProjects: 0, projectIsEmpty: true))
        #expect(!Tour.isOffered(seen: false, savedProjects: 1, projectIsEmpty: true))
        #expect(!Tour.isOffered(seen: false, savedProjects: 0, projectIsEmpty: false))
    }

    @Test func settingsFromOlderVersionsCountAsSeen() throws {
        #expect(!AppPrefs().tourSeen)
        #expect(try JSONDecoder().decode(AppPrefs.self, from: Data(#"{"maxChars": 30}"#.utf8)).tourSeen)
        var p = AppPrefs()
        p.tourSeen = false
        #expect(!(try JSONDecoder().decode(AppPrefs.self, from: JSONEncoder().encode(p)).tourSeen))
    }

    @Test func itHasAtMostFiveRussianSteps() {
        #expect((1...5).contains(Tour.steps.count))
        for s in Tour.steps {
            #expect(s.title.range(of: "[А-Яа-я]", options: .regularExpression) != nil)
            #expect(s.text.range(of: "[А-Яа-я]", options: .regularExpression) != nil)
        }
    }

    @Test func itCanBeWalkedThroughSkippedAndOpenedAgain() {
        let ed = Editor()
        let old = ed.prefs
        defer { ed.prefs = old }
        ed.prefs.tourSeen = false
        ed.tourRequested = true
        ed.startRequestedTour()
        #expect(ed.tourStep == 0)
        for _ in 1..<Tour.steps.count { ed.nextTourStep() }
        #expect(ed.tourStep == Tour.steps.count - 1)
        ed.nextTourStep()
        #expect(ed.tourStep == nil && ed.prefs.tourSeen)
        ed.tourRequested = true
        ed.startRequestedTour()
        ed.endTour()
        #expect(ed.tourStep == nil)
    }
}
