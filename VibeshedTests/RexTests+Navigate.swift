@testable import Vibeshed
import XCTest

// MARK: - Navigate Rex

extension RexTests {
    /// This Mac's Onboarding and api sessions, api again on studio, and on pi a session
    /// only Rex.app could list; tiny has no sessions.
    private func navigationSnapshot() throws -> RexSnapshot {
        let local = try RexParser.sessions(Self.listing)
        let hosts = ["studio", "pi", "tiny"].map { RexHost(label: $0, endpoints: ["ssh://\($0)"]) }
        let unlisted = [RexRemoteSession(id: "B7/session:9", name: "builds", hostName: "pi")]
        return RexSnapshot(sessions: local + [local[1].on("studio")], hosts: hosts, remoteSessions: unlisted)
    }

    private func options(_ parameter: String, _ collected: ParameterValues = [:]) throws -> [ParameterOption] {
        try RexModule.navigateOptions(
            for: parameter, collected: collected, snapshot: navigationSnapshot(), appIcon: nil
        )
    }

    func testNavigateAsksForAHostOnlyWhenThereAreHosts() {
        let names = RexModule.fixedActions(config: RexConfig(), hasHosts: true, appIcon: nil)
        let steps = { (actions: [RexAction]) in
            actions.first { $0.id.actionName == RexModule.navigateActionName }?.parameters.map(\.id)
        }
        XCTAssertEqual(steps(names), ["host", "session", "tab"])
        XCTAssertEqual(
            steps(RexModule.fixedActions(config: RexConfig(), hasHosts: false, appIcon: nil)),
            ["session", "tab"]
        )
        var noHosts = RexConfig()
        noHosts.showHosts = false
        XCTAssertEqual(steps(RexModule.fixedActions(config: noHosts, hasHosts: true, appIcon: nil)), ["session", "tab"])
    }

    func testEachStepListsWhatsInThePickBefore() throws {
        let hosts = try options("host")
        XCTAssertEqual(hosts.map(\.label), ["This Mac", "studio", "pi"], "tiny has nothing to go to")
        XCTAssertEqual(hosts.map(\.subtitle), ["2 sessions", "1 session · ssh://studio", "1 session · ssh://pi"])

        XCTAssertEqual(try options("session", ["host": RexModule.thisMac]).map(\.label), ["Onboarding", "api"])
        let onStudio = try options("session", ["host": "studio"])
        XCTAssertEqual(onStudio.map(\.id), ["session:2"])
        XCTAssertFalse(onStudio[0].subtitle?.contains("studio") ?? true, "the host was the step before")
        XCTAssertEqual(try options("session", ["host": "pi"]).map(\.id), ["B7/session:9"])
        XCTAssertEqual(try options("session").count, 4, "no host step: every session")

        let tabs = try options("tab", ["host": "studio", "session": "session:2"])
        XCTAssertEqual(tabs.map(\.label), ["editor", "Tab 2"])
        XCTAssertEqual(tabs.map(\.isCurrent), [false, true], "opens on the tab the session shows")
        XCTAssertEqual(tabs[0].subtitle, "nvim main.go | claude · claude: Blocked: permission")
        XCTAssertTrue(tabs[0].keywords.contains("claude"))
        XCTAssertNotNil(tabs[0].makePreview)

        let unknownTabs = try options("tab", ["host": "pi", "session": "B7/session:9"])
        XCTAssertEqual(unknownTabs.map(\.label), ["Open Session"])
        XCTAssertTrue(try options("tab", ["session": "gone"]).isEmpty)
    }

    func testNavigateTakesIdsNamesAndNumbers() throws {
        let snapshot = try navigationSnapshot()
        let api = snapshot.sessions[1]
        let destination = { (values: ParameterValues) in try RexModule.destination(values, in: snapshot) }

        XCTAssertEqual(try destination(["session": "API", "tab": "2"]), .tab(api.tabs[1], in: api))
        XCTAssertEqual(try destination(["session": "session:2", "tab": "Editor"]), .tab(api.tabs[0], in: api))
        XCTAssertEqual(
            try destination(["session": "api"]), .tab(api.tabs[1], in: api), "no tab: the one the session shows"
        )
        let onStudio = api.on("studio")
        XCTAssertEqual(
            try destination(["host": "studio", "session": "api", "tab": "window:1"]), .tab(
                onStudio.tabs[0],
                in: onStudio
            )
        )
        XCTAssertEqual(
            try destination(["host": RexModule.thisMac, "session": "api", "tab": ""]), .tab(api.tabs[1], in: api)
        )
        XCTAssertEqual(
            try destination(["host": "pi", "session": "builds", "tab": ""]),
            .unlisted(RexRemoteSession(id: "B7/session:9", name: "builds", hostName: "pi"))
        )

        XCTAssertThrowsError(try destination(["host": "studio", "session": "Onboarding"])) { error in
            XCTAssertEqual(error.localizedDescription, "Rex has no session 'Onboarding' on studio")
        }
        XCTAssertThrowsError(try destination(["session": "api", "tab": "9"])) { error in
            XCTAssertEqual(error.localizedDescription, "Session 'api' has no tab '9'")
        }
        XCTAssertThrowsError(try destination([:]))
    }
}
