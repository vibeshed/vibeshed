@testable import Vibeshed
import XCTest

final class RexThemeTests: XCTestCase {
    func testTargetsAreWiredIn() {
        XCTAssertTrue(ThemeTargetID.defaults.contains(.rex))
        XCTAssertTrue(ThemeApplier.targets.contains { $0.id == .rex && $0.supportsPreview })
        XCTAssertTrue(FontApplier.targets.contains { $0.id == .rex && $0.supportsPreview })
        XCTAssertTrue(ThemeModule.fontsAppliedWhileRunning.contains(.rex))

        var config = ThemeConfig()
        config.themes = [ThemeDefinition(name: "Mine", base: "Nord", apps: ["rex": "Abyssal Trench"])]
        XCTAssertTrue(ThemeModule.validate(config).isValid)
    }

    func testEachAppearanceGetsItsOwnThemeFile() {
        XCTAssertEqual(RexTarget.themeName(.dark), "Vibeshed Dark")
        XCTAssertEqual(RexTarget.themeName(.light), "Vibeshed Light")
        XCTAssertTrue(RexTarget.themePath(.light).hasSuffix("Vibeshed/Theme/Rex/Vibeshed Light"))
        XCTAssertEqual(RexPreferences.paletteAction(.dark), "client.setting.themes.dark.palette")
    }

    /// The shape of `Workspace.customThemes` in Rex 1.0's defaults, palette cut short.
    func testReadsRexsImportedThemes() throws {
        let json = """
        [{"createdAt": 818080498.6, "source": {"ghosttyFile": {"fileName": "Vibeshed Dark"}},
          "name": "Vibeshed Dark", "id": "custom-43A4", "appearance": "dark",
          "palette": {"background": {"red": 0.1, "green": 0.1, "blue": 0.15}}},
         {"name": "Made in Rex", "id": "custom-77", "appearance": "sepia"}]
        """
        let themes = try JSONDecoder().decode([RexTheme].self, from: Data(json.utf8))
        XCTAssertEqual(themes, [
            RexTheme(id: "custom-43A4", name: "Vibeshed Dark", fileName: "Vibeshed Dark", appearance: .dark),
            RexTheme(id: "custom-77", name: "Made in Rex", appearance: nil),
        ])
    }

    func testFindsRexsOwnThemesByIdOrName() throws {
        // Rex 1.0's `themes.json`: a list, each built-in's source a set of colors.
        let json = """
        [{"id": "abyssal-trench", "name": "Abyssal Trench", "appearance": "dark",
          "source": {"background": "#0f1c2a", "ansi": []}, "palette": []},
         {"id": "sunlit-parchment", "name": "Sunlit Parchment", "appearance": "light"}]
        """
        let themes = try JSONDecoder().decode([RexTheme].self, from: Data(json.utf8))
        XCTAssertNil(themes[0].fileName)
        XCTAssertEqual(RexPreferences.theme("abyssal-trench", among: themes)?.appearance, .dark)
        XCTAssertEqual(RexPreferences.theme("sunlit parchment", among: themes)?.id, "sunlit-parchment")
        XCTAssertNil(RexPreferences.theme("Parchment", among: themes))
    }

    func testImportsOnlyWhatRexLacks() {
        let theme = RexTheme(id: "custom-1", fileName: "Vibeshed Dark", appearance: .dark)
        let shown: [ThemeMode: String] = [.light: "merino-light", .dark: "custom-1"]
        let elsewhere: [ThemeMode: String] = [.light: "merino-light", .dark: "abyssal-trench"]

        XCTAssertEqual(RexTarget.step(for: "a", previous: "a", imported: theme, selected: shown), .none)
        XCTAssertEqual(
            RexTarget.step(for: "a", previous: "a", imported: theme, selected: elsewhere),
            .select(themeID: "custom-1", for: .dark)
        )
        // New colors, a first import, or a theme deleted in Rex.
        XCTAssertEqual(RexTarget.step(for: "b", previous: "a", imported: theme, selected: shown), .importFile)
        XCTAssertEqual(RexTarget.step(for: "a", previous: nil, imported: nil, selected: shown), .importFile)
        XCTAssertEqual(RexTarget.step(for: "a", previous: "a", imported: nil, selected: shown), .importFile)
        let unknown = RexTheme(id: "custom-1", fileName: "Vibeshed Dark", appearance: nil)
        XCTAssertEqual(RexTarget.step(for: "a", previous: "a", imported: unknown, selected: elsewhere), .importFile)
    }

    /// Rex opening sets its font again; a font preview open meanwhile isn't ended by it,
    /// so Escape still puts back what the preview changed.
    func testFontReappliedWhileAPreviewIsOpenWaitsItOut() async {
        let log = FontLog()
        let applier = FontApplier(targets: [RecordingFontTarget(log: log)])
        var config = ThemeConfig()
        config.targets = ["rex"]
        await applier.preview(Self.font("b"), config: config, isCurrent: false)
        await applier.applyUnlessPreviewing(Self.font("a"), config: config, only: [.rex])
        await applier.endPreview(committed: false)
        let entries = await log.entries
        XCTAssertEqual(entries, ["preview b", "restore"])
    }

    private static func font(_ slug: String) -> ResolvedFont {
        ResolvedFont(
            name: slug, slug: slug, editorFamily: slug, terminalFamily: slug, families: [slug], summary: ""
        )
    }
}

private actor FontLog {
    private(set) var entries: [String] = []

    func add(_ entry: String) {
        entries.append(entry)
    }
}

private struct RecordingFontTarget: FontTarget {
    let id = ThemeTargetID.rex
    let displayName = "Rex"
    let log: FontLog

    var supportsPreview: Bool {
        true
    }

    func apply(_ request: FontApplyRequest) async -> ThemeTargetOutcome {
        await log.add("\(request.isPreview ? "preview" : "apply") \(request.font.slug)")
        return .applied()
    }

    func snapshot(config _: ThemeConfig) async -> ThemeRestore? {
        { [log] in await log.add("restore") }
    }
}
