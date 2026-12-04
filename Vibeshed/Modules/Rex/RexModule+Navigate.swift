import SwiftUI

// MARK: - Navigate Rex

/// Navigate Rex…: a host, one of its sessions, then one of that session's tabs (what
/// Rex's API calls windows), each list scoped by the step before and filtered as typed.
/// The host step is left out without saved hosts, and the tab step opens on the tab the
/// session shows, so Return twice goes to a session as it is.
///
/// Values may also come from a URI or an alias, so each is taken by id or by name (a tab
/// also by number). A missing host means any; a missing tab, the one the session shows.
extension RexModule {
    static let navigateActionName = "navigate"
    static let tabParameterID = "tab"
    /// The host step's value for this Mac, whose server has no label.
    static let thisMac = ""

    static func navigateAction(
        hasHosts: Bool, appIcon: String?, snapshot: @escaping @Sendable () async -> RexSnapshot
    ) -> RexAction {
        var parameters = [
            ActionParameter(
                id: sessionParameterID, label: "Session", type: .dynamicSelection(hint: "session"), isRequired: true
            ),
            ActionParameter(id: tabParameterID, label: "Tab", type: .dynamicSelection(hint: "tab"), isRequired: true),
        ]
        if hasHosts {
            parameters.insert(
                ActionParameter(
                    id: hostParameterID, label: "Host", type: .dynamicSelection(hint: "host"), isRequired: true
                ),
                at: 0
            )
        }
        return RexAction(
            id: ActionID(module: "rex", name: navigateActionName),
            title: "Navigate Rex…",
            subtitle: hasHosts
                ? "Pick a host, a session, then a tab — each list narrows to the one before"
                : "Pick a session, then one of its tabs",
            iconName: "list.bullet.indent",
            appIconPath: appIcon,
            relevanceScore: 0.87,
            keywords: ["rex", "navigate", "browse", "go", "switch", "jump", "host", "session", "tab", "window"],
            parameters: parameters
        ) { values in
            try await go(to: destination(values, in: snapshot()))
            return .dismiss
        }
    }

    // MARK: - Options

    static func navigateOptions(
        for parameterID: String, collected: ParameterValues, snapshot: RexSnapshot, appIcon: String?
    ) -> [ParameterOption] {
        switch parameterID {
        case hostParameterID:
            return hostOptions(snapshot, appIcon: appIcon)
        case sessionParameterID:
            let host = collected[hostParameterID]
            return sessions(on: host, in: snapshot).map { sessionOption($0, appIcon: appIcon) }
                + unlisted(on: host, in: snapshot).map(unlistedOption)
        case tabParameterID:
            guard let reference = collected[sessionParameterID],
                  let destination = try? session(reference, on: collected[hostParameterID], in: snapshot)
            else { return [] }
            return tabOptions(destination, appIcon: appIcon)
        default:
            return []
        }
    }

    /// This Mac and each saved host, those with sessions to go to.
    private static func hostOptions(_ snapshot: RexSnapshot, appIcon: String?) -> [ParameterOption] {
        let local = sessions(on: thisMac, in: snapshot)
        let here = ParameterOption(
            id: thisMac,
            label: "This Mac",
            subtitle: count(local.count, "session"),
            iconName: "desktopcomputer",
            keywords: ["local", "mac", "this"]
        )
        let hosts = snapshot.hosts.compactMap { host -> ParameterOption? in
            let total = sessions(on: host.label, in: snapshot).count + unlisted(on: host.label, in: snapshot).count
            guard total > 0 else { return nil }
            let subtitle = ([count(total, "session")] + host.endpoints.prefix(1)).joined(separator: " · ")
            return ParameterOption(
                id: host.label,
                label: host.label,
                subtitle: subtitle,
                iconName: "server.rack",
                keywords: ["remote", "host"] + titleKeywords(host.label),
                makePreview: {
                    AnyView(RexPreviewView(
                        title: host.label, subtitle: subtitle, iconName: "server.rack", appIconPath: appIcon,
                        item: .host(host)
                    ))
                }
            )
        }
        return (local.isEmpty ? [] : [here]) + hosts
    }

    private static func sessionOption(_ session: RexSession, appIcon: String?) -> ParameterOption {
        var unhosted = session
        unhosted.host = nil
        let label = session.label.isEmpty ? "Session" : session.label
        let subtitle = sessionSubtitle(unhosted, showCWD: true)
        return ParameterOption(
            id: session.id,
            label: label,
            subtitle: subtitle,
            iconName: session.status?.state == .blocked ? "hand.raised.fill" : "rectangle.stack",
            keywords: session.panes.flatMap(paneKeywords),
            makePreview: {
                AnyView(RexPreviewView(
                    title: label, subtitle: subtitle, iconName: "rectangle.stack", appIconPath: appIcon,
                    item: .session(session)
                ))
            }
        )
    }

    private static func unlistedOption(_ session: RexRemoteSession) -> ParameterOption {
        ParameterOption(
            id: session.id,
            label: session.name,
            subtitle: "Listed by Rex.app; \(session.hostName)'s server didn't answer",
            iconName: "network"
        )
    }

    /// The session's tabs, opening on the one it shows. A session Rex.app lists for an
    /// unreachable host has no tabs to pick: it's opened as it is.
    private static func tabOptions(_ destination: RexDestination, appIcon: String?) -> [ParameterOption] {
        guard case let .session(session) = destination else {
            return [ParameterOption(
                id: "", label: "Open Session", subtitle: "Its host's server didn't answer, so its tabs aren't known",
                iconName: "rectangle.stack", isCurrent: true
            )]
        }
        return session.tabs.map { tabOption($0, in: session, appIcon: appIcon) }
    }

    /// A tab, previewed by its focused pane.
    private static func tabOption(_ tab: RexTab, in session: RexSession, appIcon: String?) -> ParameterOption {
        let subtitle = tabSubtitle(tab)
        let focused = tab.panes.first { $0.id == tab.focusedPaneID } ?? tab.panes.first
        var preview: (@MainActor @Sendable () -> AnyView)?
        if let focused {
            preview = {
                AnyView(RexPreviewView(
                    title: tab.displayName, subtitle: subtitle, iconName: "macwindow", appIconPath: appIcon,
                    item: .pane(focused, tab: tab, session: session)
                ))
            }
        }
        let keywords: [String] = ["tab", "window", String(tab.index)] + titleKeywords(tab.label)
            + tab.panes.flatMap(paneKeywords)
        return ParameterOption(
            id: tab.id,
            label: tab.displayName,
            subtitle: subtitle,
            iconName: tab.panes.count > 1 ? "rectangle.split.2x1" : "macwindow",
            keywords: keywords,
            isCurrent: tab.id == session.activeTabID,
            makePreview: preview
        )
    }

    /// Its panes left to right, then the most pressing status among them.
    static func tabSubtitle(_ tab: RexTab) -> String {
        var parts = [tab.panes.map(\.displayTitle).joined(separator: " | ")]
        if let status = RexStatus.mostPressing(tab.panes.compactMap(\.status)) {
            parts.append(statusText(status))
        }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    // MARK: - Resolving

    /// The sessions on `host`: this Mac's for `thisMac`, a saved host's for its label, all
    /// of them (this Mac's first) when no host was given.
    static func sessions(on host: String?, in snapshot: RexSnapshot) -> [RexSession] {
        guard let host else { return snapshot.sessions }
        return snapshot.sessions.filter { $0.host == (host == thisMac ? nil : host) }
    }

    private static func unlisted(on host: String?, in snapshot: RexSnapshot) -> [RexRemoteSession] {
        guard let host else { return snapshot.remoteSessions }
        return snapshot.remoteSessions.filter { $0.hostName == host }
    }

    /// The session `reference` names on `host`, by id or name (ignoring case).
    static func session(_ reference: String, on host: String?, in snapshot: RexSnapshot) throws -> RexDestination {
        let listed = sessions(on: host, in: snapshot)
        if let session = listed.first(where: { $0.id == reference })
            ?? listed.first(where: { $0.label.caseInsensitiveCompare(reference) == .orderedSame })
        {
            return .session(session)
        }
        let others = unlisted(on: host, in: snapshot)
        if let session = others.first(where: { $0.id == reference })
            ?? others.first(where: { $0.name.caseInsensitiveCompare(reference) == .orderedSame })
        {
            return .unlisted(session)
        }
        let place = host.map { $0 == thisMac ? " on this Mac" : " on \($0)" } ?? ""
        throw RexNavigationError("Rex has no session '\(reference)'\(place)")
    }

    /// Where the picked values lead: a tab of a session, or a session Rex.app lists
    /// without its tabs.
    static func destination(_ values: ParameterValues, in snapshot: RexSnapshot) throws -> RexDestination {
        guard let reference = values[sessionParameterID], !reference.isEmpty else {
            throw RexNavigationError("Pick a Rex session")
        }
        let destination = try session(reference, on: values[hostParameterID], in: snapshot)
        guard case let .session(session) = destination else { return destination }
        guard let tab = try tab(values[tabParameterID], in: session) else { return destination }
        return .tab(tab, in: session)
    }

    /// The tab `reference` names by id, name or number; the one the session shows when
    /// it names none. Nil only for a session without tabs.
    static func tab(_ reference: String?, in session: RexSession) throws -> RexTab? {
        let tabs = session.tabs
        guard let reference, !reference.isEmpty else {
            return tabs.first { $0.id == session.activeTabID } ?? tabs.first
        }
        let named = tabs.first { $0.id == reference }
            ?? tabs.first { $0.displayName.caseInsensitiveCompare(reference) == .orderedSame }
            ?? tabs.first { $0.label.caseInsensitiveCompare(reference) == .orderedSame }
            ?? Int(reference).flatMap { number in tabs.first { $0.index == number } }
        guard let named else {
            throw RexNavigationError("Session '\(session.label)' has no tab '\(reference)'")
        }
        return named
    }

    /// Shows the tab with its focused pane, or the session as Rex last showed it.
    private static func go(to destination: RexDestination) async throws {
        switch destination {
        case let .tab(tab, session):
            if let pane = tab.focusedPaneID ?? tab.panes.first?.id {
                try await RexManager.focus(paneID: pane, tabID: tab.id, sessionID: session.id, host: session.host)
            } else {
                try await RexManager.show(sessionID: session.id)
            }
        case let .session(session):
            try await RexManager.show(sessionID: session.id)
        case let .unlisted(session):
            try await RexManager.show(sessionID: session.id)
        }
    }
}

/// Where Navigate Rex goes.
enum RexDestination: Equatable {
    case tab(RexTab, in: RexSession)
    /// A listed session; as a destination, one without tabs.
    case session(RexSession)
    /// A session on a host whose server didn't answer, as Rex.app lists it.
    case unlisted(RexRemoteSession)
}

struct RexNavigationError: LocalizedError {
    let message: String

    init(_ message: String) {
        self.message = message
    }

    var errorDescription: String? {
        message
    }
}
