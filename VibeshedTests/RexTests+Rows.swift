import Foundation
@testable import Vibeshed
import XCTest

// MARK: - Rows

/// Rows, actions and parameter options built from a listing.
extension RexTests {
    func testASessionWithOnePaneIsOneRow() throws {
        let sessions = try RexParser.sessions(Self.listing)
        let rows = RexModule.rows(RexSnapshot(sessions: sessions), config: RexConfig(), appIcon: nil)
        let names = rows.map(\.id.actionName)
        XCTAssertEqual(names.filter { $0.hasPrefix(RexModule.sessionPrefix) }.count, 2)
        XCTAssertEqual(names.filter { $0.hasPrefix(RexModule.panePrefix) }.count, 2, "only api's panes get rows")

        let onboarding = try XCTUnwrap(rows.first { $0.title == "Onboarding" })
        XCTAssertEqual(onboarding.subtitle, "/Users/me", "its one pane's folder; the title is the session's name")
        let api = try XCTUnwrap(rows.first { $0.title == "api" })
        XCTAssertEqual(api.subtitle, "2 tabs · 2 panes · claude: Blocked: permission")
        XCTAssertTrue(api.isAwaitingUser)
        XCTAssertTrue(api.keywords.contains("nvim"))
    }

    func testPaneRows() throws {
        let sessions = try RexParser.sessions(Self.listing)
        let rows = RexModule.rows(RexSnapshot(sessions: sessions), config: RexConfig(), appIcon: nil)
        let panes = rows.filter { $0.id.actionName.hasPrefix(RexModule.panePrefix) }
        XCTAssertEqual(panes.map(\.title), ["nvim main.go", "claude"])
        XCTAssertEqual(panes[0].subtitle, "api › editor · /srv/api · nvim")
        XCTAssertEqual(panes[1].subtitle, "api › editor · /srv/api · claude: Blocked: permission")
        XCTAssertFalse(panes[0].isAwaitingUser)
        XCTAssertTrue(panes[1].isAwaitingUser)
        XCTAssertEqual(
            panes[1].id,
            RexModule.paneRow(
                sessions[1].panes[1], at: (sessions[1].tabs[0], sessions[1]), index: 5, config: RexConfig(),
                appIcon: nil
            ).id,
            "a pane's row keeps its id wherever it's listed"
        )

        var sessionsOnly = RexConfig()
        sessionsOnly.listPanes = false
        let fewer = RexModule.rows(RexSnapshot(sessions: sessions), config: sessionsOnly, appIcon: nil)
        XCTAssertFalse(fewer.contains { $0.id.actionName.hasPrefix(RexModule.panePrefix) })
    }

    /// A host's sessions, listed on its own server, get the same rows as this Mac's; a
    /// host that server can't be reached on falls back to Rex.app's list.
    func testRemoteSessionsListLikeLocalOnes() throws {
        let api = try RexParser.sessions(Self.listing)[1].on("studio")
        let hosts = [RexHost(label: "studio", endpoints: ["ssh://studio"]), RexHost(label: "pi", endpoints: [])]
        let unlisted = [RexRemoteSession(id: "A/session:9", name: "build", hostName: "pi")]
        let snapshot = RexSnapshot(sessions: [api], hosts: hosts, remoteSessions: unlisted)
        let rows = RexModule.rows(snapshot, config: RexConfig(), appIcon: nil)
        XCTAssertEqual(rows.map(\.title), ["api", "nvim main.go", "claude", "build", "studio", "pi"])
        XCTAssertEqual(rows[0].subtitle, "on studio · 2 tabs · 2 panes · claude: Blocked: permission")
        XCTAssertEqual(rows[2].subtitle, "studio › api › editor · /srv/api · claude: Blocked: permission")
        XCTAssertTrue(rows[2].isAwaitingUser)
        XCTAssertTrue(rows[2].keywords.contains("studio"))
        XCTAssertEqual(rows[3].subtitle, "Session on pi")
        XCTAssertEqual(rows[4].subtitle, "Rex host · 1 session")
        XCTAssertEqual(rows[5].subtitle, "Rex host · 1 session")

        // Two saved hosts reaching the same server list the same sessions; each row
        // keeps its own id all the same.
        let twice = RexSnapshot(sessions: [api, api.on("studio-ts")], hosts: hosts)
        let ids = RexModule.rows(twice, config: RexConfig(), appIcon: nil).map(\.id)
        XCTAssertEqual(Set(ids).count, ids.count)

        var noHosts = RexConfig()
        noHosts.showHosts = false
        let hostsOnly = RexSnapshot(hosts: hosts, remoteSessions: unlisted)
        XCTAssertEqual(RexModule.rows(hostsOnly, config: noHosts, appIcon: nil).count, 0)
    }

    func testRefsCarryTheHost() {
        XCTAssertEqual(RexRef.encode("block:1", host: nil), "block:1")
        XCTAssertEqual(RexRef.encode("block:1", host: "me@studio"), "me@studio|block:1")
        let remote = RexRef.decode("odd|label|block:1")
        XCTAssertEqual(remote.id, "block:1")
        XCTAssertEqual(remote.host, "odd|label", "ids never contain |, so the last one splits them")
        let local = RexRef.decode("session:2")
        XCTAssertEqual(local.id, "session:2")
        XCTAssertNil(local.host)
    }

    func testFixedActionsAndFamilies() {
        let names = RexModule.fixedActions(config: RexConfig(), hasHosts: false, appIcon: nil).map(\.id.actionName)
        XCTAssertEqual(
            names, ["navigate", "newSession", "newTab", "runCommand", "sendToPane", "closeSession", "reloadConfig"]
        )
        XCTAssertTrue(
            RexModule.fixedActions(config: RexConfig(), hasHosts: true, appIcon: nil)
                .contains { $0.id.actionName == "newSessionOnHost" }
        )

        var config = RexConfig()
        config.commands = ["Top": RexCommand(command: "btop")]
        config.layouts = ["Dev": "~/dev.lua"]
        config.enabledActions = ["newTab", "cmd", "pane"]
        let snapshot = RexSnapshot(sessions: (try? RexParser.sessions(Self.listing)) ?? [])
        let all = RexModule.fixedActions(config: config, hasHosts: false, appIcon: nil)
            + RexModule.rows(snapshot, config: config, appIcon: nil)
        let enabled = RexModule.enabled(all, config: config).map(\.id.actionName)
        XCTAssertEqual(enabled.first, "newTab")
        XCTAssertTrue(enabled.contains { $0.hasPrefix("cmd.") })
        XCTAssertEqual(enabled.filter { $0.hasPrefix(RexModule.panePrefix) }.count, 2)
        XCTAssertFalse(enabled.contains { $0.hasPrefix("layout.") || $0.hasPrefix(RexModule.sessionPrefix) })
    }

    func testParameterOptions() throws {
        let snapshot = try RexSnapshot(
            sessions: RexParser.sessions(Self.listing), hosts: [RexHost(label: "pi", endpoints: [])]
        )
        let panes = RexModule.options(for: RexModule.paneParameterID, snapshot: snapshot, config: RexConfig())
        XCTAssertEqual(panes.map(\.id), ["block:01a23fb2-8ab4-7007-821d-118753aaab73", "block:1", "block:2"])
        XCTAssertEqual(panes[2].subtitle, "api › editor")
        let sessions = RexModule.options(for: RexModule.sessionParameterID, snapshot: snapshot, config: RexConfig())
        XCTAssertEqual(sessions.map(\.label), ["Onboarding", "api"])
        let hosts = RexModule.options(for: RexModule.hostParameterID, snapshot: snapshot, config: RexConfig())
        XCTAssertEqual(hosts.map(\.id), ["pi"])

        let remote = try RexSnapshot(sessions: [RexParser.sessions(Self.listing)[1].on("studio")])
        let remotePanes = RexModule.options(for: RexModule.paneParameterID, snapshot: remote, config: RexConfig())
        XCTAssertEqual(remotePanes.map(\.id), ["studio|block:1", "studio|block:2"])
        XCTAssertEqual(remotePanes[1].subtitle, "studio › api › editor")
        let remoteSessions = RexModule.options(for: RexModule.sessionParameterID, snapshot: remote, config: RexConfig())
        XCTAssertEqual(remoteSessions.map(\.id), ["studio|session:2"])
    }

    func testPreviewKeepsTheEndOfTheOutput() {
        XCTAssertEqual(RexPreviewView.tail("a\nb\nc\n\n   \n", lines: 2), "b\nc")
    }
}
