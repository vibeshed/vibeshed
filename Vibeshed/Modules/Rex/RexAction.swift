import SwiftUI

/// What a Rex row stands for, for its preview.
enum RexItem: Sendable {
    case session(RexSession)
    /// A pane, with the tab and session it's in.
    case pane(RexPane, tab: RexTab, session: RexSession)
    case remoteSession(RexRemoteSession)
    case host(RexHost)
}

struct RexAction: Action {
    let id: ActionID
    let title: String
    let subtitle: String
    let iconName: String?
    let appIconPath: String?
    let relevanceScore: Double
    let keywords: [String]
    let parameters: [ActionParameter]
    let isAwaitingUser: Bool
    let item: RexItem?

    private let runner: @Sendable (ParameterValues) async throws -> ActionResult

    init(
        id: ActionID,
        title: String,
        subtitle: String,
        iconName: String?,
        appIconPath: String?,
        relevanceScore: Double,
        keywords: [String] = [],
        parameters: [ActionParameter] = [],
        isAwaitingUser: Bool = false,
        item: RexItem? = nil,
        runner: @escaping @Sendable (ParameterValues) async throws -> ActionResult
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.iconName = iconName
        self.appIconPath = appIconPath
        self.relevanceScore = relevanceScore
        self.keywords = keywords
        self.parameters = parameters
        self.isAwaitingUser = isAwaitingUser
        self.item = item
        self.runner = runner
    }

    func run(with values: ParameterValues) async throws -> ActionResult {
        try await runner(values)
    }

    @MainActor
    func makePreviewView() -> AnyView? {
        guard let item else { return nil }
        return AnyView(RexPreviewView(action: self, item: item))
    }
}
