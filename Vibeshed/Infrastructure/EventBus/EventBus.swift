import Foundation

actor EventBus {
    private var continuations: [UUID: AsyncStream<AppEvent>.Continuation] = [:]

    func publish(_ event: AppEvent) {
        Log.events.debug("Publishing event: \(String(describing: event), privacy: .public)")
        for (_, continuation) in continuations {
            continuation.yield(event)
        }
    }

    /// A stream of every event published from now on: the subscriber is in place before
    /// this returns, so an event published right after isn't missed.
    func subscribe() -> (id: UUID, stream: AsyncStream<AppEvent>) {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: AppEvent.self)
        continuation.onTermination = { [weak self] _ in
            Task { [weak self] in
                await self?.removeContinuation(for: id)
            }
        }
        continuations[id] = continuation
        return (id, stream)
    }

    private func removeContinuation(for id: UUID) {
        continuations.removeValue(forKey: id)
    }
}
