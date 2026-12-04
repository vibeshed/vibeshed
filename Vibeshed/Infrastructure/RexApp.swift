import AppKit
import Foundation

/// The Rex terminal (Superlogical) seen from outside: where the app and its `rex` CLI
/// are, and the AppleScript its dictionary (`Rex.sdef`) takes. Rex keeps its terminals
/// in a server (`Rex Server`, a background app) that outlives the app, so sessions can
/// be listed while Rex.app is closed, and showing one opens the app on it.
enum RexApp {
    static let bundleID = "com.superlogical.rex"

    static var appURL: URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
    }

    static var isInstalled: Bool {
        appURL != nil
    }

    static var isRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
    }

    /// Rex.app's processes on this Mac (one, unless it's being relaunched).
    static var processIDs: Set<pid_t> {
        Set(NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).map(\.processIdentifier))
    }

    /// The `rex` CLI, which isn't on PATH unless the user linked it: the copy inside
    /// Rex.app first, then the one the app installs for the server it runs.
    static var cliURL: URL? {
        cliCandidates(appURL: appURL, home: FileManager.default.homeDirectoryForCurrentUser)
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    static func cliCandidates(appURL: URL?, home: URL) -> [URL] {
        let bundled = appURL?.appendingPathComponent("Contents/Helpers/Rex Server.rex/Contents/MacOS/rex")
        let installed = home.appendingPathComponent(
            "Library/Application Support/\(bundleID)/RexServer/Versions/Current/Rex Server.app/Contents/MacOS/rex"
        )
        return [bundled, installed].compactMap(\.self)
    }

    /// Whether `pid` is a Rex server. Rex.app starts it as a launchd job, so it isn't an
    /// application LaunchServices lists (`NSRunningApplication` has no bundle ID for it).
    static func isServer(pid: pid_t) -> Bool {
        var buffer = [UInt8](repeating: 0, count: 4096)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return false }
        return String(bytes: buffer.prefix(Int(length)), encoding: .utf8).map(isServerExecutable) ?? false
    }

    /// The server's binary is `rex` inside `Rex Server.app` (or the `.rex` helper bundle).
    static func isServerExecutable(_ path: String) -> Bool {
        ["/Rex Server.app/Contents/MacOS/rex", "/Rex Server.rex/Contents/MacOS/rex"].contains(where: path.hasSuffix)
    }

    // MARK: - AppleScript

    /// Brings Rex forward showing the session, launching the app if needed. `session` is
    /// anything `findSession` takes.
    static func showScript(session: String) -> String {
        tell(findSession(session) + ["show found"])
    }

    /// A new session, shown. Each part left nil is Rex's default: a generated name,
    /// this Mac, the home folder, a shell.
    static func newSessionScript(name: String?, host: String?, folder: String?, command: String?) -> String {
        var line = "new session"
        if let name { line += " named \(quoted(name))" }
        if let host { line += " on \(quoted(host))" }
        if let folder { line += " at \(quoted(folder))" }
        if let command { line += " running \(quoted(command))" }
        return tell(line, activate: true)
    }

    /// A new tab running `command` in the host's shell. The tab stays open afterwards.
    /// `session` is anything `findSession` takes; without it the tab goes to the session
    /// Rex shows.
    static func runCommandScript(_ command: String, session: String?, folder: String?) -> String {
        var line = "run command \(quoted(command))"
        if session != nil { line += " in found" }
        if let folder { line += " at \(quoted(folder))" }
        return tell((session.map(findSession) ?? []) + [line], activate: true)
    }

    /// Runs one of Rex's actions that take no arguments, such as `client.tab.new`, in the
    /// window used last.
    static func performScript(_ actionName: String) -> String {
        tell("perform \(quoted(actionName))", activate: true)
    }

    /// Sessions on other computers, one per line: id, name, host, tab-separated. The
    /// app lists them over the connections it already has, so nothing here dials a host.
    static let remoteSessionsScript = """
    set sep to character id 9
    set out to ""
    tell application id "\(bundleID)"
        repeat with s in sessions
            if remote of s then
                set out to out & (id of s) & sep & (name of s) & sep & (host name of s) & linefeed
            end if
        end repeat
    end tell
    return out
    """

    /// Rex's actions that take no arguments, one per line: name, title, category,
    /// tab-separated. Rex's own command palette lists the same ones.
    static let appActionsScript = """
    set sep to character id 9
    set out to ""
    tell application id "\(bundleID)"
        repeat with a in actions
            set out to out & (id of a) & sep & (name of a) & sep & (category of a) & linefeed
        end repeat
    end tell
    return out
    """

    /// Lines that set `found` to a session, given Rex's AppleScript id for it
    /// (`<server id>/session:<uuid>`), the server's session id (`session:<uuid>`), which
    /// AppleScript doesn't take, or its name. An id wins over a name.
    static func findSession(_ reference: String) -> [String] {
        let text = quoted(reference)
        let suffix = quoted("/" + reference)
        return [
            "set found to missing value",
            "set byName to missing value",
            "repeat with s in sessions",
            "    set sid to id of s",
            "    if sid is \(text) or sid ends with \(suffix) then",
            "        set found to contents of s",
            "        exit repeat",
            "    end if",
            "    if byName is missing value and name of s is \(text) then set byName to contents of s",
            "end repeat",
            "if found is missing value then set found to byName",
            "if found is missing value then error \"Rex has no session \" & \(text) & \".\" number -1728",
        ]
    }

    private static func tell(_ lines: [String], activate: Bool = false) -> String {
        let body = (lines + (activate ? ["activate"] : [])).map { "    " + $0 }
        return (["tell application id \"\(bundleID)\""] + body + ["end tell"]).joined(separator: "\n")
    }

    private static func tell(_ line: String, activate: Bool = false) -> String {
        tell([line], activate: activate)
    }

    private static func quoted(_ text: String) -> String {
        "\"\(text.escapedForAppleScript)\""
    }
}
