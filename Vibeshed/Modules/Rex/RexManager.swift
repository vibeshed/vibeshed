import AppKit
import Foundation
import OSLog

private let log = Log.module("rex")

/// What the Rex module does to Rex: through the server with the `rex` CLI where it can
/// (listing, sending text, killing a session), and through Rex.app's AppleScript where
/// the app has to act (showing a session, opening a session or tab).
///
/// Rex.app keeps its own idea of which tab each session shows: focusing a tab on the
/// server doesn't move it. Only the app's `session.select` action does, and the app
/// takes actions from other programs only with Remote Control on (Settings › General).
/// Without it a pane is reached by showing its session, on whichever tab the app last
/// had there; the app does follow which pane the server focuses within a tab.
///
/// A session or pane on a saved host is reached through that host's server: `host` is
/// its label, which the CLI takes as `--server`. Nil means this Mac's server.
enum RexManager {
    enum ManagerError: LocalizedError {
        case notInstalled

        var errorDescription: String? {
            "Rex is not installed"
        }
    }

    static func cli() throws -> RexCLI {
        guard let cli = RexCLI.locate() else { throw ManagerError.notInstalled }
        return cli
    }

    // MARK: - Listing

    /// Every session on this Mac's server with its tabs and panes. Empty when Rex isn't
    /// installed or its server isn't running.
    static func sessions() async throws -> [RexSession] {
        guard let cli = RexCLI.locate() else { return [] }
        do {
            return try await RexListing.sessions(cli: cli)
        } catch RexCLI.Failure.serverUnreachable {
            return []
        }
    }

    /// Every session on a saved host's server, tagged with the host. Dials it over the
    /// host's endpoint (ssh, Tailscale), so it takes as long as that connection does.
    static func sessions(onHost host: String) async throws -> [RexSession] {
        try await RexListing.sessions(cli: cli(), server: host).map { $0.on(host) }
    }

    static func hosts() async throws -> [RexHost] {
        guard let cli = RexCLI.locate() else { return [] }
        return try await RexParser.hosts(cli.hosts())
    }

    /// Sessions on saved hosts, as Rex.app lists them. Empty while the app is closed:
    /// asking would launch it.
    static func remoteSessions() async throws -> [RexRemoteSession] {
        guard RexApp.isRunning else { return [] }
        return try await RexParser.remoteSessions(AppleScriptRunner.run(RexApp.remoteSessionsScript))
    }

    /// Rex.app's actions that take no arguments. Empty while the app is closed.
    static func appActions() async throws -> [RexAppAction] {
        guard RexApp.isRunning else { return [] }
        return try await RexParser.appActions(AppleScriptRunner.run(RexApp.appActionsScript))
    }

    // MARK: - Focus

    /// Shows the session in Rex, launching the app if it's closed. `sessionID` is the
    /// server's id for it or Rex.app's AppleScript id.
    static func show(sessionID: String) async throws {
        try await AppleScriptRunner.run(RexApp.showScript(session: sessionID), timeout: 15)
    }

    /// Shows the tab, with `paneID` focused when given. Returns false when Rex.app could
    /// only show the session (Remote Control off), so the tab may be another. A closed
    /// Rex.app is opened on the session first, then asked for the tab.
    @discardableResult
    static func focus(paneID: String?, tabID: String, sessionID: String, host: String? = nil) async throws -> Bool {
        let cli = try cli()
        if let paneID {
            // Focuses the pane within its tab, the one the app shows once it shows the tab.
            let args = ["session_id": sessionID, "block_id": paneID]
            _ = try? await cli.api("session.focus_block", arguments: JSONEncoder().encode(args), server: host)
        }
        let wasRunning = RexApp.isRunning
        if wasRunning, await select(tabID, in: sessionID, cli: cli) {
            return true
        }
        try await show(sessionID: sessionID)
        guard !wasRunning else { return false }
        // Opened just now, Rex.app shows the tab the session last showed.
        return await select(tabID, in: sessionID, cli: cli)
    }

    /// Has Rex.app show the tab. False when it won't take actions (Remote Control off).
    private static func select(_ tabID: String, in sessionID: String, cli: RexCLI) async -> Bool {
        do {
            try await cli.perform("session.select", args: ["session_id": sessionID, "window_id": tabID])
            await activate()
            return true
        } catch RexCLI.Failure.remoteControlOff {
            log.debug("Remote Control is off: showing the session only")
        } catch {
            log.info("Selecting the tab failed: \(error.localizedDescription, privacy: .public)")
        }
        return false
    }

    @MainActor
    private static func activate() {
        NSRunningApplication.runningApplications(withBundleIdentifier: RexApp.bundleID).first?.activate()
    }

    // MARK: - Creating

    static func newSession(host: String? = nil) async throws {
        try await AppleScriptRunner.run(
            RexApp.newSessionScript(name: nil, host: host, folder: nil, command: nil), timeout: 15
        )
    }

    /// A new tab running `command` in its shell, in `sessionID` or the session Rex shows,
    /// or a new session on `host`.
    static func run(_ command: RexCommand) async throws {
        let script = if let host = command.host {
            RexApp.newSessionScript(name: command.session, host: host, folder: command.folder, command: command.command)
        } else {
            RexApp.runCommandScript(command.command, session: command.session, folder: command.folder)
        }
        try await AppleScriptRunner.run(script, timeout: 15)
    }

    /// One of Rex.app's own actions that take no arguments, such as `client.tab.new`.
    static func perform(_ actionName: String) async throws {
        try await AppleScriptRunner.run(RexApp.performScript(actionName), timeout: 15)
    }

    // MARK: - Panes and sessions

    static func send(_ text: String, toPane paneID: String, host: String? = nil) async throws {
        try await cli().send(text, toPane: paneID, pressReturn: true, server: host)
    }

    static func capture(paneID: String, host: String? = nil) async throws -> String {
        try await cli().capture(pane: paneID, server: host)
    }

    static func ports(paneID: String, host: String? = nil) async throws -> [Int] {
        try await cli().ports(pane: paneID, server: host)
    }

    /// Closes the session and ends its programs. For good: Rex holds a closed session
    /// for undo only when a client attached to it closes it, and the CLI isn't one.
    static func kill(sessionID: String, host: String? = nil) async throws {
        let arguments = try JSONSerialization.data(withJSONObject: ["session_id": sessionID])
        try await cli().api("session.destroy", arguments: arguments, server: host)
    }

    static func runLayout(_ path: String) async throws {
        try await cli().runScriptFile((path as NSString).expandingTildeInPath)
    }

    static func reloadConfig() async throws {
        try await cli().reloadConfig()
    }
}
