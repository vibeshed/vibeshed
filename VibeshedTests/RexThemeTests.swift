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
}
