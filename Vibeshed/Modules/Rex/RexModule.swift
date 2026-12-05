import Foundation
import os
import OSLog

/// What the module knows about Rex at one moment, fetched together and cached briefly.
struct RexSnapshot: Sendable {
    /// This Mac's sessions, then each saved host's, in the order Rex lists hosts.
    var sessions: [RexSession] = []
    var hosts: [RexHost] = []
    /// Rex.app's list of the sessions on hosts whose own server couldn't be reached.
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
    private var snapshotCache: TimedCache<RexSnapshot>
    /// The listing under way, which everyone asking meanwhile waits on instead of
    /// starting their own, and a count that keeps one started before an invalidation
    /// from being stored.
    private var listing: Task<RexSnapshot, Never>?
    private var listingGeneration = 0
    /// Lists Rex in tests, in place of the CLI.
    private let lister: (@Sendable () async -> RexSnapshot)?
    /// Set when the picker got the last listing because a new one was slow: the picker
    /// hears when that one is in.
    private var announcesListing = false
    private var eventBus: EventBus?
    /// How long the picker's fetch waits for a new listing before taking the last one,
    /// within the 2 s `ModuleRegistry` gives a module. A host that doesn't answer takes
    /// the CLI's 5 s timeout.
    private let listingWait: Duration
    /// Hosts whose server didn't answer, and until when they aren't dialed again: an
    /// asleep laptop would otherwise hold up every listing by the CLI's timeout.
    private var unreachableUntil: [String: Date] = [:]
    static let unreachableBackoff: TimeInterval = 60
    /// Rex's action list only changes with its version and init.lua.
    private var appActionsCache = TimedCache<[RexAppAction]>(ttl: 300)

    init(
        lister: (@Sendable () async -> RexSnapshot)? = nil,
        snapshotTTL: TimeInterval = 5,
        listingWait: Duration = .seconds(1),
        eventBus: EventBus? = nil
    ) {
        self.lister = lister
        snapshotCache = TimedCache(ttl: snapshotTTL)
        self.listingWait = listingWait
        self.eventBus = eventBus
    }

    func initialize(context: ModuleContext) async throws {
        eventBus = context.eventBus
        log.info("Rex module initialized")
    }

    func configDidUpdate(_ config: RexConfig) async {
        self.config = config
        invalidateSnapshot()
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
        let snapshot = await pickerSnapshot()
        let appIcon = RexApp.appURL?.path
        let actions = Self.fixedActions(
            config: config, hasHosts: !snapshot.hosts.isEmpty, appIcon: appIcon, snapshot: { await self.lastSnapshot() }
        ) + Self.rows(snapshot, config: config, appIcon: appIcon)
        return Self.enabled(actions, config: config)
    }

    /// Everything but the rows resolves without asking Rex, so keybindings (checked at
    /// config load) never run the CLI. Navigate Rex asks for a host unless the last
    /// listing found none.
    func action(id: ActionID) async -> (any Action)? {
        guard id.moduleID == self.id else { return nil }
        let appIcon = RexApp.appURL?.path
        let hasHosts = snapshotCache.last.map { !$0.hosts.isEmpty } ?? true
        let fixed = Self.enabled(
            Self.fixedActions(
                config: config,
                hasHosts: hasHosts,
                appIcon: appIcon,
                snapshot: { await self.lastSnapshot() }
            ),
            config: config
        )
        if let action = fixed.first(where: { $0.id == id }) {
            return action
        }
        guard Self.rowPrefixes.contains(where: id.actionName.hasPrefix) else { return nil }
        let rows = await Self.rows(snapshot(), config: config, appIcon: appIcon)
        return Self.enabled(rows, config: config).first { $0.id == id }
    }

    func provideParameterOptions(for parameterID: String, in actionID: ActionID, query: String) async
        -> [ParameterOption]
    {
        await provideParameterOptions(for: parameterID, in: actionID, query: query, collected: .empty)
    }

    /// Navigate Rex's steps each list what's in the one picked before. Options come
    /// from the last listing, so no step waits on a host that doesn't answer.
    func provideParameterOptions(
        for parameterID: String, in actionID: ActionID, query _: String, collected: ParameterValues
    ) async -> [ParameterOption] {
        let snapshot = await lastSnapshot()
        guard actionID.actionName == Self.navigateActionName else {
            return Self.options(for: parameterID, snapshot: snapshot, config: config)
        }
        return Self.navigateOptions(
            for: parameterID, collected: collected, snapshot: snapshot, appIcon: RexApp.appURL?.path
        )
    }

    // MARK: - Listing

    /// A listing at most `snapshotTTL` old, waiting for a new one when the last is older.
    func snapshot() async -> RexSnapshot {
        if let cached = snapshotCache.value {
            return cached
        }
        return await relist().value
    }

    /// The last listing whatever its age, relisted in the background when it's stale;
    /// waits only when there's none. A saved host that doesn't answer would otherwise
    /// hold up each of Navigate Rex's steps by the CLI's timeout.
    func lastSnapshot() async -> RexSnapshot {
        if let cached = snapshotCache.value {
            return cached
        }
        let relisting = relist()
        if let last = snapshotCache.last {
            return last
        }
        return await relisting.value
    }

    /// For the picker's rows: a new listing if it comes within `listingWait`, else the
    /// last one (nothing before the first), and the picker hears when the new one is in.
    func pickerSnapshot() async -> RexSnapshot {
        if let cached = snapshotCache.value {
            return cached
        }
        let relisting = relist()
        if let fresh = await Self.value(of: relisting, within: listingWait) {
            return fresh
        }
        // It may have come in while this waited to get back on the actor.
        if let cached = snapshotCache.value {
            return cached
        }
        announcesListing = true
        return snapshotCache.last ?? RexSnapshot()
    }

    func invalidateSnapshot() {
        snapshotCache.invalidate()
        listing = nil
        listingGeneration += 1
    }

    /// The task's value if it's done within `wait`. The task isn't cancelled (others may
    /// be waiting on it), and isn't waited out the way a task group would.
    private static func value<T: Sendable>(of task: Task<T, Never>, within wait: Duration) async -> T? {
        let answered = OSAllocatedUnfairLock(initialState: false)
        let claim = { @Sendable in
            answered.withLock { done in
                defer { done = true }
                return !done
            }
        }
        return await withCheckedContinuation { continuation in
            Task {
                let value = await task.value
                if claim() { continuation.resume(returning: value) }
            }
            Task {
                try? await Task.sleep(for: wait)
                if claim() { continuation.resume(returning: nil) }
            }
        }
    }

    /// Starts a listing unless one is under way, and returns it to wait on.
    private func relist() -> Task<RexSnapshot, Never> {
        if let listing {
            return listing
        }
        let generation = listingGeneration
        let task = Task { await self.list(generation: generation) }
        listing = task
        return task
    }

    /// One started before an invalidation goes to those waiting on it, but isn't kept.
    private func list(generation: Int) async -> RexSnapshot {
        let snapshot: RexSnapshot = if let lister {
            await lister()
        } else {
            await listRex(generation: generation)
        }
        if generation == listingGeneration {
            snapshotCache.store(snapshot)
            listing = nil
            if announcesListing {
                announcesListing = false
                await eventBus?.publish(.moduleActionsChanged(moduleID: id))
            }
        }
        return snapshot
    }

    /// Failures are kept like results, as what's left empty.
    private func listRex(generation: Int) async -> RexSnapshot {
        let config = config
        async let sessions = fetch("sessions") { try await RexManager.sessions() }
        async let hosts = config.showHosts ? fetch("hosts") { try await RexManager.hosts() } : nil
        var snapshot = await RexSnapshot(sessions: sessions ?? [], hosts: hosts ?? [])
        if config.showHosts, !snapshot.hosts.isEmpty {
            let (remote, unlisted) = await remoteSessions(on: snapshot.hosts, generation: generation)
            snapshot.sessions += remote
            // Rex.app may still have a connection to a host the CLI can't reach.
            if !unlisted.isEmpty {
                let fromApp = await fetch("remote sessions") { try await RexManager.remoteSessions() } ?? []
                snapshot.remoteSessions = fromApp.filter { unlisted.contains($0.hostName) }
            }
        }
        if config.exposeActions {
            snapshot.appActions = await appActions()
        }
        return snapshot
    }

    /// Every host's sessions, listed on its own server in parallel, and the labels of
    /// hosts that weren't listed. A listing started before an invalidation leaves the
    /// back-off alone: a newer one may have reached a host since this one dialed it.
    private func remoteSessions(
        on hosts: [RexHost], generation: Int
    ) async -> (sessions: [RexSession], unlisted: Set<String>) {
        let now = Date()
        let labels = hosts.map(\.label)
        let dialed = labels.filter { (unreachableUntil[$0] ?? .distantPast) <= now }
        let listed = await withTaskGroup(of: (String, [RexSession]?).self) { group in
            for label in dialed {
                group.addTask {
                    let sessions = await self.fetch("sessions on \(label)") {
                        try await RexManager.sessions(onHost: label)
                    }
                    return (label, sessions)
                }
            }
            var listed: [String: [RexSession]] = [:]
            for await (label, sessions) in group {
                listed[label] = sessions
            }
            return listed
        }
        if generation == listingGeneration {
            for label in dialed {
                unreachableUntil[label] = listed[label] == nil ? now.addingTimeInterval(Self.unreachableBackoff) : nil
            }
        }
        let sessions = labels.flatMap { listed[$0] ?? [] }
        return (sessions, Set(labels.filter { listed[$0] == nil }))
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
