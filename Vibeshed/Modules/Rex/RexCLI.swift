import Foundation
import OSLog

private let log = Log.module("rex")

/// The `rex` command-line tool, which talks to a Rex server over its socket. Every call
/// passes `--autostart=false`: the picker reads what's there and never starts a server.
struct RexCLI: Sendable {
    let executableURL: URL

    static func locate() -> RexCLI? {
        RexApp.cliURL.map(RexCLI.init(executableURL:))
    }

    enum Failure: LocalizedError, Equatable {
        /// No server answers (exit 4): Rex isn't running, or the host is unreachable.
        case serverUnreachable
        /// The session, tab or pane named is gone (exit 3).
        case notFound(String)
        /// Rex.app refuses actions from other programs until Remote Control is on.
        case remoteControlOff
        case timedOut
        case failed(String)

        var errorDescription: String? {
            switch self {
            case .serverUnreachable: "Rex isn't running"
            case let .notFound(message): message.isEmpty ? "Not found in Rex" : message
            case .remoteControlOff: "Turn on Remote Control in Rex's Settings under General"
            case .timedOut: "Rex didn't answer in time"
            case let .failed(message): message.isEmpty ? "rex failed" : message
            }
        }

        static func from(status: Int32, message: String) -> Failure {
            if message.contains("not accepting actions") { return .remoteControlOff }
            switch status {
            case 3: return .notFound(message)
            case 4: return .serverUnreachable
            default: return .failed(message)
            }
        }
    }

    // MARK: - Commands

    /// Runs a Lua script on the server and returns what it returns, as JSON. `args`
    /// reach the script as `rex.args`, so values are never spliced into code.
    func script(_ source: String, args: [String: String] = [:], server: String? = nil) async throws -> Data {
        var arguments = ["do", "--json", "-e", source]
        if !args.isEmpty {
            try arguments += ["--args", Self.json(args)]
        }
        return try await run(arguments, server: server)
    }

    /// Calls a server API method (`rex api call`) with JSON arguments.
    @discardableResult
    func api(_ method: String, arguments: Data, server: String? = nil) async throws -> Data {
        try await run(["api", "call", method, String(bytes: arguments, encoding: .utf8) ?? "{}"], server: server)
    }

    /// Asks Rex.app on this Mac to perform one of its actions with arguments. Throws
    /// `.remoteControlOff` while the app doesn't accept them.
    func perform(_ action: String, args: [String: String]) async throws {
        let client = await localAppClient().map { ["-C", $0] } ?? []
        try await run(client + ["do", "--json", action, "--args", Self.json(args)])
    }

    /// This Mac's Rex.app as its server knows it. Named, because the server refuses an
    /// action meant for "the" app while more than one is connected: Rex on another Mac
    /// using this one as a host, or Rex.app's second connection in its first seconds.
    func localAppClient() async -> String? {
        let pids = RexApp.processIDs
        guard !pids.isEmpty, let data = try? await run(["client", "list", "--json"]) else { return nil }
        return RexParser.appClient(data, processIDs: pids)
    }

    /// Types `text` into a pane, as if pasted; `pressReturn` adds Return after it.
    func send(_ text: String, toPane paneID: String, pressReturn: Bool, server: String? = nil) async throws {
        // `--` keeps text that starts with a dash from reading as a flag.
        try await run(["send", "-b", paneID, "--", text], server: server)
        if pressReturn {
            try await run(["send-key", "-b", paneID, "enter"], server: server)
        }
    }

    /// The pane's screen and scrollback as plain text, blank lines at the end trimmed.
    func capture(pane paneID: String, server: String? = nil) async throws -> String {
        let data = try await run(["capture", "-b", paneID, "--trim", "--unwrap"], server: server)
        return String(bytes: data, encoding: .utf8) ?? ""
    }

    /// The TCP ports programs in a pane listen on.
    func ports(pane paneID: String, server: String? = nil) async throws -> [Int] {
        let data = try await run(["block", "call", "-b", paneID, "ports"], server: server)
        let ports = try JSONDecoder().decode(RexPortsReply.self, from: data).ports ?? []
        // One entry per address (IPv4 and IPv6 alike): a port once is enough here.
        var seen: Set<Int> = []
        return ports.filter { ($0.protocolName ?? "tcp") == "tcp" && seen.insert($0.port).inserted }.map(\.port)
    }

    /// Hosts saved in Rex, as `rex hosts list --json` reports them.
    func hosts() async throws -> Data {
        try await run(["hosts", "list", "--json"])
    }

    /// Runs a Lua file, such as a layout script, with `rex do`.
    func runScriptFile(_ path: String, server: String? = nil) async throws {
        try await run(["do", path], server: server, timeout: 30)
    }

    /// Makes the server re-read init.lua.
    func reloadConfig() async throws {
        try await run(["config", "reload", "--json"])
    }

    // MARK: - Running

    @discardableResult
    func run(_ arguments: [String], server: String? = nil, timeout: TimeInterval = 5) async throws -> Data {
        let executableURL = executableURL
        let fullArguments = Self.arguments(arguments, server: server)
        return try await withCheckedThrowingContinuation { continuation in
            let gate = ResumeGate(continuation: continuation)
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = executableURL
                process.arguments = fullArguments
                process.standardInput = FileHandle.nullDevice
                let stdoutPipe = Pipe()
                let stderrPipe = Pipe()
                process.standardOutput = stdoutPipe
                process.standardError = stderrPipe

                let timeoutWorkItem = DispatchWorkItem {
                    log.warning("rex \(arguments.first ?? "", privacy: .public) timed out")
                    gate.resume(with: .failure(Failure.timedOut))
                    process.terminate()
                }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timeoutWorkItem)

                do {
                    try process.run()
                } catch {
                    timeoutWorkItem.cancel()
                    gate.resume(with: .failure(error))
                    return
                }

                // Drain both pipes before waiting on exit (see AppleScriptRunner.run):
                // a full pipe buffer would otherwise block the tool forever.
                let readGroup = DispatchGroup()
                // Safe: readGroup.wait() below is a happens-before barrier against both writes.
                nonisolated(unsafe) var outputData = Data()
                nonisolated(unsafe) var errorData = Data()
                readGroup.enter()
                DispatchQueue.global(qos: .utility).async {
                    outputData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                    readGroup.leave()
                }
                readGroup.enter()
                DispatchQueue.global(qos: .utility).async {
                    errorData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                    readGroup.leave()
                }
                readGroup.wait()
                process.waitUntilExit()
                timeoutWorkItem.cancel()

                guard process.terminationStatus == 0 else {
                    let message = Self.errorMessage(errorData)
                    let failure = Failure.from(status: process.terminationStatus, message: message)
                    // Both are states callers expect and handle, not faults.
                    if failure != .serverUnreachable, failure != .remoteControlOff {
                        log.warning(
                            "rex \(arguments.first ?? "", privacy: .public) failed: \(message, privacy: .public)"
                        )
                    }
                    gate.resume(with: .failure(failure))
                    return
                }
                gate.resume(with: .success(outputData))
            }
        }
    }

    static func json(_ object: [String: String]) throws -> String {
        try String(bytes: JSONEncoder().encode(object), encoding: .utf8) ?? "{}"
    }

    static func arguments(_ arguments: [String], server: String?) -> [String] {
        ["--autostart=false"] + (server.map { ["-S", $0] } ?? []) + arguments
    }

    /// The first line of stderr without rex's `Error: ` prefix; the usage text after it
    /// is noise in the picker.
    static func errorMessage(_ data: Data) -> String {
        let text = (String(bytes: data, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let first = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        return first.hasPrefix("Error: ") ? String(first.dropFirst("Error: ".count)) : first
    }
}

/// The terminal block method `ports`: what programs in a pane listen on.
private struct RexPortsReply: Decodable {
    let ports: [RexPort]?
}

private struct RexPort: Decodable {
    let port: Int
    let protocolName: String?

    private enum CodingKeys: String, CodingKey {
        case port
        case protocolName = "protocol"
    }
}
