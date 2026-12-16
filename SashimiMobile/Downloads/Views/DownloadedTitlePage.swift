import SwiftUI

/// "Go to show" from Downloads. A show from a server that isn't the active one
/// needs that server's client, so it opens in its scope; offline, the title
/// page lists what is on the device.
struct DownloadedTitlePage: View {
    let item: BaseItemDto
    let serverID: String?

    /// The saved server whose scope the page needs, or nil for none.
    @MainActor
    static func scopedServer(for serverID: String?, isOnline: Bool, session: SessionManager) -> ServerConfig? {
        guard isOnline, let serverID, serverID != session.activeServerId else { return nil }
        return session.servers.first { $0.id == serverID }
    }

    var body: some View {
        if let server = Self.scopedServer(for: serverID, isOnline: NetworkMonitor.shared.isOnline, session: .shared) {
            ServerScopedMediaDetailView(source: ServerMediaResult(
                item: item, serverID: server.id, serverName: server.displayName, serverURL: server.url
            ))
        } else {
            AdaptiveDetailView(item: item, serverID: serverID)
        }
    }
}
