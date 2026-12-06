@testable import Vibeshed
import XCTest

// MARK: - Listing

/// A file constant rather than a static: a `Task` closure capturing `Self` crashes the
/// region-based isolation checker of the Swift on CI's macos-26 image.
private let navigate = ActionID(module: "rex", name: RexModule.navigateActionName)

/// Stands in for the CLI: names each listing's one host after its number, and keeps
/// listings from answering while held.
private actor Listings {
    private(set) var count = 0
    private var holding = false
    private var held: [CheckedContinuation<Void, Never>] = []

    func next() async -> RexSnapshot {
        count += 1
        let number = count
        if holding {
            await withCheckedContinuation { held.append($0) }
        }
        return RexSnapshot(hosts: [RexHost(label: "listing \(number)", endpoints: [])])
    }

    func hold() {
        holding = true
    }

    func release() {
        holding = false
        held.forEach { $0.resume() }
        held = []
    }

    /// Waits, a second at most, until `count` listings have started.
    func started(_ count: Int) async {
        for _ in 0 ..< 200 where self.count < count {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }
}

extension RexTests {
    private func label(_ snapshot: RexSnapshot) -> String? {
        snapshot.hosts.first?.label
    }

    func testEveryoneAskingWhileRexIsListedWaitsOnTheSameListing() async throws {
        let listings = Listings()
        await listings.hold()
        let module = RexModule(lister: { await listings.next() })

        let rows = Task { await module.snapshot() }
        let again = Task { await module.snapshot() }
        let step = Task {
            await module.provideParameterOptions(for: "host", in: navigate, query: "", collected: .empty)
        }
        await listings.started(1)
        try await Task.sleep(for: .milliseconds(50))
        await listings.release()

        let labels = await [label(rows.value), label(again.value)]
        _ = await step.value
        XCTAssertEqual(labels, ["listing 1", "listing 1"])
        let count = await listings.count
        XCTAssertEqual(count, 1)
    }

    func testStepsTakeTheLastListingAtOnceWhileANewOneIsMade() async throws {
        let listings = Listings()
        let module = RexModule(lister: { await listings.next() }, snapshotTTL: 0.05)
        let first = await module.lastSnapshot()
        XCTAssertEqual(label(first), "listing 1", "with nothing listed yet, it waits")

        try await Task.sleep(for: .milliseconds(100))
        await listings.hold()
        // Would wait forever on the held listing if it didn't answer with the old one.
        let stale = await module.lastSnapshot()
        XCTAssertEqual(label(stale), "listing 1")
        let options = await module.provideParameterOptions(
            for: "host", in: navigate, query: "", collected: .empty
        )
        XCTAssertTrue(options.isEmpty, "listing 1's host has no sessions")

        let fresh = Task { await module.snapshot() }
        try await Task.sleep(for: .milliseconds(30))
        await listings.release()
        let relisted = await fresh.value
        XCTAssertEqual(label(relisted), "listing 2", "a fresh listing waits for the one under way")
        let count = await listings.count
        XCTAssertEqual(count, 2)
    }

    /// The picker gives a module 2 s; a host that doesn't answer holds a listing for 5.
    func testThePickerTakesTheLastListingWhenANewOneIsSlow() async {
        let listings = Listings()
        await listings.hold()
        let bus = EventBus()
        let (_, events) = await bus.subscribe()
        let module = RexModule(lister: { await listings.next() }, listingWait: .milliseconds(50), eventBus: bus)

        let first = await module.pickerSnapshot()
        XCTAssertNil(label(first), "nothing listed yet, and the listing is slow")
        await listings.release()
        let announced = await events.first { event in
            if case .moduleActionsChanged("rex") = event { return true }
            return false
        }
        XCTAssertNotNil(announced, "the picker hears when the listing is in")
        let next = await module.pickerSnapshot()
        XCTAssertEqual(label(next), "listing 1")
    }

    func testAListingStartedBeforeAConfigChangeIsntKept() async {
        let listings = Listings()
        await listings.hold()
        let module = RexModule(lister: { await listings.next() })

        let early = Task { await module.snapshot() }
        await listings.started(1)
        await module.configDidUpdate(RexConfig())
        await listings.release()

        let answered = await early.value
        XCTAssertEqual(label(answered), "listing 1", "who asked still gets it")
        let after = await module.lastSnapshot()
        XCTAssertEqual(label(after), "listing 2")
    }
}
