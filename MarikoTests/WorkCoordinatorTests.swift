import Foundation
import Testing
import os
@testable import Mariko

@MainActor
final class FakeIdleTimer: IdleTimerControlling {
    var isIdleTimerDisabled: Bool
    init(_ value: Bool) { isIdleTimerDisabled = value }
}

@MainActor
@Suite("Long operations")
struct WorkCoordinatorTests {
    private func makeCoordinator(idle: FakeIdleTimer, errors: @escaping @MainActor (Error) -> Void = { _ in }) -> (WorkCoordinator, () -> WorkProgress?) {
        var shown: WorkProgress?
        let c = WorkCoordinator(idleTimer: idle, onChange: { shown = $0 }, onError: errors)
        return (c, { shown })
    }

    @Test func staleOperationCannotCloseTheNewerCard() async {
        let idle = FakeIdleTimer(false)
        let (c, shown) = makeCoordinator(idle: idle)
        let releaseA = Gate(), releaseB = Gate()
        let aDone = Gate()
        c.start(WorkProgress(title: "A")) { _ in
            await releaseA.wait()
            aDone.open()
        }
        c.start(WorkProgress(title: "B")) { _ in await releaseB.wait() }
        // A was cancelled by B but finishes its work late.
        releaseA.open()
        await aDone.wait()
        for _ in 0..<20 { await Task.yield() }
        #expect(shown()?.title == "B")
        #expect(c.isRunning)
        releaseB.open()
        #expect(await eventually { shown() == nil })
        #expect(!c.isRunning)
    }

    @Test func staleProgressUpdatesAreIgnored() async {
        let (c, shown) = makeCoordinator(idle: FakeIdleTimer(false))
        let keepA = Gate(), keepB = Gate()
        let staleReporter = Gate()
        let aReporter = OSAllocatedUnfairLock<WorkReporter?>(initialState: nil)
        c.start(WorkProgress(title: "A")) { report in
            aReporter.withLock { $0 = report }
            staleReporter.open()
            await keepA.wait()
        }
        await staleReporter.wait()
        c.start(WorkProgress(title: "B")) { report in
            report.message("from B")
            await keepB.wait()
        }
        #expect(await eventually { shown()?.message == "from B" })
        let stale = aReporter.withLock { $0 }
        stale?.message("from A")
        stale?.fraction(0.9)
        for _ in 0..<20 { await Task.yield() }
        #expect(shown()?.message == "from B")
        #expect(shown()?.fraction == nil)
        keepA.open()
        keepB.open()
        #expect(await eventually { !c.isRunning })
    }

    @Test(arguments: [false, true])
    func idleTimerIsRestored(initial: Bool) async {
        let idle = FakeIdleTimer(initial)
        let (c, _) = makeCoordinator(idle: idle)
        let release = Gate()
        c.start(WorkProgress(title: "Export", keepsScreenOn: true)) { _ in await release.wait() }
        #expect(idle.isIdleTimerDisabled)
        // A second operation while the first runs keeps the original value to restore.
        c.start(WorkProgress(title: "Export 2", keepsScreenOn: true)) { _ in await release.wait() }
        release.open()
        #expect(await eventually { !c.isRunning })
        #expect(idle.isIdleTimerDisabled == initial)
    }

    @Test func failureIsReportedOnceAndCleansUp() async {
        struct Boom: Error {}
        let idle = FakeIdleTimer(false)
        var reported = 0
        let (c, shown) = makeCoordinator(idle: idle, errors: { _ in reported += 1 })
        c.start(WorkProgress(title: "Fail", keepsScreenOn: true)) { _ in throw Boom() }
        #expect(await eventually { !c.isRunning })
        #expect(reported == 1)
        #expect(shown() == nil)
        #expect(!idle.isIdleTimerDisabled)
    }

    @Test func cancelStopsTheWorkAndClosesTheCard() async {
        let idle = FakeIdleTimer(false)
        let (c, shown) = makeCoordinator(idle: idle)
        let sawCancellation = Gate()
        c.start(WorkProgress(title: "Long", keepsScreenOn: true)) { _ in
            while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
            sawCancellation.open()
        }
        c.cancel()
        #expect(shown() == nil)
        #expect(!idle.isIdleTimerDisabled)
        await sawCancellation.wait()
    }

    @Test func rapidOperationsEndWithTheLastOne() async {
        let (c, shown) = makeCoordinator(idle: FakeIdleTimer(false))
        let release = Gate()
        for i in 0..<10 { c.start(WorkProgress(title: "Op \(i)")) { _ in await release.wait() } }
        #expect(shown()?.title == "Op 9")
        release.open()
        #expect(await eventually { shown() == nil && !c.isRunning })
    }

    @Test func backgroundPolicyFollowsTheKindOfWork() {
        #expect(WorkProgress(title: "Export", keepsScreenOn: true).background == .cancel)
        #expect(WorkProgress(title: "Recognition").background == .finishIfPossible)
        #expect(WorkProgress(title: "Draft", background: .cancel).background == .cancel)
    }
}
