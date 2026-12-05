import Foundation

/// Rex (superlogical.com/rex): imports the palette as a Rex theme, which Rex selects for
/// its light or dark appearance (whichever the colors are) and shows live in every pane.
/// Rex keeps a theme per appearance, so the palette goes in as "Vibeshed Light" or
/// "Vibeshed Dark", each import replacing the theme of that name: a pair of themes that
/// follows the system fills both. `apps: { rex: "<theme>" }` selects one of Rex's own
/// themes instead, by name or id.
///
/// Rex takes settings from other programs only while it runs and has Remote Control on
/// (Settings › General); a theme switched to while it's closed is applied once it opens.
struct RexTarget: ThemeTarget {
    let id = ThemeTargetID.rex
    let displayName = "Rex"
    var supportsPreview: Bool {
        true
    }

    static var themeDirectory: String {
        ThemeFiles.home.appendingPathComponent("Library/Application Support/Vibeshed/Theme/Rex").path
    }

    /// Rex names an imported theme after its file.
    static func themeName(_ mode: ThemeMode) -> String {
        mode == .dark ? "Vibeshed Dark" : "Vibeshed Light"
    }

    static func themePath(_ mode: ThemeMode) -> String {
        "\(themeDirectory)/\(themeName(mode))"
    }

    func apply(_ request: ThemeApplyRequest) async -> ThemeTargetOutcome {
        guard RexApp.isInstalled else { return .skipped("not installed") }
        guard RexApp.isRunning, let cli = RexCLI.locate() else { return .skipped("not running") }
        do {
            if let theme = request.override(.rex) {
                try await RexPreferences.select(theme, preferring: request.palette.mode, cli: cli)
            } else {
                try await Self.importPalette(request.palette, themeName: request.theme.name, cli: cli)
            }
            return .applied()
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    /// Puts back the theme files and re-imports the ones a preview changed, then gives
    /// each appearance its theme again. A theme the preview imported for the first time
    /// stays in Rex's list: no action deletes one.
    func snapshot(config _: ThemeConfig) async -> ThemeRestore? {
        guard RexApp.isRunning, let cli = RexCLI.locate() else { return nil }
        let selected = RexPreferences.selectedThemes()
        let files = ThemeMode.allCases.map { (path: Self.themePath($0), text: ThemeFiles.read(Self.themePath($0))) }
        return {
            for file in files where ThemeFiles.read(file.path) != file.text {
                guard let text = file.text else {
                    try? FileManager.default.removeItem(atPath: file.path)
                    continue
                }
                try? ThemeFiles.write(text, to: file.path)
                try? await RexPreferences.importTheme(at: file.path, cli: cli)
            }
            for (mode, themeID) in selected {
                try? await RexPreferences.select(themeID, for: mode, cli: cli)
            }
        }
    }

    /// What it takes to show a palette in Rex.
    enum Step: Equatable {
        case none
        /// Rex has the palette as this theme, but neither appearance uses it.
        case select(themeID: String, for: ThemeMode)
        case importFile
    }

    /// Imports only what Rex doesn't have yet: every import shows a notice in Rex, and the
    /// theme is applied again each time Rex opens. `previous` is the file as last
    /// imported, `imported` the theme Rex made from it.
    static func step(
        for text: String, previous: String?, imported: RexTheme?, selected: [ThemeMode: String]
    ) -> Step {
        guard previous == text, let imported else { return .importFile }
        if selected.values.contains(imported.id) { return .none }
        guard let mode = imported.appearance else { return .importFile }
        return .select(themeID: imported.id, for: mode)
    }

    /// The file always holds what Rex last imported from it.
    static func importPalette(_ palette: ThemePalette, themeName: String, cli: RexCLI) async throws {
        let path = themePath(palette.mode)
        let text = GhosttyTarget.themeFile(palette, themeName: themeName)
        let previous = ThemeFiles.read(path)
        let imported = RexPreferences.customTheme(fileName: Self.themeName(palette.mode))
        switch step(for: text, previous: previous, imported: imported, selected: RexPreferences.selectedThemes()) {
        case .none:
            return
        case let .select(themeID, mode):
            return try await RexPreferences.select(themeID, for: mode, cli: cli)
        case .importFile:
            break
        }
        try ThemeFiles.write(text, to: path)
        do {
            try await RexPreferences.importTheme(at: path, cli: cli)
        } catch {
            if let previous {
                try? ThemeFiles.write(previous, to: path)
            } else {
                try? FileManager.default.removeItem(atPath: path)
            }
            throw error
        }
    }
}

/// Rex.app's theme and font settings: read from its defaults, changed through its actions
/// (`rex do`), which it applies live. Writing its defaults wouldn't reach a running Rex.
enum RexPreferences {
    static let importAction = "client.theme.import"
    static let fontAction = "client.setting.terminal.typography.font"

    static func paletteAction(_ mode: ThemeMode) -> String {
        "client.setting.themes.\(mode.rawValue).palette"
    }

    /// The theme each appearance uses, by id (`merino-dark`, `custom-<UUID>`).
    static func selectedThemes() -> [ThemeMode: String] {
        var themes: [ThemeMode: String] = [:]
        for mode in ThemeMode.allCases {
            themes[mode] = value("Workspace.\(mode.rawValue)ThemeID") as? String
        }
        return themes
    }

    /// The terminal font family; nil while Rex uses its default.
    static var terminalFont: String? {
        value("Workspace.terminalFontName") as? String
    }

    /// Themes imported into Rex.
    static func customThemes() -> [RexTheme] {
        guard let data = value("Workspace.customThemes") as? Data else { return [] }
        return (try? JSONDecoder().decode([RexTheme].self, from: data)) ?? []
    }

    /// The themes Rex comes with, from the catalogue in its bundle.
    static func builtInThemes() -> [RexTheme] {
        let path = "Contents/Resources/SuperUI_SuperDesignTokens.bundle/Contents/Resources/themes.json"
        guard let url = RexApp.appURL?.appendingPathComponent(path), let data = try? Data(contentsOf: url) else {
            return []
        }
        return (try? JSONDecoder().decode([RexTheme].self, from: data)) ?? []
    }

    /// The theme `reference` names, by id or name, ignoring case.
    static func theme(_ reference: String, among themes: [RexTheme]) -> RexTheme? {
        themes.first { $0.id == reference }
            ?? themes.first { $0.name?.caseInsensitiveCompare(reference) == .orderedSame }
    }

    static func customTheme(fileName: String) -> RexTheme? {
        customThemes().first { $0.fileName == fileName }
    }

    /// Creates a custom theme from a Ghostty theme file, or updates the one imported from
    /// a file of that name, and selects it for the appearance its colors suit.
    static func importTheme(at path: String, cli: RexCLI) async throws {
        try await cli.perform(importAction, args: ["path": path])
    }

    /// Gives an appearance a theme, by name or id. Rex refuses one of the other appearance.
    static func select(_ theme: String, for mode: ThemeMode, cli: RexCLI) async throws {
        try await cli.perform(paletteAction(mode), args: ["value": theme])
    }

    /// Selects one of Rex's themes for the appearance it's made for. Looked up first, not
    /// tried on each appearance: Rex shows a notice for every action it refuses. A theme
    /// that isn't listed goes to `mode`, for Rex to judge, if its catalogue can't be read.
    static func select(_ reference: String, preferring mode: ThemeMode, cli: RexCLI) async throws {
        let builtIn = builtInThemes()
        let known = theme(reference, among: builtIn + customThemes())
        guard known != nil || builtIn.isEmpty else {
            throw RexCLI.Failure.notFound("Rex has no theme named '\(reference)'")
        }
        do {
            try await select(known?.id ?? reference, for: known?.appearance ?? mode, cli: cli)
        } catch let RexCLI.Failure.failed(message) where message.contains("invalid_value") {
            throw RexCLI.Failure.notFound("Rex has no \(mode.rawValue) theme named '\(reference)'")
        }
    }

    static func setFont(_ family: String, cli: RexCLI) async throws {
        do {
            try await cli.perform(fontAction, args: ["value": family])
        } catch let RexCLI.Failure.failed(message) where message.contains("invalid_value") {
            throw RexCLI.Failure.failed("Rex can't find the font \(family)")
        }
    }

    /// Read fresh each time: Rex changes these while Vibeshed runs.
    private static func value(_ key: String) -> Any? {
        CFPreferencesAppSynchronize(RexApp.bundleID as CFString)
        return CFPreferencesCopyAppValue(key as CFString, RexApp.bundleID as CFString)
    }
}

/// One of Rex's themes, built in (`themes.json`) or imported (`Workspace.customThemes`):
/// `{"id", "name", "appearance", "source", "palette"}`, an imported one's source being
/// `{"ghosttyFile": {"fileName"}}`.
struct RexTheme: Decodable, Equatable {
    let id: String
    let name: String?
    /// For an imported theme, the name of its file, which later imports match on.
    let fileName: String?
    let appearance: ThemeMode?

    init(id: String, name: String? = nil, fileName: String? = nil, appearance: ThemeMode?) {
        self.id = id
        self.name = name
        self.fileName = fileName
        self.appearance = appearance
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try? container.decodeIfPresent(String.self, forKey: .name)
        appearance = try? container.decodeIfPresent(String.self, forKey: .appearance).flatMap(ThemeMode.init)
        let source = try? container.nestedContainer(keyedBy: CodingKeys.self, forKey: .source)
        let file = try? source?.nestedContainer(keyedBy: CodingKeys.self, forKey: .ghosttyFile)
        fileName = try? file?.decodeIfPresent(String.self, forKey: .fileName)
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, appearance, source, ghosttyFile, fileName
    }
}
