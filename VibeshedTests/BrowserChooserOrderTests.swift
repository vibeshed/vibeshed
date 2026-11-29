@testable import Vibeshed
import XCTest

final class BrowserChooserOrderTests: XCTestCase {
    private let safari = BrowserEntry(
        name: "Safari", bundleID: "com.apple.Safari", isChromium: false, supportsAppleScriptTabs: true
    )
    private let chrome = BrowserEntry(
        name: "Chrome", bundleID: "com.google.Chrome", isChromium: true, supportsAppleScriptTabs: true
    )
    private let firefox = BrowserEntry(
        name: "Firefox", bundleID: "org.mozilla.firefox", isChromium: false, supportsAppleScriptTabs: false
    )
    private let chromeProfiles = [
        ChromiumProfile(directoryName: "Default", displayName: "Personal"),
        ChromiumProfile(directoryName: "Profile 1", displayName: "Work"),
    ]

    private func choice(_ bundleID: String, _ profile: String? = nil) -> BrowserChoiceHistory.Choice {
        BrowserChoiceHistory.Choice(bundleID: bundleID, profileDirectory: profile, date: Date())
    }

    /// Rows as "bundle" or "bundle/profile dir", in chooser order.
    private func order(
        defaultBundleID: String? = nil,
        lastChoice: BrowserChoiceHistory.Choice? = nil,
        chromeProfiles: [ChromiumProfile]? = nil
    ) -> [String] {
        let browsers: [(BrowserEntry, [ChromiumProfile])] = [
            (safari, []), (chrome, chromeProfiles ?? self.chromeProfiles), (firefox, []),
        ]
        return BrowserChooserBuilder.rows(for: browsers, defaultBundleID: defaultBundleID, lastChoice: lastChoice)
            .map { row in row.browser.bundleID + (row.profile.map { "/\($0.directoryName)" } ?? "") }
    }

    func testWithoutAPickTheDefaultBrowserLeadsThenNames() {
        XCTAssertEqual(order(defaultBundleID: "com.apple.Safari"), [
            "com.apple.Safari", "com.google.Chrome/Default", "com.google.Chrome/Profile 1", "org.mozilla.firefox",
        ])
    }

    func testTheLastPickedBrowserLeadsOverTheDefault() {
        XCTAssertEqual(order(defaultBundleID: "com.apple.Safari", lastChoice: choice("org.mozilla.firefox")), [
            "org.mozilla.firefox", "com.apple.Safari", "com.google.Chrome/Default", "com.google.Chrome/Profile 1",
        ])
    }

    func testTheLastPickedProfileLeadsAndItsSiblingsStayPut() {
        let picked = choice("com.google.Chrome", "Profile 1")
        XCTAssertEqual(order(defaultBundleID: "com.apple.Safari", lastChoice: picked), [
            "com.google.Chrome/Profile 1", "com.apple.Safari", "com.google.Chrome/Default", "org.mozilla.firefox",
        ])
    }

    func testAPickedProfileThatIsGoneFallsBackToTheBrowser() {
        let gone = choice("com.google.Chrome", "Profile 9")
        XCTAssertEqual(order(defaultBundleID: "com.apple.Safari", lastChoice: gone), [
            "com.google.Chrome/Default", "com.apple.Safari", "com.google.Chrome/Profile 1", "org.mozilla.firefox",
        ])
    }

    func testAProfilePickStillMatchesABrowserDownToOneProfile() {
        let single = [ChromiumProfile(directoryName: "Default", displayName: "Personal")]
        let rows = order(lastChoice: choice("com.google.Chrome", "Profile 1"), chromeProfiles: single)
        XCTAssertEqual(rows.first, "com.google.Chrome/Default")
    }

    func testAPickedBrowserThatIsNoLongerInstalledChangesNothing() {
        XCTAssertEqual(
            order(defaultBundleID: "com.apple.Safari", lastChoice: choice("company.thebrowser.Browser")),
            order(defaultBundleID: "com.apple.Safari")
        )
    }
}
