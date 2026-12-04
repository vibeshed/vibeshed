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
        // As Rex 1.0 prints it: each host wrapped with where it came from.
        let some = Data(#"""
        {
          "home": {"label": "", "endpoint": "unix:///Users/me/Library/Application%20Support/rex/server.sock",
                   "this_machine": true, "reached": true},
          "hosts": [
            {"host": {"endpoints": ["ssh:\/\/me@studio", "studio.tail1234.ts.net"], "icon": "globe",
                      "id": "host:db285d9d-a8ee-4958-9a19-72b355115ca8", "label": "me@studio",
                      "updated_at": "2026-12-04T11:55:42.152603Z"},
             "from": "home", "held": false},
            {"host": {"endpoints": ["ssh://pi"], "id": "host:2", "label": "pi"}, "from": "this_machine", "held": true},
            {"host": {"endpoints": [], "id": "host:3", "label": ""}, "from": "home", "held": false}
          ],
          "warnings": []
        }
        """#.utf8)
        XCTAssertEqual(try RexParser.hosts(some), [
            RexHost(label: "me@studio", endpoints: ["ssh://me@studio", "studio.tail1234.ts.net"]),
            RexHost(label: "pi", endpoints: ["ssh://pi"]),
        ])
    }

    /// `rex client list --json` seconds after Rex.app (pid 76499) launched, with its
    /// connection from before a reconnect, plus Rex on another Mac using this one as a host.
    func testFindsThisMacsAppClient() {
        let json = """
        {"clients": [
          {"client_id": "client:other", "info": {"kind": "app", "name": "Rex"},
           "principal": {"transport": "ssh", "pid": 500}, "connection_state": "connected",
           "session_ids": ["session:1"]},
          {"client_id": "client:lost", "info": {"kind": "app", "label": "arrival"},
           "principal": {"pid": 76499}, "connection_state": "lost", "session_ids": ["session:1"]},
          {"client_id": "client:second", "info": {"kind": "app"}, "principal": {"pid": 76499},
           "connection_state": "connected"},
          {"client_id": "client:arrival", "info": {"kind": "app", "label": "arrival"},
           "principal": {"pid": 76499}, "connection_state": "connected", "session_ids": ["session:1"]},
          {"client_id": "client:cli", "info": {"kind": "cli"}, "principal": {"pid": 77030}}
        ]}
        """
        let data = Data(json.utf8)
        XCTAssertEqual(RexParser.appClient(data, processIDs: [76499]), "client:arrival")
        XCTAssertNil(RexParser.appClient(data, processIDs: [1]))
        XCTAssertNil(RexParser.appClient(Data("{}".utf8), processIDs: [76499]))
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

    // MARK: - AI sessions

    /// A CLI agent in a Rex pane is found through the server, not by script.
    func testRexPanesHaveNoTabScript() {
        XCTAssertNil(AITerminalFocus.script(for: .init(host: .rex(paneRoot: 42), tty: "/dev/ttys009")))
    }
}
