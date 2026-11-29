import Foundation

/// Builds the browser-chooser rows for a URL: one per installed browser, or one per
/// profile for a Chromium browser that has several. The browser and profile last picked
/// for the URL's origin sorts first, then the default browser, then the rest by name.
@MainActor
struct BrowserChooserBuilder {
    let url: URL
    let defaultBundleID: String?
    let choices: BrowserChoiceHistory

    /// One chooser row: a browser, opened with `profile` when it has one.
    struct Row {
        let browser: BrowserEntry
        let profile: ChromiumProfile?
        let keywords: [String]
    }

    func actions() -> [any Action] {
        let installed = BrowserRegistry.all
            .filter { BrowserRegistry.isInstalled($0.bundleID) }
            .map { browser in
                let profiles = browser.isChromium
                    ? ChromiumProfileDiscovery.discoverProfiles(bundleID: browser.bundleID)
                    : []
                return (browser, profiles)
            }
        let lastChoice = choices.lastChoice(for: url)
        let rows = Self.rows(for: installed, defaultBundleID: defaultBundleID, lastChoice: lastChoice)
        return rows.enumerated().map { index, row in
            action(for: row, index: index, isLastChoice: index == 0 && lastChoice?.bundleID == row.browser.bundleID)
        }
    }

    /// The rows in chooser order. The last choice is matched by browser and profile; if
    /// that profile is gone, the browser's first row stands in for it.
    nonisolated static func rows(
        for browsers: [(BrowserEntry, [ChromiumProfile])],
        defaultBundleID: String?,
        lastChoice: BrowserChoiceHistory.Choice?
    ) -> [Row] {
        let sorted = browsers.sorted { lhs, rhs in
            let lhsDefault = lhs.0.bundleID == defaultBundleID
            let rhsDefault = rhs.0.bundleID == defaultBundleID
            if lhsDefault != rhsDefault { return lhsDefault }
            return lhs.0.name < rhs.0.name
        }

        var rows: [Row] = []
        for (browser, profiles) in sorted {
            if profiles.count > 1 {
                for profile in profiles {
                    let keywords = [browser.name.lowercased(), profile.displayName.lowercased()]
                    rows.append(Row(browser: browser, profile: profile, keywords: keywords))
                }
            } else {
                rows.append(Row(browser: browser, profile: profiles.first, keywords: [browser.name.lowercased()]))
            }
        }

        guard let lastChoice else { return rows }
        let sameBrowser = { (row: Row) in row.browser.bundleID == lastChoice.bundleID }
        let picked = rows.firstIndex { sameBrowser($0) && $0.profile?.directoryName == lastChoice.profileDirectory }
            ?? rows.firstIndex(where: sameBrowser)
        if let picked {
            rows.insert(rows.remove(at: picked), at: 0)
        }
        return rows
    }

    private func action(for row: Row, index: Int, isLastChoice: Bool) -> URLChooserAction {
        let base = if isLastChoice {
            1.0
        } else if row.browser.bundleID == defaultBundleID {
            0.95
        } else {
            0.8
        }
        let url = url
        let bundleID = row.browser.bundleID
        let dir = row.profile?.directoryName
        let choices = choices
        return URLChooserAction(
            id: ActionID(module: "url", name: "open.\(index)"),
            title: row.profile.map { "\(row.browser.name) — \($0.displayName)" } ?? row.browser.name,
            subtitle: url.absoluteString,
            iconName: "globe",
            relevanceScore: base - Double(index) * 0.001,
            keywords: row.keywords,
            browserBundleID: bundleID,
            profileDirectory: dir
        ) { _ in
            try BrowserRegistry.open(url: url, browser: bundleID, profile: dir)
            await choices.record(url: url, bundleID: bundleID, profileDirectory: dir)
            return .dismiss
        }
    }
}
