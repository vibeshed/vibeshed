import Foundation

// MARK: - Rows

/// Rows for what's in Rex: sessions on this Mac and on saved hosts, the panes of
/// sessions with more than one, the hosts, and Rex's own actions.
extension RexModule {
    static func rows(_ snapshot: RexSnapshot, config: RexConfig, appIcon: String?) -> [RexAction] {
        let sessions = Array(snapshot.sessions.prefix(config.maxResults))
        var rows = sessions.enumerated().map { index, session in
            sessionRow(session, index: index, config: config, appIcon: appIcon)
        }
        if config.listPanes {
            let panes = sessions.filter { $0.panes.count > 1 }.flatMap { session in
                session.tabs.flatMap { tab in tab.panes.map { (pane: $0, tab: tab, session: session) } }
            }
            rows += panes.prefix(config.maxResults).enumerated().map { index, entry in
                paneRow(entry.pane, at: (entry.tab, entry.session), index: index, config: config, appIcon: appIcon)
            }
        }
        if config.showHosts {
            rows += snapshot.remoteSessions.prefix(config.maxResults).enumerated().map { index, session in
                remoteSessionRow(session, index: index, appIcon: appIcon)
            }
            rows += snapshot.hosts.map { host in
                hostRow(
                    host,
                    sessions: snapshot.sessions.filter { $0.host == host.label },
                    unlisted: snapshot.remoteSessions.filter { $0.hostName == host.label },
                    config: config,
                    appIcon: appIcon
                )
            }
        }
        rows += snapshot.appActions.map { appActionRow($0, appIcon: appIcon) }
        return rows
    }

    static func sessionRow(_ session: RexSession, index: Int, config: RexConfig, appIcon: String?) -> RexAction {
        var keywords = ["rex", "session", "terminal"] + titleKeywords(session.label) + hostKeywords(session.host)
        for pane in session.panes {
            keywords += paneKeywords(pane)
        }
        let sessionID = session.id
        // With the host: two saved hosts can reach the same server, and the picker needs
        // each row's id to be its own.
        let ref = RexRef.encode(session.id, host: session.host)
        return RexAction(
            id: ActionID(module: "rex", name: sessionPrefix + StableID.hash(ref)),
            title: sessionTitle(session),
            subtitle: sessionSubtitle(session, showCWD: config.showCWD),
            iconName: "rectangle.stack",
            appIconPath: appIcon,
            relevanceScore: max(0.3, 0.92 - Double(index) * 0.02),
            keywords: keywords,
            isAwaitingUser: session.status?.state == .blocked,
            item: .session(session)
        ) { _ in
            try await RexManager.show(sessionID: sessionID)
            return .dismiss
        }
    }

    /// `location` is the tab the pane is in and that tab's session.
    static func paneRow(
        _ pane: RexPane,
        at location: (tab: RexTab, session: RexSession),
        index: Int,
        config: RexConfig,
        appIcon: String?
    ) -> RexAction {
        let (tab, session) = location
        let ids = (pane: pane.id, tab: tab.id, session: session.id, host: session.host)
        return RexAction(
            id: ActionID(module: "rex", name: panePrefix + StableID.hash(RexRef.encode(pane.id, host: session.host))),
            title: pane.displayTitle,
            subtitle: paneSubtitle(pane, tab: tab, session: session, showCWD: config.showCWD),
            iconName: "terminal",
            appIconPath: appIcon,
            relevanceScore: max(0.3, 0.9 - Double(index) * 0.02),
            keywords: ["rex", "pane", "terminal"] + titleKeywords(session.label) + hostKeywords(session.host)
                + paneKeywords(pane),
            isAwaitingUser: pane.status?.state == .blocked,
            item: .pane(pane, tab: tab, session: session)
        ) { _ in
            try await RexManager.focus(paneID: ids.pane, tabID: ids.tab, sessionID: ids.session, host: ids.host)
            return .dismiss
        }
    }

    static func remoteSessionRow(_ session: RexRemoteSession, index: Int, appIcon: String?) -> RexAction {
        let sessionID = session.id
        let ref = RexRef.encode(session.id, host: session.hostName)
        return RexAction(
            id: ActionID(module: "rex", name: remotePrefix + StableID.hash(ref)),
            title: session.name,
            subtitle: "Session on \(session.hostName)",
            iconName: "network",
            appIconPath: appIcon,
            relevanceScore: max(0.3, 0.88 - Double(index) * 0.02),
            keywords: ["rex", "session", "remote", "host"] + titleKeywords(session.name)
                + titleKeywords(session.hostName),
            item: .remoteSession(session)
        ) { _ in
            try await RexManager.show(sessionID: sessionID)
            return .dismiss
        }
    }

    /// Opens a list of the host's sessions and a new one there. `unlisted` are the ones
    /// Rex.app lists when the host's server couldn't be reached.
    static func hostRow(
        _ host: RexHost,
        sessions: [RexSession],
        unlisted: [RexRemoteSession],
        config: RexConfig,
        appIcon: String?
    ) -> RexAction {
        let label = host.label
        let count = sessions.count + unlisted.count
        return RexAction(
            id: ActionID(module: "rex", name: hostPrefix + StableID.hash(host.label)),
            title: host.label,
            subtitle: "Rex host · \(count == 0 ? "no open sessions" : count == 1 ? "1 session" : "\(count) sessions")",
            iconName: "server.rack",
            appIconPath: appIcon,
            relevanceScore: 0.8,
            keywords: ["rex", "host", "remote", "server", "ssh"] + titleKeywords(host.label),
            item: .host(host)
        ) { _ in
            let rows = sessions.enumerated().map { sessionRow($1, index: $0, config: config, appIcon: appIcon) }
                + unlisted.enumerated().map { remoteSessionRow($1, index: $0, appIcon: appIcon) }
            return .pushActions(rows + [newSessionOnHostRow(label, appIcon: appIcon)])
        }
    }

    static func newSessionOnHostRow(_ host: String, appIcon: String?) -> RexAction {
        RexAction(
            id: ActionID(module: "rex", name: hostPrefix + StableID.hash(host) + ".new"),
            title: "New Session on \(host)",
            subtitle: "Open a Rex session on this host",
            iconName: "plus.rectangle.on.rectangle",
            appIconPath: appIcon,
            relevanceScore: 0.7,
            keywords: ["rex", "new", "session", "host"] + titleKeywords(host)
        ) { _ in
            try await RexManager.newSession(host: host)
            return .dismiss
        }
    }

    static func appActionRow(_ action: RexAppAction, appIcon: String?) -> RexAction {
        let name = action.name
        return RexAction(
            id: ActionID(module: "rex", name: appActionPrefix + action.name),
            title: action.title,
            subtitle: action.category.isEmpty ? "Rex action" : "Rex · \(action.category)",
            iconName: "command",
            appIconPath: appIcon,
            relevanceScore: 0.5,
            keywords: ["rex"] + titleKeywords(action.title) + titleKeywords(action.category)
        ) { _ in
            try await RexManager.perform(name)
            return .dismiss
        }
    }

    // MARK: - Text

    static func sessionTitle(_ session: RexSession) -> String {
        session.label.isEmpty ? "Session" : session.label
    }

    /// A session with one pane reads like that pane, leaving out what the title already
    /// says; a larger one counts its tabs.
    static func sessionSubtitle(_ session: RexSession, showCWD: Bool) -> String {
        var parts = session.host.map { ["on \($0)"] } ?? []
        if session.panes.count == 1, let pane = session.panes.first {
            let title = sessionTitle(session)
            if showCWD, let directory = pane.directory.map(abbreviatePath), directory != title {
                parts.append(directory)
            }
            if let program = pane.program, program != title {
                parts.append(program)
            }
        } else {
            parts.append(count(session.tabs.count, "tab"))
            parts.append(count(session.panes.count, "pane"))
        }
        if let status = session.status {
            parts.append(statusText(status))
        }
        return parts.isEmpty ? "Rex session" : parts.joined(separator: " · ")
    }

    /// Where the pane is, then its folder, program and status.
    static func paneSubtitle(_ pane: RexPane, tab: RexTab, session: RexSession, showCWD: Bool) -> String {
        var parts = [location(tab, in: session)]
        if showCWD, let directory = pane.directory.map(abbreviatePath), directory != pane.displayTitle {
            parts.append(directory)
        }
        if let program = pane.program, program != pane.displayTitle {
            parts.append(program)
        }
        if let status = pane.status {
            parts.append(statusText(status))
        }
        return parts.joined(separator: " · ")
    }

    /// "session › Tab 2", after its host when it's on one.
    static func location(_ tab: RexTab, in session: RexSession) -> String {
        [session.host, session.label, tab.displayName].compactMap(\.self).joined(separator: " › ")
    }

    /// "claude: Blocked: permission", or just the summary when no program named itself.
    static func statusText(_ status: RexStatus) -> String {
        [status.app, status.summary].compactMap(\.self).joined(separator: ": ")
    }

    static func paneKeywords(_ pane: RexPane) -> [String] {
        var keywords = titleKeywords(pane.title)
        if let program = pane.program { keywords.append(program.lowercased()) }
        if let directory = pane.directory {
            keywords.append((directory as NSString).lastPathComponent.lowercased())
        }
        if let app = pane.status?.app { keywords.append(app.lowercased()) }
        return keywords.filter { !$0.isEmpty }
    }

    private static func hostKeywords(_ host: String?) -> [String] {
        host.map { ["remote"] + titleKeywords($0) } ?? []
    }

    static func count(_ number: Int, _ noun: String) -> String {
        "\(number) \(noun)\(number == 1 ? "" : "s")"
    }

    // MARK: - Parameter options

    static let paneParameterID = "pane"
    static let sessionParameterID = "session"
    static let hostParameterID = "host"

    static func options(for parameterID: String, snapshot: RexSnapshot, config _: RexConfig) -> [ParameterOption] {
        switch parameterID {
        case paneParameterID:
            snapshot.sessions.flatMap { session in
                session.tabs.flatMap { tab in
                    tab.panes.map { pane in
                        ParameterOption(
                            id: RexRef.encode(pane.id, host: session.host),
                            label: pane.displayTitle,
                            subtitle: location(tab, in: session),
                            iconName: "terminal",
                            keywords: titleKeywords(session.label) + hostKeywords(session.host) + paneKeywords(pane)
                        )
                    }
                }
            }
        case sessionParameterID:
            snapshot.sessions.map { session in
                ParameterOption(
                    id: RexRef.encode(session.id, host: session.host),
                    label: session.label,
                    subtitle: sessionSubtitle(session, showCWD: true),
                    iconName: "rectangle.stack",
                    keywords: hostKeywords(session.host) + session.panes.flatMap(paneKeywords)
                )
            }
        case hostParameterID:
            snapshot.hosts.map { host in
                ParameterOption(
                    id: host.label,
                    label: host.label,
                    subtitle: host.endpoints.first,
                    iconName: "server.rack"
                )
            }
        default:
            []
        }
    }
}
