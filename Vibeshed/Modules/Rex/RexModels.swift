import Foundation

/// A Rex session: a group of tabs the server keeps running whether or not a client
/// shows it. Rex calls a tab a "window".
struct RexSession: Sendable, Equatable, Decodable {
    let id: String
    let label: String
    /// The tab the session shows when it's opened.
    let activeTabID: String?
    let tabs: [RexTab]
    /// The label of the saved host whose server runs it; nil on this Mac's server.
    var host: String?

    var panes: [RexPane] {
        tabs.flatMap(\.panes)
    }

    /// The session as listed from `host`'s server.
    func on(_ host: String) -> RexSession {
        var session = self
        session.host = host
        return session
    }

    /// The most pressing status any of its panes reports.
    var status: RexStatus? {
        RexStatus.mostPressing(panes.compactMap(\.status))
    }

    private enum CodingKeys: String, CodingKey {
        case id, label, tabs
        case activeTabID = "active"
    }

    init(id: String, label: String, activeTabID: String?, tabs: [RexTab], host: String? = nil) {
        self.id = id
        self.label = label
        self.activeTabID = activeTabID
        self.tabs = tabs
        self.host = host
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        label = try container.decodeIfPresent(String.self, forKey: .label) ?? ""
        activeTabID = try container.decodeIfPresent(String.self, forKey: .activeTabID)
        tabs = try container.decodeLenientArray(RexTab.self, forKey: .tabs)
    }
}

/// One tab of a session and its panes, split or floating.
struct RexTab: Sendable, Equatable, Decodable {
    let id: String
    /// Rex names a tab "Window <last 8 of its id>" until someone renames it.
    let label: String
    /// 1-based, as Rex's tab bar orders them.
    let index: Int
    let focusedPaneID: String?
    let panes: [RexPane]

    /// The label, or "Tab N" while it's the generated one.
    var displayName: String {
        Self.isGeneratedLabel(label, tabID: id) ? "Tab \(index)" : label
    }

    static func isGeneratedLabel(_ label: String, tabID: String) -> Bool {
        label.isEmpty || label == "Window \(tabID.suffix(8))"
    }

    private enum CodingKeys: String, CodingKey {
        case id, label, index, panes
        case focusedPaneID = "focused"
    }

    init(id: String, label: String, index: Int, focusedPaneID: String?, panes: [RexPane]) {
        self.id = id
        self.label = label
        self.index = index
        self.focusedPaneID = focusedPaneID
        self.panes = panes
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        label = try container.decodeIfPresent(String.self, forKey: .label) ?? ""
        index = try container.decodeIfPresent(Int.self, forKey: .index) ?? 1
        focusedPaneID = try container.decodeIfPresent(String.self, forKey: .focusedPaneID)
        panes = try container.decodeLenientArray(RexPane.self, forKey: .panes)
    }
}

/// A pane (Rex's "block"): one terminal and what it's doing.
struct RexPane: Sendable, Equatable, Decodable {
    let id: String
    /// The title a program set, empty when none did.
    let title: String
    /// The folder the shell last reported.
    let directory: String?
    /// The foreground process, such as zsh, vim or claude.
    let process: String?
    let processID: pid_t?
    /// The pane's own process, the server's child that everything in it descends from.
    let rootProcessID: pid_t?
    let status: RexStatus?
    let isFloating: Bool

    static let shells: Set<String> = ["zsh", "bash", "fish", "sh", "dash", "ksh", "tcsh", "csh", "nu", "xonsh", "login"]

    /// The program in front, unless it's only the shell.
    var program: String? {
        guard let process, !Self.shells.contains(process.trimmingCharacters(in: ["-"])) else { return nil }
        return process
    }

    /// The program's title, else the program, else the folder.
    var displayTitle: String {
        if !title.isEmpty { return title }
        if let program { return program }
        if let directory { return directory == "/" ? "/" : abbreviatePath(directory) }
        return "Terminal"
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, directory, process, status, floating
        case processID = "pid"
        case rootProcessID = "root_pid"
    }

    init(
        id: String, title: String = "", directory: String? = nil, process: String? = nil,
        processID: pid_t? = nil, rootProcessID: pid_t? = nil, status: RexStatus? = nil, isFloating: Bool = false
    ) {
        self.id = id
        self.title = title
        self.directory = directory
        self.process = process
        self.processID = processID
        self.rootProcessID = rootProcessID
        self.status = status
        self.isFloating = isFloating
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? ""
        let directory = try container.decodeIfPresent(String.self, forKey: .directory)
        self.directory = directory?.isEmpty == false ? directory : nil
        process = try container.decodeIfPresent(String.self, forKey: .process)
        processID = try container.decodeIfPresent(pid_t.self, forKey: .processID)
        rootProcessID = try container.decodeIfPresent(pid_t.self, forKey: .rootProcessID)
        status = try RexStatus.mostPressing(container.decodeLenientArray(RexStatus.self, forKey: .status))
        isFloating = try container.decodeIfPresent(Bool.self, forKey: .floating) ?? false
    }
}

/// What a program in a pane says it's doing, reported with OSC 7501 (Rex's Program
/// Status Protocol): working on a build, blocked on a permission prompt, done.
struct RexStatus: Sendable, Equatable, Decodable {
    enum State: String, Sendable, Comparable {
        case idle, done, working, error, blocked

        /// How much it asks for attention: blocked first, idle last.
        private var urgency: Int {
            switch self {
            case .idle: 0
            case .done: 1
            case .working: 2
            case .error: 3
            case .blocked: 4
            }
        }

        static func < (lhs: State, rhs: State) -> Bool {
            lhs.urgency < rhs.urgency
        }
    }

    let state: State
    /// What a blocked program waits for: permission, question or auth.
    let kind: String?
    /// The program's own name, such as cargo or claude.
    let app: String?
    let message: String?
    let progress: Int?

    /// "Blocked: permission", "Working 40%", "Done".
    var summary: String {
        var text = state.rawValue.capitalized
        if state == .blocked, let kind { text += ": \(kind)" }
        if let progress, state == .working || state == .blocked { text += " \(progress)%" }
        return text
    }

    private enum CodingKeys: String, CodingKey {
        case state, kind, app, progress
        case effectiveApp = "effective_app"
        case message = "msg"
    }

    init(state: State, kind: String? = nil, app: String? = nil, message: String? = nil, progress: Int? = nil) {
        self.state = state
        self.kind = kind
        self.app = app
        self.message = message
        self.progress = progress
    }

    /// An unknown state counts as idle, as the protocol asks.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let state = try container.decodeIfPresent(String.self, forKey: .state)
        self.state = state.flatMap(State.init(rawValue:)) ?? .idle
        kind = try container.decodeIfPresent(String.self, forKey: .kind)
        app = try container.decodeIfPresent(String.self, forKey: .effectiveApp)
            ?? container.decodeIfPresent(String.self, forKey: .app)
        message = try container.decodeIfPresent(String.self, forKey: .message)
        progress = try container.decodeIfPresent(Int.self, forKey: .progress)
    }

    /// The record that most needs the user; nil when all are idle.
    static func mostPressing(_ records: [RexStatus]) -> RexStatus? {
        records.filter { $0.state != .idle }.max { $0.state < $1.state }
    }
}

/// A computer running a Rex server that Rex connects to, saved under a label.
struct RexHost: Sendable, Equatable {
    let label: String
    let endpoints: [String]
}

/// A session or pane as one string, for a parameter value: its id, after `<host>|` when
/// it's on a saved host. Ids never contain `|`, so the last one splits them.
enum RexRef {
    static func encode(_ id: String, host: String?) -> String {
        host.map { "\($0)|\(id)" } ?? id
    }

    static func decode(_ ref: String) -> (id: String, host: String?) {
        guard let bar = ref.lastIndex(of: "|") else { return (ref, nil) }
        return (String(ref[ref.index(after: bar)...]), String(ref[..<bar]))
    }
}

/// A session on a saved host, as Rex.app lists it: what's shown for a host whose own
/// server the CLI couldn't reach.
struct RexRemoteSession: Sendable, Equatable {
    let id: String
    let name: String
    let hostName: String
}

/// One of Rex.app's own actions that takes no arguments, such as Split Pane Right.
struct RexAppAction: Sendable, Equatable {
    /// Rex's name for it, such as `pane.split.right`.
    let name: String
    let title: String
    /// The group it belongs to, such as Pane; may be empty.
    let category: String
}

// MARK: - Parsing

enum RexParser {
    /// The sessions `RexListing.script` returns.
    static func sessions(_ data: Data) throws -> [RexSession] {
        try JSONDecoder().decode(RexListingReply.self, from: data).sessions
    }

    /// `rex hosts list --json`: the saved hosts, without this Mac's own server (`home`).
    /// Each entry wraps the host with where it came from: `{"host": {…}, "from", "held"}`.
    static func hosts(_ data: Data) throws -> [RexHost] {
        try JSONDecoder().decode(RexHostList.self, from: data).hosts?.compactMap { entry in
            guard let host = entry.host, let label = host.label, !label.isEmpty else { return nil }
            return RexHost(label: label, endpoints: host.endpoints ?? [])
        } ?? []
    }

    /// The id of the app client `rex client list --json` lists for one of `processIDs`:
    /// the one showing sessions, as Rex.app keeps a second connection of its own. A client
    /// whose app quit or dropped its connection stays listed for a while as `lost`.
    static func appClient(_ data: Data, processIDs: Set<pid_t>) -> String? {
        let clients = (try? JSONDecoder().decode(RexClientList.self, from: data))?.clients ?? []
        let local = clients.filter { client in
            client.info?.kind == "app" && (client.connectionState ?? "connected") == "connected"
                && client.principal?.pid.map(processIDs.contains) == true
        }
        return (local.first { !($0.sessionIDs ?? []).isEmpty } ?? local.first)?.id
    }

    /// `RexApp.remoteSessionsScript`'s tab-separated lines.
    static func remoteSessions(_ output: String) -> [RexRemoteSession] {
        output.split(whereSeparator: \.isNewline).compactMap { line in
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard fields.count == 3, !fields[0].isEmpty else { return nil }
            return RexRemoteSession(id: fields[0], name: fields[1], hostName: fields[2])
        }
    }

    /// `RexApp.appActionsScript`'s tab-separated lines, without untitled actions.
    static func appActions(_ output: String) -> [RexAppAction] {
        output.split(whereSeparator: \.isNewline).compactMap { line in
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard fields.count == 3, !fields[0].isEmpty, !fields[1].isEmpty else { return nil }
            return RexAppAction(name: fields[0], title: fields[1], category: fields[2])
        }
    }
}

/// What `RexListing.script` returns.
private struct RexListingReply: Decodable {
    let sessions: [RexSession]

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sessions = try container.decodeLenientArray(RexSession.self, forKey: .sessions)
    }

    private enum CodingKeys: String, CodingKey {
        case sessions
    }
}

private struct RexHostList: Decodable {
    struct Entry: Decodable {
        let host: RexHostRecord?
    }

    let hosts: [Entry]?
}

private struct RexClientList: Decodable {
    let clients: [RexClient]?
}

/// A program connected to a Rex server: `{"client_id", "info": {"kind"}, "principal":
/// {"pid"}, "connection_state", "session_ids"}`.
private struct RexClient: Decodable {
    let id: String
    let info: RexClientInfo?
    let principal: RexClientPrincipal?
    let connectionState: String?
    let sessionIDs: [String]?

    private enum CodingKeys: String, CodingKey {
        case info, principal
        case id = "client_id"
        case connectionState = "connection_state"
        case sessionIDs = "session_ids"
    }
}

private struct RexClientInfo: Decodable {
    let kind: String?
}

private struct RexClientPrincipal: Decodable {
    let pid: pid_t?
}

private struct RexHostRecord: Decodable {
    let label: String?
    let endpoints: [String]?
}

extension KeyedDecodingContainer {
    /// Lua encodes an empty table as `{}`, so an empty list can arrive as an object.
    func decodeLenientArray<T: Decodable>(_: T.Type, forKey key: Key) throws -> [T] {
        guard contains(key), try !decodeNil(forKey: key) else { return [] }
        if let array = try? decode([T].self, forKey: key) {
            return array
        }
        let object = try nestedContainer(keyedBy: AnyCodingKey.self, forKey: key)
        guard object.allKeys.isEmpty else {
            throw DecodingError.typeMismatch(
                [T].self,
                .init(codingPath: codingPath + [key], debugDescription: "Expected a list")
            )
        }
        return []
    }
}

private struct AnyCodingKey: CodingKey {
    let stringValue: String
    let intValue: Int? = nil

    init(stringValue: String) {
        self.stringValue = stringValue
    }

    init?(intValue _: Int) {
        nil
    }
}
