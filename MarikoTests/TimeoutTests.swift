import Foundation
import Testing
import os
@testable import Mariko

private struct Boom: Error, Equatable {}

@Suite("Timeouts")
struct TimeoutTests {
    @Test func resultBeforeTheDeadline() async throws {
        #expect(try await withTimeout(5) { 42 } == 42)
    }

    @Test func errorBeforeTheDeadlineIsPassedOn() async {
        await #expect(throws: Boom()) {
            _ = try await withTimeout(5) { () async throws -> Int in throw Boom() }
        }
    }

    @Test func cooperativeJobTimesOut() async {
        let start = Date()
        await #expect(throws: TimeoutError.self) {
            _ = try await withTimeout(0.2) { () async throws -> Int in
                try await Task.sleep(for: .seconds(60))
                return 1
            }
        }
        #expect(Date().timeIntervalSince(start) < 2)
    }

    @Test func jobIgnoringCancellationStillTimesOutOnTime() async {
        let release = Gate()
        let finishedLate = Gate()
        let start = Date()
        await #expect(throws: TimeoutError.self) {
            _ = try await withTimeout(0.2) { () async -> Int in
                // Never checks for cancellation: waits until the test lets it go.
                await release.wait()
                finishedLate.open()
                return 1
            }
        }
        #expect(Date().timeIntervalSince(start) < 2)
        // The abandoned job can still end by itself; its result is simply discarded.
        release.open()
        await finishedLate.wait()
    }

    @Test func jobIsCancelledWhenTheTimeoutFires() async {
        let sawCancellation = Gate()
        await #expect(throws: TimeoutError.self) {
            _ = try await withTimeout(0.1) { () async -> Int in
                while !Task.isCancelled { await Task.yield() }
                sawCancellation.open()
                return 1
            }
        }
        await sawCancellation.wait()
    }

    @Test func parentCancellationReturnsAtOnce() async {
        let started = Gate()
        let release = Gate()
        let task = Task {
            try await withTimeout(60) { () async -> Int in
                started.open()
                await release.wait()
                return 1
            }
        }
        await started.wait()
        let start = Date()
        task.cancel()
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(Date().timeIntervalSince(start) < 2)
        release.open()
    }

    @Test func alreadyCancelledCallerDoesNotRunTheTimer() async {
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await withTimeout(60) { () async throws -> Int in
                try await Task.sleep(for: .seconds(60))
                return 1
            }
        }
        await #expect(throws: CancellationError.self) { _ = try await task.value }
    }

    @Test func completionRacingTheTimeoutAlwaysEndsOnce() async {
        // Zero timeout: the job and the timer finish at about the same time, over and over.
        for _ in 0..<200 {
            do {
                let v = try await withTimeout(0) { 7 }
                #expect(v == 7)
            } catch {
                #expect(error is TimeoutError)
            }
        }
    }
}

@Suite("Timeout race")
struct TimeoutRaceTests {
    @Test func manyConcurrentFinishesResumeOnce() async {
        let race = TimeoutRace<Int>()
        // Any of the racing finishes may win; exactly one is delivered, as a value or as an error.
        let outcome: Result<Int, Error>
        do {
            let value: Int = try await withCheckedThrowingContinuation { c in
                race.install(c)
                DispatchQueue.concurrentPerform(iterations: 100) { i in
                    race.finish(i % 2 == 0 ? .success(i) : .failure(Boom()))
                }
            }
            outcome = .success(value)
        } catch {
            outcome = .failure(error)
        }
        switch outcome {
        case .success(let value): #expect(value % 2 == 0)
        case .failure(let error): #expect(error is Boom)
        }
        #expect(race.deliveries == 1)
        #expect(race.lateFinishes == 99)
    }

    @Test func finishBeforeInstallIsDeliveredOnInstall() async throws {
        let race = TimeoutRace<String>()
        #expect(race.finish(.success("early")))
        let value: String = try await withCheckedThrowingContinuation { c in race.install(c) }
        #expect(value == "early")
        #expect(race.deliveries == 1)
    }

    @Test func lateResultsChangeNothing() async {
        let race = TimeoutRace<Int>()
        await #expect(throws: TimeoutError.self) {
            _ = try await withCheckedThrowingContinuation { (c: CheckedContinuation<Int, Error>) in
                race.install(c)
                race.finish(.failure(TimeoutError()))
            }
        }
        // The job ends after the caller already got its timeout.
        #expect(!race.finish(.success(5)))
        #expect(!race.finish(.failure(Boom())))
        #expect(race.deliveries == 1)
        #expect(race.lateFinishes == 2)
    }

    @Test func tasksAttachedAfterTheEndAreCancelled() async {
        let race = TimeoutRace<Int>()
        race.finish(.failure(CancellationError()))
        let workCancelled = Gate(), timerCancelled = Gate()
        let work = Task {
            while !Task.isCancelled { await Task.yield() }
            workCancelled.open()
        }
        let timer = Task {
            while !Task.isCancelled { await Task.yield() }
            timerCancelled.open()
        }
        race.attach(work: work, timer: timer)
        await workCancelled.wait()
        await timerCancelled.wait()
    }

    @Test func winnerCancelsTheOtherTasks() async throws {
        let race = TimeoutRace<Int>()
        let timerCancelled = Gate()
        let value: Int = try await withCheckedThrowingContinuation { c in
            race.install(c)
            let work = Task { _ = race.finish(.success(3)) }
            let timer = Task {
                while !Task.isCancelled { await Task.yield() }
                timerCancelled.open()
            }
            race.attach(work: work, timer: timer)
        }
        #expect(value == 3)
        await timerCancelled.wait()
        #expect(race.hasEnded)
    }
}
