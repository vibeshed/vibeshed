import Foundation
import os

/// Thrown by `withThrowingTimeout` when the deadline passes before the operation ends.
struct TimeoutError: Error {}

/// `operation`'s value, or `TimeoutError` once `seconds` pass, whichever comes first.
///
/// This returns at the deadline even when `operation` ignores cancellation, as work
/// waiting on a `Process`, an Apple event or a network call does. A task group can't
/// do that: it waits for every child before it returns or rethrows. So the operation
/// runs in a task of its own, which is cancelled at the deadline (an operation that
/// checks for cancellation stops there) and otherwise left to finish, its value
/// dropped. Cancelling the caller ends the wait at once with `CancellationError`,
/// and cancels the operation the same way.
func withThrowingTimeout<T: Sendable>(
    seconds: TimeInterval,
    operation: @escaping @Sendable () async -> T
) async throws -> T {
    let outcome = FirstOutcome<T>()
    let work = Task {
        await outcome.settle(.success(operation()))
    }
    let deadline = Task {
        try? await Task.sleep(for: .seconds(seconds))
        if !Task.isCancelled { outcome.settle(.failure(TimeoutError())) }
    }
    defer {
        work.cancel()
        deadline.cancel()
    }
    return try await withTaskCancellationHandler {
        try await outcome.value()
    } onCancel: {
        outcome.settle(.failure(CancellationError()))
    }
}

/// The first result handed to `settle`, delivered to whoever waits in `value()`. Later
/// results are dropped, and a result that comes before the wait is kept for it.
private final class FirstOutcome<T: Sendable>: Sendable {
    private struct State: Sendable {
        var result: Result<T, any Error>?
        var waiter: CheckedContinuation<T, any Error>?
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func settle(_ result: Result<T, any Error>) {
        let waiter: CheckedContinuation<T, any Error>? = lock.withLock { state in
            guard state.result == nil else { return nil }
            state.result = result
            defer { state.waiter = nil }
            return state.waiter
        }
        waiter?.resume(with: result)
    }

    /// Call it once.
    func value() async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            let settled: Result<T, any Error>? = lock.withLock { state in
                if state.result == nil { state.waiter = continuation }
                return state.result
            }
            if let settled { continuation.resume(with: settled) }
        }
    }
}
