import SwiftUI

/// A Rex row's preview: where a pane is and what it's doing, with the end of its
/// output and the ports it listens on (fetched once the preview shows); a session's
/// tabs and their panes; a host's endpoints.
struct RexPreviewView: View {
    let action: RexAction
    let item: RexItem

    @State private var output: String?
    @State private var ports: [Int] = []

    /// Lines of output shown, from the end.
    static let outputLines = 18

    var body: some View {
        PreviewLayout(moduleName: "rex") {
            PreviewHeader(title: action.title, subtitle: action.subtitle) {
                hero
            }
            details
        }
        .task(id: livePaneID) {
            guard let paneID = livePaneID else { return }
            async let text = try? RexManager.capture(paneID: paneID)
            async let listening = try? RexManager.cli().ports(pane: paneID)
            output = await text.map { Self.tail($0, lines: Self.outputLines) }
            ports = await listening ?? []
        }
    }

    /// The pane whose output the preview shows: the row's pane, or a session's only one.
    private var livePaneID: String? {
        switch item {
        case let .pane(pane, _, _): pane.id
        case let .session(session): session.panes.count == 1 ? session.panes.first?.id : nil
        case .remoteSession, .host: nil
        }
    }

    private var hero: some View {
        Group {
            if let path = action.appIconPath {
                Image(nsImage: NSWorkspace.shared.icon(forFile: path))
                    .resizable()
                    .aspectRatio(contentMode: .fit)
            } else {
                Image(systemName: action.iconName ?? "terminal")
                    .font(.system(size: 56))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 72, height: 72)
    }

    @ViewBuilder
    private var details: some View {
        switch item {
        case let .pane(pane, tab, session):
            VStack(alignment: .leading, spacing: 8) {
                PreviewMetadataRow(icon: "rectangle.stack", label: "Session", value: session.label)
                PreviewMetadataRow(icon: "macwindow", label: "Tab", value: tab.displayName)
                paneRows(pane)
            }
            outputView
        case let .session(session):
            VStack(alignment: .leading, spacing: 8) {
                if session.panes.count == 1, let pane = session.panes.first {
                    paneRows(pane)
                } else {
                    ForEach(session.tabs, id: \.id) { tab in
                        PreviewMetadataRow(
                            icon: tab.id == session.activeTabID ? "macwindow.badge.plus" : "macwindow",
                            label: tab.displayName,
                            value: tab.panes.map(\.displayTitle).joined(separator: ", ")
                        )
                    }
                }
                if let status = session.status {
                    statusRow(status)
                }
            }
            outputView
        case let .remoteSession(session):
            PreviewMetadataRow(icon: "network", label: "Host", value: session.hostName)
        case let .host(host):
            VStack(alignment: .leading, spacing: 8) {
                ForEach(host.endpoints, id: \.self) { endpoint in
                    PreviewMetadataRow(icon: "network", label: "Endpoint", value: endpoint)
                }
            }
        }
    }

    @ViewBuilder
    private func paneRows(_ pane: RexPane) -> some View {
        if let directory = pane.directory {
            PreviewMetadataRow(icon: "folder", label: "Directory", value: abbreviatePath(directory))
        }
        if let process = pane.process {
            PreviewMetadataRow(icon: "gearshape", label: "Process", value: process)
        }
        if let status = pane.status {
            statusRow(status)
        }
        if !ports.isEmpty {
            PreviewMetadataRow(
                icon: "network", label: "Listening", value: ports.map { ":\($0)" }.joined(separator: " ")
            )
        }
    }

    private func statusRow(_ status: RexStatus) -> some View {
        let value = [status.app, status.summary, status.message].compactMap(\.self).joined(separator: " · ")
        return PreviewMetadataRow(
            icon: Self.statusIcon(status.state),
            label: "Status",
            value: value,
            valueColor: Self.statusColor(status.state)
        )
    }

    @ViewBuilder
    private var outputView: some View {
        if let output, !output.isEmpty {
            Text(output)
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(Self.outputLines)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
        }
    }

    /// The last `lines` lines, without the blank ones a prompt leaves at the end.
    static func tail(_ text: String, lines: Int) -> String {
        var all = text.split(separator: "\n", omittingEmptySubsequences: false)
        while let last = all.last, last.allSatisfy(\.isWhitespace) {
            all.removeLast()
        }
        return all.suffix(lines).joined(separator: "\n")
    }

    static func statusIcon(_ state: RexStatus.State) -> String {
        switch state {
        case .blocked: "hand.raised.fill"
        case .error: "exclamationmark.triangle.fill"
        case .working: "arrow.triangle.2.circlepath"
        case .done: "checkmark.circle.fill"
        case .idle: "circle"
        }
    }

    static func statusColor(_ state: RexStatus.State) -> Color {
        switch state {
        case .blocked: .orange
        case .error: .red
        case .done: .green
        case .working, .idle: .secondary
        }
    }
}
