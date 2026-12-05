import Foundation

// MARK: - Fixed actions

/// Actions that don't depend on what's open in Rex: navigating it, new sessions and
/// tabs, commands, layouts, sending text, closing a session, reloading init.lua.
/// `snapshot` is what Navigate Rex goes by when it runs.
extension RexModule {
    static func fixedActions(
        config: RexConfig,
        hasHosts: Bool,
        appIcon: String?,
        snapshot: @escaping @Sendable () async -> RexSnapshot = { RexSnapshot() }
    ) -> [RexAction] {
        var actions = [
            navigateAction(hasHosts: config.showHosts && hasHosts, appIcon: appIcon, snapshot: snapshot),
            newSessionAction(appIcon: appIcon),
            newTabAction(appIcon: appIcon),
            runCommandAction(appIcon: appIcon),
            sendToPaneAction(appIcon: appIcon),
            closeSessionAction(appIcon: appIcon),
            reloadConfigAction(appIcon: appIcon),
        ]
        if config.showHosts, hasHosts {
            actions.insert(newSessionOnHostAction(appIcon: appIcon), at: 2)
        }
        return actions
            + commandActions(config.commands, appIcon: appIcon)
            + layoutActions(config.layouts, appIcon: appIcon)
    }

    private static func newSessionAction(appIcon: String?) -> RexAction {
        RexAction(
            id: ActionID(module: "rex", name: "newSession"),
            title: "New Session",
            subtitle: "Open a new Rex session",
            iconName: "plus.rectangle.on.rectangle",
            appIconPath: appIcon,
            relevanceScore: 0.86,
            keywords: ["rex", "terminal", "session", "new", "shell", "workspace"]
        ) { _ in
            try await RexManager.newSession()
            return .dismiss
        }
    }

    private static func newSessionOnHostAction(appIcon: String?) -> RexAction {
        RexAction(
            id: ActionID(module: "rex", name: "newSessionOnHost"),
            title: "New Session on Host",
            subtitle: "Open a Rex session on a saved remote host",
            iconName: "server.rack",
            appIconPath: appIcon,
            relevanceScore: 0.8,
            keywords: ["rex", "session", "new", "host", "remote", "server", "ssh"],
            parameters: [
                ActionParameter(
                    id: hostParameterID, label: "Host", type: .dynamicSelection(hint: "host"), isRequired: true
                ),
            ]
        ) { values in
            guard let host = values[hostParameterID] else { return .keepOpen }
            try await RexManager.newSession(host: host)
            return .dismiss
        }
    }

    private static func newTabAction(appIcon: String?) -> RexAction {
        RexAction(
            id: ActionID(module: "rex", name: "newTab"),
            title: "New Tab",
            subtitle: "Open a new tab in Rex's current session",
            iconName: "plus.rectangle",
            appIconPath: appIcon,
            relevanceScore: 0.85,
            keywords: ["rex", "terminal", "tab", "new", "shell"]
        ) { _ in
            try await RexManager.perform("client.tab.new")
            return .dismiss
        }
    }

    private static func runCommandAction(appIcon: String?) -> RexAction {
        RexAction(
            id: ActionID(module: "rex", name: "runCommand"),
            title: "Run Command",
            subtitle: "Run a command in a new Rex tab",
            iconName: "text.cursor",
            appIconPath: appIcon,
            relevanceScore: 0.88,
            keywords: ["rex", "terminal", "run", "command", "execute", "shell"],
            parameters: [
                ActionParameter(
                    id: "command",
                    label: "Command",
                    type: .text(placeholder: "Enter command to run..."),
                    isRequired: true
                ),
            ]
        ) { values in
            guard let command = values["command"]?.trimmingCharacters(in: .whitespacesAndNewlines), !command.isEmpty
            else {
                return .showResult(title: "Run Command", body: "Please enter a command to run")
            }
            try await RexManager.run(RexCommand(command: command))
            return .dismiss
        }
    }

    /// Types a line into a pane and presses Return, without leaving the app in front.
    private static func sendToPaneAction(appIcon: String?) -> RexAction {
        RexAction(
            id: ActionID(module: "rex", name: "sendToPane"),
            title: "Send to Pane",
            subtitle: "Type a line into a Rex pane and press Return",
            iconName: "arrow.right.to.line",
            appIconPath: appIcon,
            relevanceScore: 0.75,
            keywords: ["rex", "send", "type", "input", "pane", "text", "command"],
            parameters: [
                ActionParameter(
                    id: paneParameterID, label: "Pane", type: .dynamicSelection(hint: "pane"), isRequired: true
                ),
                ActionParameter(
                    id: "text", label: "Text", type: .text(placeholder: "Text to send..."), isRequired: true
                ),
            ]
        ) { values in
            guard let ref = values[paneParameterID], let text = values["text"], !text.isEmpty else {
                return .keepOpen
            }
            let pane = RexRef.decode(ref)
            try await RexManager.send(text, toPane: pane.id, host: pane.host)
            return .dismiss
        }
    }

    private static func closeSessionAction(appIcon: String?) -> RexAction {
        RexAction(
            id: ActionID(module: "rex", name: "closeSession"),
            title: "Close Session",
            subtitle: "Close a Rex session and end its programs",
            iconName: "xmark.rectangle",
            appIconPath: appIcon,
            relevanceScore: 0.6,
            keywords: ["rex", "close", "kill", "session", "quit", "end"],
            parameters: [
                ActionParameter(
                    id: sessionParameterID, label: "Session", type: .dynamicSelection(hint: "session"),
                    isRequired: true
                ),
            ]
        ) { values in
            guard let ref = values[sessionParameterID] else { return .keepOpen }
            let session = RexRef.decode(ref)
            try await RexManager.kill(sessionID: session.id, host: session.host)
            return .dismiss
        }
    }

    private static func reloadConfigAction(appIcon: String?) -> RexAction {
        RexAction(
            id: ActionID(module: "rex", name: "reloadConfig"),
            title: "Reload Configuration",
            subtitle: "Make Rex re-read init.lua",
            iconName: "arrow.clockwise",
            appIconPath: appIcon,
            relevanceScore: 0.7,
            keywords: ["rex", "reload", "config", "configuration", "init.lua", "settings", "refresh"]
        ) { _ in
            do {
                try await RexManager.reloadConfig()
            } catch {
                return .showResult(title: "Reload Configuration", body: error.localizedDescription)
            }
            return .dismiss
        }
    }

    /// Configured commands, each in a new tab whose shell stays open afterwards, or in a
    /// new session on the host it names.
    private static func commandActions(_ commands: [String: RexCommand], appIcon: String?) -> [RexAction] {
        commands.sorted { $0.key < $1.key }.map { name, command in
            var subtitle = command.command
            if let host = command.host { subtitle += " · on \(host)" }
            return RexAction(
                id: ActionID(module: "rex", name: "cmd.\(StableID.hash(name))"),
                title: name,
                subtitle: subtitle,
                iconName: "text.cursor",
                appIconPath: appIcon,
                relevanceScore: 0.86,
                keywords: ["rex", "command", name.lowercased(), command.command.lowercased()]
                    + (command.host.map { [$0.lowercased()] } ?? [])
            ) { _ in
                try await RexManager.run(command)
                return .dismiss
            }
        }
    }

    /// Lua scripts run with `rex do`, such as one that lays out a project's session.
    private static func layoutActions(_ layouts: [String: String], appIcon: String?) -> [RexAction] {
        layouts.sorted { $0.key < $1.key }.map { name, path in
            RexAction(
                id: ActionID(module: "rex", name: "layout.\(StableID.hash(name))"),
                title: name,
                subtitle: "Rex layout · \(abbreviatePath((path as NSString).expandingTildeInPath))",
                iconName: "rectangle.split.3x1",
                appIconPath: appIcon,
                relevanceScore: 0.86,
                keywords: ["rex", "layout", "script", "workspace"] + titleKeywords(name)
            ) { _ in
                try await RexManager.runLayout(path)
                return .dismiss
            }
        }
    }
}
