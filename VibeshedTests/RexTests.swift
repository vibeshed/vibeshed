import Foundation
@testable import Vibeshed
import XCTest
import Yams

/// The Rex module: reading what Rex's server and app report, the scripts and CLI
/// arguments it sends, its config, and the rows it builds.
final class RexTests: XCTestCase {
    // MARK: - Listing

    /// What `RexListing.script` printed on a real Rex 1.0 server, with a second session
    /// added by hand: Lua writes an empty list as `{}`.
    static let listing = Data("""
    {
      "sessions": [
        {
          "active": "window:01a23fb1-8a97-7f07-aeef-d4f0629a83ca",
          "id": "session:01a23fb1-8a8c-7465-8e2f-275b9b33de95",
          "label": "Onboarding",
          "tabs": [
            {
              "focused": "block:01a23fb2-8ab4-7007-821d-118753aaab73",
              "id": "window:01a23fb1-8a97-7f07-aeef-d4f0629a83ca",
              "index": 1,
              "label": "Window 629a83ca",
              "panes": [
                {
                  "directory": "/Users/me",
                  "floating": false,
                  "id": "block:01a23fb2-8ab4-7007-821d-118753aaab73",
                  "pid": 21273,
                  "process": "zsh",
                  "root_pid": 21272,
                  "status": {},
                  "title": ""
                }
              ]
            }
          ]
        },
        {
          "active": "window:aaaa-0000000b",
          "id": "session:2",
          "label": "api",
          "tabs": [
            {"id": "window:1", "index": 1, "label": "editor", "panes": [
              {"id": "block:1", "title": "nvim main.go", "process": "nvim", "directory": "/srv/api"},
              {"id": "block:2", "process": "claude", "directory": "/srv/api", "root_pid": 900, "status": [
                {"state": "working", "app": "claude", "progress": 40},
                {"id": "tool", "state": "blocked", "kind": "permission", "effective_app": "claude",
                 "msg": "Allow Bash?"}
              ]}
            ]},
            {"id": "window:aaaa-0000000b", "index": 2, "label": "Window 0000000b", "panes": {}}
          ]
        }
      ]
    }
    """.utf8)

    func testParsesTheListing() throws {
        let sessions = try RexParser.sessions(Self.listing)
        XCTAssertEqual(sessions.map(\.label), ["Onboarding", "api"])

        let onboarding = sessions[0]
        XCTAssertEqual(onboarding.activeTabID, "window:01a23fb1-8a97-7f07-aeef-d4f0629a83ca")
        let shell = try XCTUnwrap(onboarding.panes.first)
        XCTAssertEqual(shell.process, "zsh")
        XCTAssertEqual(shell.processID, 21273)
        XCTAssertEqual(shell.rootProcessID, 21272)
        XCTAssertNil(shell.status, "an empty record list ({} from Lua) is no status")
        XCTAssertEqual(onboarding.tabs[0].displayName, "Tab 1", "Rex's generated label")

        let api = sessions[1]
        XCTAssertEqual(api.tabs.map(\.displayName), ["editor", "Tab 2"])
        XCTAssertEqual(api.tabs[1].panes, [], "{} reads as no panes")
        XCTAssertEqual(api.panes.count, 2)
        XCTAssertEqual(api.status?.state, .blocked, "the most pressing record of any pane")
    }

    func testAPaneShowsItsMostPressingStatus() throws {
        let agent = try XCTUnwrap(RexParser.sessions(Self.listing)[1].panes.last)
        let status = try XCTUnwrap(agent.status)
        XCTAssertEqual(status.state, .blocked)
        XCTAssertEqual(status.app, "claude", "effective_app, inherited from the parent record")
        XCTAssertEqual(status.message, "Allow Bash?")
        XCTAssertEqual(status.summary, "Blocked: permission")
    }

    func testStatusRanksAttentionAndReadsUnknownStatesAsIdle() throws {
        let unknown = try JSONDecoder().decode(RexStatus.self, from: Data(#"{"state": "dreaming"}"#.utf8))
        XCTAssertEqual(unknown.state, .idle)
        XCTAssertNil(RexStatus.mostPressing([unknown]), "idle asks nothing of the user")
        let working = RexStatus(state: .working, progress: 40)
        XCTAssertEqual(working.summary, "Working 40%")
        XCTAssertEqual(RexStatus.mostPressing([working, RexStatus(state: .done)])?.state, .working)
        XCTAssertEqual(RexStatus.mostPressing([RexStatus(state: .error), working])?.state, .error)
    }

    func testPaneTitleFallsBackToProgramThenFolder() {
        XCTAssertEqual(RexPane(id: "b", title: "vim notes.md", process: "vim").displayTitle, "vim notes.md")
        XCTAssertEqual(RexPane(id: "b", directory: "/tmp", process: "htop").displayTitle, "htop")
        XCTAssertEqual(RexPane(id: "b", directory: "/tmp", process: "-zsh").displayTitle, "/tmp", "a login shell")
        XCTAssertNil(RexPane(id: "b", process: "bash").program)
        XCTAssertEqual(RexPane(id: "b").displayTitle, "Terminal")
    }

    func testGeneratedTabLabels() {
        XCTAssertTrue(RexTab.isGeneratedLabel("Window bf50aeda", tabID: "window:01a240ad-ce81-776e-a32c-390bbf50aeda"))
        XCTAssertTrue(RexTab.isGeneratedLabel("", tabID: "window:1"))
        XCTAssertFalse(RexTab.isGeneratedLabel("logs", tabID: "window:1"))
    }

    // MARK: - Hosts, remote sessions, app actions

    func testParsesHosts() throws {
        let none = Data(#"{"home": {"label": "", "this_machine": true}, "hosts": [], "warnings": []}"#.utf8)
        XCTAssertEqual(try RexParser.hosts(none), [])
        let some = Data("""
        {"hosts": [
          {"label": "studio", "endpoints": ["ssh://studio.local", "studio.tail1234.ts.net"]},
          {"label": "pi", "endpoint": "ssh://pi"},
          {"label": ""}
        ]}
        """.utf8)
        XCTAssertEqual(try RexParser.hosts(some), [
            RexHost(label: "studio", endpoints: ["ssh://studio.local", "studio.tail1234.ts.net"]),
            RexHost(label: "pi", endpoints: ["ssh://pi"]),
        ])
    }

    func testParsesAppleScriptLines() {
        XCTAssertEqual(RexParser.remoteSessions("s1\tbuild\tstudio\nbroken line\n"), [
            RexRemoteSession(id: "s1", name: "build", hostName: "studio"),
        ])
        XCTAssertEqual(RexParser.appActions("pane.split.right\tSplit Pane Right\tPane\nx\t\t\n"), [
            RexAppAction(name: "pane.split.right", title: "Split Pane Right", category: "Pane"),
        ])
    }

    // MARK: - CLI

    func testCLINeverStartsAServer() {
        XCTAssertEqual(RexCLI.arguments(["ls"], server: nil), ["--autostart=false", "ls"])
        XCTAssertEqual(RexCLI.arguments(["ls"], server: "studio"), ["--autostart=false", "-S", "studio", "ls"])
    }

    func testCLIFailures() {
        XCTAssertEqual(RexCLI.Failure.from(status: 4, message: "x"), .serverUnreachable)
        XCTAssertEqual(RexCLI.Failure.from(status: 3, message: "no such block"), .notFound("no such block"))
        XCTAssertEqual(
            RexCLI.Failure.from(
                status: 1,
                message: "Rex.app is not accepting actions. Turn on Remote Control in its Settings under General."
            ),
            .remoteControlOff
        )
        let stderr = Data("Error: rex window ls --json requires one session.\n\nUsage:\n  rex window ls\n".utf8)
        XCTAssertEqual(RexCLI.errorMessage(stderr), "rex window ls --json requires one session.")
    }

    func testFindsTheCLI() {
        let candidates = RexApp.cliCandidates(
            appURL: URL(fileURLWithPath: "/Applications/Rex.app"), home: URL(fileURLWithPath: "/Users/me")
        )
        XCTAssertEqual(candidates.map(\.path), [
            "/Applications/Rex.app/Contents/Helpers/Rex Server.rex/Contents/MacOS/rex",
            "/Users/me/Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/Rex Server.app"
                + "/Contents/MacOS/rex",
        ])
    }

    func testRecognizesTheServerExecutable() {
        XCTAssertTrue(RexApp.isServerExecutable(
            "/Users/me/Library/Application Support/com.superlogical.rex/RexServer/Versions/2275/Rex Server.app"
                + "/Contents/MacOS/rex"
        ))
        XCTAssertFalse(RexApp.isServerExecutable("/opt/homebrew/bin/rex"))
        XCTAssertFalse(RexApp.isServer(pid: getpid()))
    }

    // MARK: - AppleScript

    func testScriptsQuoteWhatTheyPass() {
        let show = RexApp.showScript(session: #"a"b"#)
        XCTAssertTrue(show.contains(#"if sid is "a\"b" or sid ends with "/a\"b" then"#), show)
        XCTAssertTrue(show.contains(#"name of s is "a\"b""#), show)
        XCTAssertTrue(show.hasSuffix("    show found\nend tell"), show)
        let run = RexApp.runCommandScript(#"echo "hi""#, session: "s", folder: "/tmp")
        XCTAssertTrue(run.contains(#"sid ends with "/s""#), run)
        XCTAssertTrue(run.contains(#"run command "echo \"hi\"" in found at "/tmp""#), run)
        XCTAssertTrue(run.contains("activate"))
        let anywhere = RexApp.runCommandScript("ls", session: nil, folder: nil)
        XCTAssertFalse(anywhere.contains("found"), anywhere)
        let new = RexApp.newSessionScript(name: "build", host: "studio", folder: nil, command: "make")
        XCTAssertTrue(new.contains(#"new session named "build" on "studio" running "make""#), new)
        let plain = RexApp.newSessionScript(name: nil, host: nil, folder: nil, command: nil)
        XCTAssertTrue(plain.contains("new session\n"))
        XCTAssertTrue(RexApp.performScript("client.tab.new").contains(#"perform "client.tab.new""#))
        XCTAssertTrue(RexApp.remoteSessionsScript.contains(#"tell application id "com.superlogical.rex""#))
    }

    // MARK: - Config

    func testDecodesAPartialSection() throws {
        let config = try YAMLDecoder().decode(RexConfig.self, from: """
        listPanes: false
        commands:
          Top: btop
          Logs: { command: journalctl -f, host: studio }
        """)
        XCTAssertEqual(config.maxResults, 20)
        XCTAssertFalse(config.listPanes)
        XCTAssertEqual(config.commands["Top"], RexCommand(command: "btop"))
        XCTAssertEqual(config.commands["Logs"], RexCommand(command: "journalctl -f", host: "studio"))
    }

    func testAPlainCommandEncodesAsAString() throws {
        let encoded = try YAMLEncoder().encode(["a": RexCommand(command: "btop")])
        XCTAssertEqual(encoded.trimmingCharacters(in: .whitespacesAndNewlines), "a: btop")
    }

    func testValidation() {
        XCTAssertTrue(RexModule.validate(RexConfig()).isValid)
        var config = RexConfig()
        config.maxResults = 0
        config.commands = ["Empty": RexCommand(command: " ")]
        XCTAssertEqual(RexModule.validate(config).errors.count, 2)
    }

    // MARK: - Rows

    func testASessionWithOnePaneIsOneRow() throws {
        let sessions = try RexParser.sessions(Self.listing)
        let rows = RexModule.rows(RexSnapshot(sessions: sessions), config: RexConfig(), appIcon: nil)
        let names = rows.map(\.id.actionName)
        XCTAssertEqual(names.filter { $0.hasPrefix(RexModule.sessionPrefix) }.count, 2)
        XCTAssertEqual(names.filter { $0.hasPrefix(RexModule.panePrefix) }.count, 2, "only api's panes get rows")

        let onboarding = try XCTUnwrap(rows.first { $0.title == "Onboarding" })
        XCTAssertEqual(onboarding.subtitle, "Rex session", "the home folder is already the title")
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

    func testHostRowsAndRemoteSessions() {
        let snapshot = RexSnapshot(
            hosts: [RexHost(label: "studio", endpoints: ["ssh://studio"])],
            remoteSessions: [RexRemoteSession(id: "r1", name: "build", hostName: "studio")]
        )
        let rows = RexModule.rows(snapshot, config: RexConfig(), appIcon: nil)
        XCTAssertEqual(rows.map(\.title), ["build", "studio"])
        XCTAssertEqual(rows[1].subtitle, "Rex host · 1 session")

        var noHosts = RexConfig()
        noHosts.showHosts = false
        XCTAssertEqual(RexModule.rows(snapshot, config: noHosts, appIcon: nil).count, 0)
    }

    func testFixedActionsAndFamilies() {
        let names = RexModule.fixedActions(config: RexConfig(), hasHosts: false, appIcon: nil).map(\.id.actionName)
        XCTAssertEqual(names, ["newSession", "newTab", "runCommand", "sendToPane", "closeSession", "reloadConfig"])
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
    }

    func testPreviewKeepsTheEndOfTheOutput() {
        XCTAssertEqual(RexPreviewView.tail("a\nb\nc\n\n   \n", lines: 2), "b\nc")
    }

    // MARK: - AI sessions

    /// A CLI agent in a Rex pane is found through the server, not by script.
    func testRexPanesHaveNoTabScript() {
        XCTAssertNil(AITerminalFocus.script(for: .init(host: .rex(paneRoot: 42), tty: "/dev/ttys009")))
    }
}
