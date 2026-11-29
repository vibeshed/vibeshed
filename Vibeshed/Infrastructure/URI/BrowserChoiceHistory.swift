import Foundation

/// The browser, and Chromium profile, last picked in the browser chooser for each URL
/// origin, so the next link from that origin offers it first. Kept in
/// `~/.config/vibeshed/browser-choices.json`.
@MainActor
final class BrowserChoiceHistory {
    struct Choice: Codable, Equatable, Sendable {
        let bundleID: String
        /// The Chromium profile's directory ("Profile 2"); nil for a browser without one.
        let profileDirectory: String?
        let date: Date
    }

    /// Keyed by `origin(of:)`.
    private(set) var choices: [String: Choice] = [:]

    private let storageURL: URL
    /// Origins kept; picking for one more drops the one picked for longest ago.
    private let capacity: Int

    init(storageURL: URL? = nil, capacity: Int = 500) {
        let home = FileManager.default.homeDirectoryForCurrentUser
        self.storageURL = storageURL ?? home.appendingPathComponent(".config/vibeshed/browser-choices.json")
        self.capacity = capacity
        load()
    }

    func lastChoice(for url: URL) -> Choice? {
        Self.origin(of: url).flatMap { choices[$0] }
    }

    func record(url: URL, bundleID: String, profileDirectory: String?, at now: Date = Date()) {
        guard let origin = Self.origin(of: url) else { return }
        choices[origin] = Choice(bundleID: bundleID, profileDirectory: profileDirectory, date: now)
        if choices.count > capacity {
            let oldest = choices.sorted { $0.value.date > $1.value.date }.dropFirst(capacity).map(\.key)
            for origin in oldest {
                choices[origin] = nil
            }
        }
        save()
    }

    /// The URL's web origin: `scheme://host`, plus `:port` when it isn't the scheme's
    /// default, lowercased. Path, query and credentials don't count. nil without a host.
    nonisolated static func origin(of url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(),
              let host = url.host?.lowercased(), !host.isEmpty
        else { return nil }
        let defaultPorts = ["http": 80, "https": 443]
        if let port = url.port, port != defaultPorts[scheme] {
            return "\(scheme)://\(host):\(port)"
        }
        return "\(scheme)://\(host)"
    }

    // MARK: - Persistence

    private func load() {
        guard FileManager.default.fileExists(atPath: storageURL.path) else { return }
        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            choices = try decoder.decode(StoredChoices.self, from: Data(contentsOf: storageURL)).origins
        } catch {
            Log.uri.error("Failed to load browser choices: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Written on every pick: they come one per chooser, at the user's pace.
    private func save() {
        do {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            // Origins are keys, and https:\/\/ is hard to read.
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            try FileManager.default.createDirectory(
                at: storageURL.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try encoder.encode(StoredChoices(origins: choices)).write(to: storageURL, options: .atomic)
        } catch {
            Log.uri.error("Failed to save browser choices: \(error.localizedDescription, privacy: .public)")
        }
    }
}

// MARK: - Storage format

private struct StoredChoices: Codable {
    let origins: [String: BrowserChoiceHistory.Choice]
}
