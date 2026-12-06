@testable import Vibeshed
import XCTest

final class EventBusTests: XCTestCase {
    /// The subscriber is in place once `subscribe()` returns: an event published right
    /// after reaches it. Registering it from a separate task lost every one of these.
    func testAnEventPublishedRightAfterSubscribingArrives() async {
        let bus = EventBus()
        let (_, stream) = await bus.subscribe()
        await bus.publish(.moduleActionsChanged(moduleID: "rex"))
        let ids = await moduleIDs(1, from: stream)
        XCTAssertEqual(ids, ["rex"])
    }

    func testEverySubscriberGetsEachEvent() async {
        let bus = EventBus()
        let (_, first) = await bus.subscribe()
        let (_, second) = await bus.subscribe()
        await bus.publish(.moduleActionsChanged(moduleID: "a"))
        await bus.publish(.moduleActionsChanged(moduleID: "b"))
        let firstIDs = await moduleIDs(2, from: first)
        let secondIDs = await moduleIDs(2, from: second)
        XCTAssertEqual(firstIDs, ["a", "b"])
        XCTAssertEqual(secondIDs, ["a", "b"])
    }

    /// The modules of up to `count` `.moduleActionsChanged` events, taking what arrived
    /// within half a second so a lost event fails the test rather than hanging it.
    private func moduleIDs(_ count: Int, from stream: AsyncStream<AppEvent>) async -> [String] {
        let reader = Task {
            var ids: [String] = []
            for await event in stream {
                if case let .moduleActionsChanged(moduleID) = event { ids.append(moduleID) }
                if ids.count == count { break }
            }
            return ids
        }
        let deadline = Task {
            try? await Task.sleep(for: .milliseconds(500))
            reader.cancel()
        }
        let ids = await reader.value
        deadline.cancel()
        return ids
    }
}
