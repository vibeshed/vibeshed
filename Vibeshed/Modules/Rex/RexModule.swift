import Foundation
import OSLog

/// What the module knows about Rex at one moment, fetched together and cached briefly.
struct RexSnapshot: Sendable {
    var sessions: [RexSession] = []
    var hosts: [RexHost] = []
    var remoteSessions: [RexRemoteSession] = []
    /// Rex.app's own actions that take no arguments (only with `exposeActions`).
    var appActions: [RexAppAction] = []
}

/// Rex (superlogical.com/rex), a terminal whose sessions live in a server that outlives
/// the app: rows that go to a session or pane, with what its programs report (an agent
/// blocked on a permission prompt ranks first); saved remote hosts and their sessions;
/// new sessions, tabs and commands; text sent to a pane; layout scripts; and, opt-in,
/// Rex's own command palette.
actor RexModule: ModuleConfigurable {
    let id = "rex"
    let displayName = "Rex"
    let iconName = "terminal"
    var isEnabled = true

    typealias Config = RexConfig
    static var defaultConfig: Config? {
        .init()
    }

    var automationTargets: [String] {
        [RexApp.bundleID]
    }

    static let sessionPrefix = "session."
    static let panePrefix = "pane."
    static let remotePrefix = "remote."
    static let hostPrefix = "host."
    static let appActionPrefix = "action."
    static let rowPrefixes = [sessionPrefix, panePrefix, remotePrefix, hostPrefix, appActionPrefix]

    var config = RexConfig()
    let log = Log.module("rex")
    /// Listing runs the CLI (and AppleScript for remote sessions): cache it so repeated
    /// picker fetches don't spawn them each time.
    private var snapshotCache = TimedCache<RexSnapshot>(ttl: 5)
    /// Rex's action list only changes with its version and init.lua.
    private var appActionsCache = TimedCache<[RexAppAction]>(ttl: 300)

    func initialize(context _: ModuleContext) async throws {
        log.info("Rex module initialized")
    }

    func configDidUpdate(_ config: RexConfig) async {
        self.config = config
        snapshotCache.invalidate()
    }

    static func validate(_ config: RexConfig) -> ConfigValidationResult {
        var errors: [String] = []
        if !(1 ... 50).contains(config.maxResults) {
            errors.append("maxResults must be between 1 and 50")
        }
        for (name, command) in config.commands where command.command.trimmingCharacters(in: .whitespaces).isEmpty {
            errors.append("command '\(name)' is empty")
        }
        return errors.isEmpty ? .valid : .invalid(errors)
    }

    func provideActions(query _: String, scoring _: ScoringContext) async -> [any Action] {
        guard RexApp.isInstalled else { return [] }
        let snapshot = await snapshot()
        let appIcon = RexApp.appURL?.path
        let actions = Self.fixedActions(config: config, hasHosts: !snapshot.hosts.isEmpty, appIcon: appIcon)
            + Self.rows(snapshot, config: config, appIcon: appIcon)
        return Self.enabled(actions, config: config)
    }

    /// Everything but the rows resolves without asking Rex, so keybindings (checked at
    /// config load) never run the CLI.
    func action(id: ActionID) async -> (any Action)? {
        guard id.moduleID == self.id else { return nil }
        let appIcon = RexApp.appURL?.path
        let fixed = Self.enabled(Self.fixedActions(config: config, hasHosts: true, appIcon: appIcon), config: config)
        if let action = fixed.first(where: { $0.id == id }) {
            return action
        }
        guard Self.rowPrefixes.contains(where: id.actionName.hasPrefix) else { return nil }
        let rows = await Self.rows(snapshot(), config: config, appIcon: appIcon)
        return Self.enabled(rows, config: config).first { $0.id == id }
    }

    func provideParameterOptions(for parameterID: String, in _: ActionID, query _: String) async -> [ParameterOption] {
        await Self.options(for: parameterID, snapshot: snapshot(), config: config)
    }

    /// Failures are cached like results, as what's left empty.
    func snapshot() async -> RexSnapshot {
        if let cached = snapshotCache.value {
            return cached
        }
        let config = config
        async let sessions = fetch("sessions") { try await RexManager.sessions() }
        async let hosts = config.showHosts ? fetch("hosts") { try await RexManager.hosts() } : nil
        var snapshot = await RexSnapshot(sessions: sessions ?? [], hosts: hosts ?? [])
        // Only someone with saved hosts has remote sessions; skip the AppleScript otherwise.
        if config.showHosts, !snapshot.hosts.isEmpty {
            snapshot.remoteSessions = await fetch("remote sessions") { try await RexManager.remoteSessions() } ?? []
        }
        if config.exposeActions {
            snapshot.appActions = await appActions()
        }
        snapshotCache.store(snapshot)
        return snapshot
    }

    func invalidateSnapshot() {
        snapshotCache.invalidate()
    }

    private func appActions() async -> [RexAppAction] {
        if let cached = appActionsCache.value {
            return cached
        }
        guard RexApp.isRunning else { return [] }
        let actions = await fetch("app actions") { try await RexManager.appActions() } ?? []
        if !actions.isEmpty {
            appActionsCache.store(actions)
        }
        return actions
    }

    private nonisolated func fetch<T>(_ what: String, _ body: () async throws -> T) async -> T? {
        do {
            return try await body()
        } catch {
            log.info("Not listing Rex \(what, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// `enabledActions` takes full names (`newTab`) or a family prefix (`cmd`, `pane`).
    static func enabled(_ actions: [RexAction], config: RexConfig) -> [RexAction] {
        guard let enabled = config.enabledActions else { return actions }
        return actions.filter { action in
            let name = action.id.actionName
            return enabled.contains(name) || enabled.contains(String(name.prefix { $0 != "." }))
        }
    }
}
