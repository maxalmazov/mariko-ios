import Foundation
import UIKit

/// Progress handle given to one long operation. Updates from an operation that a newer one
/// replaced are dropped, so a stale task can never touch the newer task's progress card.
struct WorkReporter: Sendable {
    fileprivate let send: @Sendable (@escaping @Sendable (inout WorkProgress) -> Void) -> Void

    func message(_ text: String) { send { $0.message = text } }
    func fraction(_ value: Double?) { send { $0.fraction = value } }
}

/// Whether the screen may lock by itself (UIApplication in the app, a fake in tests).
@MainActor
protocol IdleTimerControlling: AnyObject {
    var isIdleTimerDisabled: Bool { get set }
}

extension UIApplication: IdleTimerControlling {}

/// Runs one long operation at a time with a progress card.
///
/// Every operation gets an identity. Starting a new one cancels the previous one, and only the
/// operation that currently owns the card may update it or clear it when it ends. The screen
/// lock setting is changed when the first operation starts and restored exactly once when the
/// last one ends, whether it succeeded, failed or was cancelled.
@MainActor
final class WorkCoordinator {
    private(set) var progress: WorkProgress? {
        didSet { onChange(progress) }
    }
    private var active: (id: UUID, task: Task<Void, Never>)?
    /// The screen lock setting from before the first operation, restored when work ends.
    private var savedIdleTimer: Bool?
    private let idleTimer: IdleTimerControlling
    private let onChange: @MainActor (WorkProgress?) -> Void
    private let onError: @MainActor (Error) -> Void

    init(idleTimer: IdleTimerControlling,
         onChange: @escaping @MainActor (WorkProgress?) -> Void,
         onError: @escaping @MainActor (Error) -> Void) {
        self.idleTimer = idleTimer
        self.onChange = onChange
        self.onError = onError
    }

    var isRunning: Bool { active != nil }
    var activeID: UUID? { active?.id }

    /// Starts `job`, cancelling the operation that is running now.
    @discardableResult
    func start(_ initial: WorkProgress, _ job: @escaping @Sendable (WorkReporter) async throws -> Void) -> UUID {
        active?.task.cancel()
        let id = UUID()
        if savedIdleTimer == nil { savedIdleTimer = idleTimer.isIdleTimerDisabled }
        idleTimer.isIdleTimerDisabled = initial.keepsScreenOn || (savedIdleTimer ?? false)
        progress = initial
        let reporter = WorkReporter { [weak self] change in
            Task { @MainActor in self?.apply(change, from: id) }
        }
        let task = Task { [weak self] in
            do {
                try await job(reporter)
            } catch is CancellationError {
            } catch {
                // An operation replaced by a newer one has nothing to report.
                if !Task.isCancelled { self?.report(error, from: id) }
            }
            self?.finish(id)
        }
        active = (id, task)
        return id
    }

    /// Cancels the running operation and closes its card.
    func cancel() {
        guard let a = active else { return }
        a.task.cancel()
        end()
    }

    private func apply(_ change: (inout WorkProgress) -> Void, from id: UUID) {
        guard active?.id == id, var p = progress else { return }
        change(&p)
        progress = p
    }

    private func report(_ error: Error, from id: UUID) {
        guard active?.id == id else { return }
        onError(error)
    }

    private func finish(_ id: UUID) {
        // A stale operation must not close the card of the one that replaced it.
        guard active?.id == id else { return }
        end()
    }

    private func end() {
        active = nil
        progress = nil
        if let saved = savedIdleTimer {
            idleTimer.isIdleTimerDisabled = saved
            savedIdleTimer = nil
        }
    }
}
