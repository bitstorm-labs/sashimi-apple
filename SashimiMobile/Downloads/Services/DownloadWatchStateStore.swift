import Foundation
import os

private let logger = Logger(subsystem: "com.mondominator.sashimi", category: "DownloadWatchState")

/// The server's watched/progress state and community rating for downloaded
/// items, fetched in one batch per server and cached in UserDefaults so the
/// Downloads screen keeps its marks offline. Kept out of the SwiftData download model on purpose:
/// it is a disposable cache, and the store needs no schema change.
@MainActor
final class DownloadWatchStateStore: ObservableObject {
    static let shared = DownloadWatchStateStore()

    /// Item reference handed in by the view: plain values, not the model.
    struct ItemRef: Hashable {
        let recordID: String
        let itemID: String
        let serverID: String?
    }

    /// What a server said about one user's downloads.
    private struct Answer {
        let serverID: String
        let userID: String?
        let states: [String: ServerWatchState]
    }

    private static let defaultsKey = "downloadWatchStateCache"
    /// Jellyfin accepts long `Ids` lists, but URLs have practical limits.
    private static let batchSize = 80

    @Published private(set) var serverStates: [String: ServerWatchState]
    private var isRefreshing = false
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.defaultsKey),
           let decoded = try? JSONDecoder().decode([String: ServerWatchState].self, from: data) {
            serverStates = decoded
        } else {
            serverStates = [:]
        }
    }

    /// Pushes offline progress first (so the server answer includes it), then
    /// fetches the current UserData for every downloaded item. Failures leave
    /// the cached state in place.
    func refresh(_ items: [ItemRef]) async {
        guard !isRefreshing, !items.isEmpty else { return }
        isRefreshing = true
        defer { isRefreshing = false }

        await DownloadManager.shared.syncPendingProgress()

        let activeServerID = SessionManager.shared.activeServerId
        let byServer = Dictionary(grouping: items) { $0.serverID ?? activeServerID ?? "" }
        var answers: [Answer] = []
        for (serverID, refs) in byServer where !serverID.isEmpty {
            guard let client = SessionManager.shared.makeMediaClient(for: serverID) else { continue }
            let userID = SessionManager.shared.servers.first { $0.id == serverID }?.userId
            var states: [String: ServerWatchState] = [:]
            for start in stride(from: 0, to: refs.count, by: Self.batchSize) {
                let batch = Array(refs[start..<min(start + Self.batchSize, refs.count)])
                do {
                    let fetched = try await Self.items(batch.map(\.itemID), from: client)
                    let byID = Dictionary(fetched.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                    for ref in batch {
                        if let item = byID[ref.itemID], let data = item.userData {
                            states[ref.recordID] = ServerWatchState(
                                userData: data,
                                communityRating: item.communityRating
                            )
                        }
                    }
                } catch {
                    logger.info("Watch state refresh failed: \(error.localizedDescription, privacy: .public)")
                }
            }
            answers.append(Answer(serverID: serverID, userID: userID, states: states))
        }

        // From here nothing suspends. A server signed in as someone else
        // meanwhile: the answer is about the previous user.
        var updated = serverStates
        for answer in answers where SessionManager.shared.isSignedIn(as: answer.userID, toServer: answer.serverID) {
            updated.merge(answer.states) { $1 }
        }

        // Drop entries for downloads that no longer exist.
        let live = Set(items.map(\.recordID))
        updated = updated.filter { live.contains($0.key) }
        guard updated != serverStates else { return }
        serverStates = updated
        persist()
    }

    private static func items(_ ids: [String], from client: any MediaServerClient) async throws -> [BaseItemDto] {
        switch client {
        case let jellyfin as JellyfinClient: try await jellyfin.getItemsWithUserData(itemIds: ids)
        case let plex as PlexClient: try await plex.items(ids)
        default: []
        }
    }

    /// The server is signed in as someone else: these marks are not theirs.
    /// `isActive`: downloads without a server are the active one's.
    func forget(serverID: String, isActive: Bool) {
        let namespaces = isActive ? [serverID, DownloadRecordKey.legacyNamespace] : [serverID]
        serverStates = serverStates.filter { key, _ in !namespaces.contains { key.hasPrefix("\($0):") } }
        persist()
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(serverStates) else { return }
        defaults.set(data, forKey: Self.defaultsKey)
    }
}
