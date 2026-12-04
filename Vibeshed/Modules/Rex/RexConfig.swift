import Foundation

struct RexConfig: Codable, Sendable, Equatable {
    /// Maximum number of sessions, and of panes, listed (1–50 each).
    var maxResults = 20

    /// Show each pane's folder in its subtitle.
    var showCWD = true

    /// A row for each pane of a session with more than one; a session with one pane is
    /// its session row. False lists sessions only.
    var listPanes = true

    /// Rows for saved remote hosts, and their sessions and panes like this Mac's (from
    /// each host's own server, or Rex.app's list when that can't be reached).
    var showHosts = true

    /// Rex's own command palette (its actions that take no arguments) as rows.
    var exposeActions = false

    /// Quick-run commands: display name → a command line, or where to run it.
    var commands: [String: RexCommand] = [:]

    /// Layouts: display name → a Lua script `rex do` runs, such as one that opens a
    /// session with its tabs and splits.
    var layouts: [String: String] = [:]

    /// Action name suffixes to expose (nil = all).
    var enabledActions: Set<String>?

    init() {}

    /// Decodes each field leniently: Codable synthesis ignores Swift property
    /// defaults, and a user's section may specify only some keys.
    init(from decoder: Decoder) throws {
        let defaults = RexConfig()
        let container = try decoder.container(keyedBy: CodingKeys.self)
        maxResults = try container.decodeIfPresent(Int.self, forKey: .maxResults) ?? defaults.maxResults
        showCWD = try container.decodeIfPresent(Bool.self, forKey: .showCWD) ?? defaults.showCWD
        listPanes = try container.decodeIfPresent(Bool.self, forKey: .listPanes) ?? defaults.listPanes
        showHosts = try container.decodeIfPresent(Bool.self, forKey: .showHosts) ?? defaults.showHosts
        exposeActions = try container.decodeIfPresent(Bool.self, forKey: .exposeActions) ?? defaults.exposeActions
        commands = try container.decodeIfPresent([String: RexCommand].self, forKey: .commands) ?? defaults.commands
        layouts = try container.decodeIfPresent([String: String].self, forKey: .layouts) ?? defaults.layouts
        enabledActions = try container.decodeIfPresent(Set<String>.self, forKey: .enabledActions)
    }

    private enum CodingKeys: String, CodingKey {
        case maxResults
        case showCWD
        case listPanes
        case showHosts
        case exposeActions
        case commands
        case layouts
        case enabledActions
    }
}

/// A configured command: just the command line (`"make test"`), or a mapping that also
/// says where it runs (`{command: "journalctl -f", host: studio}`).
struct RexCommand: Codable, Sendable, Equatable {
    var command: String
    /// A saved host's name: the command opens a new session there.
    var host: String?
    /// The session to add the tab to (its id or name); a new session's name with `host`.
    var session: String?
    /// The folder it runs in. On a remote host, a full path.
    var folder: String?

    init(command: String, host: String? = nil, session: String? = nil, folder: String? = nil) {
        self.command = command
        self.host = host
        self.session = session
        self.folder = folder
    }

    init(from decoder: Decoder) throws {
        if let command = try? decoder.singleValueContainer().decode(String.self) {
            self.init(command: command)
            return
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            command: container.decode(String.self, forKey: .command),
            host: container.decodeIfPresent(String.self, forKey: .host),
            session: container.decodeIfPresent(String.self, forKey: .session),
            folder: container.decodeIfPresent(String.self, forKey: .folder)
        )
    }

    /// A plain command encodes back as a plain string.
    func encode(to encoder: Encoder) throws {
        if host == nil, session == nil, folder == nil {
            var container = encoder.singleValueContainer()
            try container.encode(command)
            return
        }
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(command, forKey: .command)
        try container.encodeIfPresent(host, forKey: .host)
        try container.encodeIfPresent(session, forKey: .session)
        try container.encodeIfPresent(folder, forKey: .folder)
    }

    private enum CodingKeys: String, CodingKey {
        case command, host, session, folder
    }
}
