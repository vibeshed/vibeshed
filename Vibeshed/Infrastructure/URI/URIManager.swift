import AppKit
import Foundation

@MainActor
@Observable
final class URIManager {
    private(set) var routingErrors: [String: String] = [:]

    private let eventBus: EventBus
    private let configManager: ConfigManager
    private let moduleRegistry: ModuleRegistry
    private let showPicker: (String?) -> Void
    private let togglePicker: () -> Void
    private let showURLChooser: (URL, [any Action]) -> Void

    private var currentConfig: URLRoutingConfig = .init()
    private var previousDefaultBrowser: String?
    private let browserChoices = BrowserChoiceHistory()

    init(
        eventBus: EventBus,
        configManager: ConfigManager,
        moduleRegistry: ModuleRegistry,
        showPicker: @escaping (String?) -> Void,
        togglePicker: @escaping () -> Void,
        showURLChooser: @escaping (URL, [any Action]) -> Void
    ) {
        self.eventBus = eventBus
        self.configManager = configManager
        self.moduleRegistry = moduleRegistry
        self.showPicker = showPicker
        self.togglePicker = togglePicker
        self.showURLChooser = showURLChooser
    }

    // MARK: - Public

    func start() {
        previousDefaultBrowser = BrowserRegistry.systemDefaultBundleID()
        currentConfig = configManager.config.urlRouting
        validateRules()

        if currentConfig.registerAsDefaultBrowser {
            registerAsDefaultBrowser()
        }

        Task { @MainActor [weak self] in
            guard let self else { return }
            let (_, stream) = await eventBus.subscribe()
            for await event in stream {
                switch event {
                case .configReloaded:
                    self.handleConfigReloaded()
                case let .openURL(url):
                    self.handleURL(url)
                default:
                    break
                }
            }
        }

        Log.uri.info("URIManager started with \(self.currentConfig.rules.count, privacy: .public) routing rule(s)")
    }

    func handleURLs(_ urls: [URL]) {
        for url in urls {
            handleURL(url)
        }
    }

    // MARK: - URL Dispatch

    private func handleURL(_ url: URL) {
        let scheme = url.scheme?.lowercased() ?? ""

        switch scheme {
        case "vibeshed":
            handleVibeshedURI(url)
        case "http", "https":
            handleWebURL(url)
        default:
            Log.uri.warning("Unsupported URL scheme: \(scheme, privacy: .public)")
        }
    }

    // MARK: - vibeshed:// URI

    private func handleVibeshedURI(_ url: URL) {
        guard let host = url.host else {
            Log.uri.error("Invalid vibeshed URI: no host in \(url, privacy: .public)")
            return
        }

        let queryItems = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []

        // vibeshed://picker?q=term
        if host == "picker" {
            let searchQuery = queryItems.first { $0.name == "q" }?.value
            showPicker(searchQuery)
            if let searchQuery {
                Log.uri.info("Opened picker via URI with query '\(searchQuery, privacy: .public)'")
            } else {
                Log.uri.info("Opened picker via URI")
            }
            return
        }

        // vibeshed://{module}/{action}?params
        let pathComponents = url.pathComponents.filter { $0 != "/" }
        guard let actionName = pathComponents.first else {
            Log.uri.error("Invalid vibeshed URI: no action in \(url, privacy: .public)")
            return
        }

        let actionID = ActionID(module: host, name: actionName)
        var values: ParameterValues = [:]
        for item in queryItems {
            values[item.name] = item.value ?? ""
        }

        Task {
            await Self.executeAction(actionID, values: values, moduleRegistry: moduleRegistry, eventBus: eventBus)
        }
    }

    // MARK: - HTTP/HTTPS Routing

    private func handleWebURL(_ url: URL) {
        if openZoomMeetingIfPossible(url) {
            return
        }

        if let rule = currentConfig.rules.first(where: { URLPatternMatcher.matches(url: url, pattern: $0.pattern) }) {
            applyRule(rule, for: url)
            return
        }
        showBrowserChooser(for: url)
    }

    // MARK: - Zoom Meeting Links

    /// Zoom join links (https://*.zoom.us/j/...) always launch the Zoom app directly,
    /// bypassing routing rules and the browser chooser, so meetings never open in a
    /// browser tab or show a picker.
    private func openZoomMeetingIfPossible(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased(), host.hasSuffix("zoom.us"),
              let parsed = ZoomManager.parseMeetingInput(url.absoluteString),
              let zoomAppURL = ZoomManager.joinURL(meetingId: parsed.meetingId, password: parsed.password),
              NSWorkspace.shared.urlForApplication(withBundleIdentifier: ZoomManager.bundleID) != nil
        else {
            return false
        }

        NSWorkspace.shared.open(zoomAppURL)
        Log.uri.info("Routed \(url, privacy: .public) to Zoom app")
        return true
    }

    private func applyRule(_ rule: URLRoutingRule, for url: URL) {
        if rule.action == "picker" {
            showPicker(url.absoluteString)
            Log.uri.info("Routed \(url, privacy: .public) to picker")
            return
        }

        if let actionStr = rule.action, actionStr != "picker" {
            let actionID = ActionID(actionStr)
            Task {
                await Self.executeAction(
                    actionID,
                    values: ["url": url.absoluteString],
                    moduleRegistry: moduleRegistry,
                    eventBus: eventBus
                )
            }
            return
        }

        if let browser = rule.browser {
            do {
                try BrowserRegistry.open(url: url, browser: browser, profile: rule.profile)
                let dest = browser + (rule.profile.map { "/\($0)" } ?? "")
                Log.uri.info("Routed \(url, privacy: .public) to \(dest, privacy: .public)")
            } catch {
                let desc = error.localizedDescription
                Log.uri.error(
                    "Failed to open \(url, privacy: .public) in \(browser, privacy: .public): \(desc, privacy: .public)"
                )
                openInDefaultBrowser(url)
            }
            return
        }

        Log.uri.warning("Rule '\(rule.pattern, privacy: .public)' has no browser or action, using default")
        openInDefaultBrowser(url)
    }

    private func openInDefaultBrowser(_ url: URL) {
        if let defaultBrowser = currentConfig.defaultBrowser {
            do {
                try BrowserRegistry.open(url: url, browser: defaultBrowser, profile: currentConfig.defaultProfile)
                Log.uri.info("Routed \(url, privacy: .public) to default browser \(defaultBrowser, privacy: .public)")
            } catch {
                Log.uri.error("Default browser failed: \(error.localizedDescription, privacy: .public)")
                fallbackOpen(url)
            }
        } else {
            fallbackOpen(url)
        }
    }

    private func fallbackOpen(_ url: URL) {
        // Use the browser that was default before we registered, skipping ourselves
        if let prevBrowser = previousDefaultBrowser,
           prevBrowser != Bundle.main.bundleIdentifier
        {
            do {
                try BrowserRegistry.open(url: url, browser: prevBrowser, profile: nil)
                Log.uri
                    .info(
                        "Routed \(url, privacy: .public) to previous default browser \(prevBrowser, privacy: .public)"
                    )
                return
            } catch {
                Log.uri.warning("Previous default browser failed: \(error.localizedDescription, privacy: .public)")
            }
        }
        // Last resort: Safari
        do {
            try BrowserRegistry.open(url: url, browser: "safari", profile: nil)
        } catch {
            Log.uri.error("Cannot open URL \(url, privacy: .public): no browser available")
        }
    }

    // MARK: - Browser Chooser

    private func showBrowserChooser(for url: URL) {
        let actions = BrowserChooserBuilder(
            url: url, defaultBundleID: resolveDefaultBundleID(), choices: browserChoices
        ).actions()
        if actions.isEmpty {
            Log.uri.warning("No browsers found for chooser, falling back")
            openInDefaultBrowser(url)
            return
        }
        showURLChooser(url, actions)
        Log.uri.info("Showing browser chooser for \(url, privacy: .public)")
    }

    private func resolveDefaultBundleID() -> String? {
        if let defaultBrowser = currentConfig.defaultBrowser {
            return BrowserRegistry.resolveBundleID(defaultBrowser)
        }
        return previousDefaultBrowser
    }

    // MARK: - Config Reload

    private func handleConfigReloaded() {
        let newConfig = configManager.config.urlRouting
        guard newConfig != currentConfig else { return }
        currentConfig = newConfig
        routingErrors = [:]
        validateRules()

        if currentConfig.registerAsDefaultBrowser {
            registerAsDefaultBrowser()
        }

        Log.uri.info("URL routing config reloaded with \(self.currentConfig.rules.count, privacy: .public) rule(s)")
    }
}

// MARK: - Validation

extension URIManager {
    private func validateRules() {
        routingErrors = [:]
        for (index, rule) in currentConfig.rules.enumerated() {
            let key = "\(index):\(rule.pattern)"

            let patternResult = URLPatternMatcher.validate(pattern: rule.pattern)
            if !patternResult.isValid {
                let message = patternResult.errors.joined(separator: "; ")
                routingErrors[key] = message
                Log.uri.error("Invalid routing rule #\(index, privacy: .public): \(message, privacy: .public)")
                continue
            }

            if rule.browser == nil, rule.action == nil {
                let message = "Rule must specify either 'browser' or 'action'"
                routingErrors[key] = message
                let ruleLabel = "#\(index) '\(rule.pattern)'"
                Log.uri.error("Invalid routing rule \(ruleLabel, privacy: .public): \(message, privacy: .public)")
                continue
            }

            if let browser = rule.browser {
                let bundleID = BrowserRegistry.resolveBundleID(browser)
                if !BrowserRegistry.isInstalled(bundleID) {
                    let pat = rule.pattern
                    let target = "'\(browser)' (bundle: \(bundleID))"
                    Log.uri.warning(
                        "Browser \(target, privacy: .public) not found for rule '\(pat, privacy: .public)'"
                    )
                }
            }

            if let action = rule.action, action != "picker" {
                let actionID = ActionID(action)
                let subject = "Action '\(action)' for rule '\(rule.pattern)'"
                Task { [weak self] in
                    guard let self else { return }
                    if await moduleRegistry.findAction(id: actionID) == nil {
                        Log.uri.warning("\(subject, privacy: .public) not currently available")
                    }
                }
            }
        }
    }

    // MARK: - Default Browser Registration

    private func registerAsDefaultBrowser() {
        if previousDefaultBrowser == nil {
            previousDefaultBrowser = BrowserRegistry.systemDefaultBundleID()
        }

        let bundleID = Bundle.main.bundleIdentifier ?? "com.ivandmitriev.Vibeshed"

        if BrowserRegistry.systemDefaultBundleID() == bundleID {
            Log.uri.info("Already registered as default browser")
            return
        }

        guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            Log.uri.error("Cannot find own application URL for default browser registration")
            return
        }

        NSWorkspace.shared.setDefaultApplication(at: appURL, toOpenURLsWithScheme: "http") { error in
            if let error {
                Log.uri
                    .warning(
                        "Default browser registration (http) failed: \(error.localizedDescription, privacy: .public)"
                    )
            }
        }
        NSWorkspace.shared.setDefaultApplication(at: appURL, toOpenURLsWithScheme: "https") { error in
            if let error {
                Log.uri
                    .warning(
                        "Default browser registration (https) failed: \(error.localizedDescription, privacy: .public)"
                    )
            } else {
                Log.uri.info("Registered as default browser")
            }
        }
    }

    // MARK: - Action Execution

    private static func executeAction(
        _ actionID: ActionID,
        values: ParameterValues,
        moduleRegistry: ModuleRegistry,
        eventBus: EventBus
    ) async {
        guard let action = await moduleRegistry.findAction(id: actionID) else {
            Log.uri.error("Action not found: \(actionID, privacy: .public)")
            return
        }

        do {
            _ = try await action.run(with: values)
        } catch {
            Log.uri
                .error("Action \(actionID, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
        }
    }
}
