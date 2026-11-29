@testable import Vibeshed
import XCTest

@MainActor
final class BrowserChoiceHistoryTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func url(_ string: String) -> URL {
        URL(string: string)!
    }

    private func history(capacity: Int = 500) -> BrowserChoiceHistory {
        BrowserChoiceHistory(storageURL: dir.appendingPathComponent("browser-choices.json"), capacity: capacity)
    }

    // MARK: - Origin

    func testOriginIgnoresPathQueryFragmentAndCase() {
        XCTAssertEqual(
            BrowserChoiceHistory.origin(of: url("HTTPS://GitHub.com/vibeshed/vibeshed/pull/1?x=1#top")),
            "https://github.com"
        )
    }

    func testOriginDropsDefaultPortsOnly() {
        XCTAssertEqual(BrowserChoiceHistory.origin(of: url("https://example.com:443/a")), "https://example.com")
        XCTAssertEqual(BrowserChoiceHistory.origin(of: url("http://example.com:80/a")), "http://example.com")
        XCTAssertEqual(BrowserChoiceHistory.origin(of: url("http://localhost:3000/a")), "http://localhost:3000")
        XCTAssertEqual(BrowserChoiceHistory.origin(of: url("https://example.com:80/")), "https://example.com:80")
    }

    func testOriginKeepsSchemeAndSubdomainApart() {
        let origins = ["https://example.com", "http://example.com", "https://docs.example.com"]
            .map { BrowserChoiceHistory.origin(of: url($0)) }
        XCTAssertEqual(Set(origins).count, 3)
    }

    func testOriginIsNilWithoutHost() {
        XCTAssertNil(BrowserChoiceHistory.origin(of: url("file:///tmp/x.html")))
    }

    // MARK: - Recording

    func testLastChoiceAppliesToTheWholeOrigin() {
        let history = history()
        history.record(url: url("https://github.com/a"), bundleID: "com.google.Chrome", profileDirectory: "Profile 2")

        let choice = history.lastChoice(for: url("https://github.com/b/c?q=1"))
        XCTAssertEqual(choice?.bundleID, "com.google.Chrome")
        XCTAssertEqual(choice?.profileDirectory, "Profile 2")
        XCTAssertNil(history.lastChoice(for: url("https://gitlab.com/a")))
    }

    func testANewerPickReplacesTheLastOne() {
        let history = history()
        history.record(url: url("https://github.com/a"), bundleID: "com.google.Chrome", profileDirectory: "Default")
        history.record(url: url("https://github.com/b"), bundleID: "com.apple.Safari", profileDirectory: nil)

        XCTAssertEqual(history.lastChoice(for: url("https://github.com/"))?.bundleID, "com.apple.Safari")
        XCTAssertNil(history.lastChoice(for: url("https://github.com/"))?.profileDirectory)
    }

    func testChoicesSurviveAReload() {
        history().record(url: url("https://github.com/a"), bundleID: "com.google.Chrome", profileDirectory: "Profile 1")

        let choice = history().lastChoice(for: url("https://github.com/"))
        XCTAssertEqual(choice?.bundleID, "com.google.Chrome")
        XCTAssertEqual(choice?.profileDirectory, "Profile 1")
    }

    func testOverCapacityDropsTheOriginPickedLongestAgo() {
        let history = history(capacity: 2)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        history.record(url: url("https://a.com"), bundleID: "a", profileDirectory: nil, at: start)
        history.record(url: url("https://b.com"), bundleID: "b", profileDirectory: nil, at: start + 10)
        history.record(url: url("https://a.com"), bundleID: "a", profileDirectory: nil, at: start + 20)
        history.record(url: url("https://c.com"), bundleID: "c", profileDirectory: nil, at: start + 30)

        XCTAssertEqual(Set(history.choices.keys), ["https://a.com", "https://c.com"])
    }

    func testUnreadableFileStartsEmpty() throws {
        try Data("not json".utf8).write(to: dir.appendingPathComponent("browser-choices.json"))
        XCTAssertTrue(history().choices.isEmpty)
    }
}
