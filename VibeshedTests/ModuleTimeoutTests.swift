@testable import Vibeshed
import XCTest

/// A module that takes too long must not hold up the picker's catalog, even when it
/// ignores cancellation, as modules waiting on a `Process`, an Apple event or the
/// network do. A task group waits for every child, so the old timeout only fired
/// once such a module finished.
@MainActor
final class ModuleTimeoutTests: XCTestCase {
    private let scoring = ScoringContext(usageCounts: [:], lastUsedDates: [:], query: "", systemContext: nil)

    func testCatalogReturnsAtTheDeadlineWithoutTheSlowModule() async throws {
        let eventBus = EventBus()
        let registry = ModuleRegistry(
            eventBus: eventBus,
            configManager: ConfigManager(eventBus: eventBus),
            permissionsManager: PermissionsManager(eventBus: eventBus)
        )
        registry.moduleQueryTimeout = 0.2
        try await registry.register(MockModule())
        try await registry.register(StubbornModule(delay: 1.2))

        let clock = ContinuousClock()
        let start = clock.now
        let actions = await registry.catalogActions(scoring: scoring)
        let elapsed = start.duration(to: clock.now)

        XCTAssertGreaterThanOrEqual(elapsed, .milliseconds(200), "waits for the slow module until the deadline")
        XCTAssertLessThan(elapsed, .milliseconds(700), "returns at the deadline, not when the slow module ends")
        XCTAssertFalse(actions.contains { $0.id.moduleID == StubbornModule.moduleID })
        XCTAssertTrue(actions.contains { $0.id.moduleID == "mock" }, "keeps the modules that answered")
    }

    func testOperationThatFinishesInTimeGivesItsValue() async throws {
        let value = try await withThrowingTimeout(seconds: 1) { 42 }
        XCTAssertEqual(value, 42)
    }

    func testTimeoutCancelsTheOperation() async {
        let (cancellations, observed) = AsyncStream.makeStream(of: Bool.self)
        do {
            _ = try await withThrowingTimeout(seconds: 0.05) {
                try? await Task.sleep(for: .seconds(5))
                observed.yield(Task.isCancelled)
                return 0
            }
            XCTFail("expected a timeout")
        } catch {
            XCTAssertTrue(error is TimeoutError, "got \(error)")
        }
        var iterator = cancellations.makeAsyncIterator()
        let wasCancelled = await iterator.next()
        XCTAssertEqual(wasCancelled, true, "an operation that checks for cancellation stops at the deadline")
    }

    func testCancellingTheCallerEndsTheWait() async {
        let waiting = Task {
            try await withThrowingTimeout(seconds: 10) {
                await sleepIgnoringCancellation(1.2)
            }
        }
        let clock = ContinuousClock()
        let start = clock.now
        waiting.cancel()
        let result = await waiting.result
        let elapsed = start.duration(to: clock.now)

        XCTAssertLessThan(elapsed, .milliseconds(700))
        XCTAssertThrowsError(try result.get()) { error in
            XCTAssertTrue(error is CancellationError, "got \(error)")
        }
    }
}

/// Waits without noticing cancellation, like a blocking call wrapped in a continuation.
private func sleepIgnoringCancellation(_ seconds: TimeInterval) async {
    await withCheckedContinuation { continuation in
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { continuation.resume() }
    }
}

/// Lists one action after `delay`, ignoring cancellation meanwhile.
private actor StubbornModule: Module {
    static let moduleID = "stubborn"

    let id = StubbornModule.moduleID
    let displayName = "Stubborn"
    let iconName = "tortoise"
    var isEnabled = true
    private let delay: TimeInterval

    init(delay: TimeInterval) {
        self.delay = delay
    }

    func initialize(context _: ModuleContext) async throws {}

    func provideActions(query _: String, scoring _: ScoringContext) async -> [any Action] {
        await sleepIgnoringCancellation(delay)
        let late = MockAction(
            id: ActionID(module: id, name: "late"),
            title: "Late",
            subtitle: "",
            iconName: nil,
            relevanceScore: 1,
            keywords: []
        )
        return [late]
    }
}
