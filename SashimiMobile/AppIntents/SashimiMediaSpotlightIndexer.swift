import AppIntents
import CoreSpotlight
import Foundation
import os

/// Reads the indexed entity a Spotlight tap refers to (#411).
enum SashimiSpotlightActivity {
    static func entityID(from userInfo: [AnyHashable: Any]?) -> SashimiMediaEntity.ID? {
        guard let raw = userInfo?[CSSearchableItemActivityIdentifier] as? String,
              SashimiMediaEntityIdentifier(rawValue: raw) != nil else {
            return nil
        }
        return raw
    }
}

/// One saved server's part of a Spotlight refresh.
struct SashimiSpotlightServerFetch: Sendable {
    let entities: [SashimiMediaEntity]
    let succeeded: Bool
}

/// What a Spotlight refresh does with the index (#411).
///
/// - Signed out: nothing stays searchable. Sign-out removes the active server,
///   and that server change used to re-index every other saved server.
/// - A server that didn't answer keeps its previous entries: one network blip
///   used to delete them all and leave Spotlight empty.
enum SashimiSpotlightRefreshPlan: Equatable, Sendable {
    /// Delete every indexed entity.
    case clear
    /// Change nothing: no server answered.
    case keep
    /// Delete everything, then index these (every server answered).
    case replace([SashimiMediaEntity])
    /// Index these on top of what is there (some servers didn't answer).
    case upsert([SashimiMediaEntity])

    static func make(isAuthenticated: Bool, fetches: [SashimiSpotlightServerFetch]) -> Self {
        guard isAuthenticated, !fetches.isEmpty else { return .clear }
        let answered = fetches.filter(\.succeeded)
        guard !answered.isEmpty else { return .keep }
        var seenIDs = Set<String>()
        let entities = answered.flatMap(\.entities).filter { seenIDs.insert($0.id).inserted }
        return answered.count == fetches.count ? .replace(entities) : .upsert(entities)
    }
}

/// Keeps a bounded set of server-scoped media entities available to Spotlight
/// and Apple Intelligence. The live search intent still searches every saved
/// server; this index supplies title context for discovery and entity
/// resolution when Siri starts from a natural-language request.
@available(iOS 18.0, *)
@MainActor
final class SashimiMediaSpotlightIndexer {
    static let shared = SashimiMediaSpotlightIndexer()

    private static let indexName = "com.mondominator.sashimi.media"
    private static let latestLimit = 100
    private static let resumeLimit = 50
    private static let logger = Logger(
        subsystem: "com.mondominator.sashimi",
        category: "MediaSpotlight"
    )

    private var refreshTask: Task<Void, Never>?

    private init() {}

    func refresh() {
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            await self?.refreshIndex()
        }
    }

    /// Performs an index refresh synchronously for IndexedEntityQuery recovery.
    func reindexNow() async {
        refreshTask?.cancel()
        await refreshIndex()
    }

    /// Returns the bounded set of server-backed entities that are useful when
    /// Siri or Shortcuts first presents a title parameter. This intentionally
    /// mirrors the Spotlight snapshot: recent titles plus Continue Watching.
    func fetchSuggestedEntities() async -> [SashimiMediaEntity] {
        guard SessionManager.shared.isAuthenticated else { return [] }
        let connections = savedConnections()
        guard !connections.isEmpty else { return [] }

        var seenIDs = Set<String>()
        return await fetchServers(connections)
            .flatMap(\.entities)
            .filter { seenIDs.insert($0.id).inserted }
    }

    func clear() {
        refreshTask?.cancel()
        refreshTask = Task {
            let index = CSSearchableIndex(name: Self.indexName)
            try? await index.deleteAppEntities(ofType: SashimiMediaEntity.self)
        }
    }

    private func refreshIndex() async {
        guard CSSearchableIndex.isIndexingAvailable() else { return }
        // A refresh can run before launch restore finished, or from a background
        // re-index request: "not signed in yet" must not read as "signed out".
        // The launch restore, not the intent one: this runs from scenePhase
        // .active too, before the root view claims the session, and reads every
        // saved server anyway, so it must not move the app onto the default
        // server (#958).
        await SessionManager.shared.restoreSession()
        guard !Task.isCancelled else { return }

        let isAuthenticated = SessionManager.shared.isAuthenticated
        let connections = isAuthenticated ? savedConnections() : []
        let fetches = connections.isEmpty ? [] : await fetchServers(connections)
        guard !Task.isCancelled else { return }

        let index = CSSearchableIndex(name: Self.indexName)
        do {
            switch SashimiSpotlightRefreshPlan.make(isAuthenticated: isAuthenticated, fetches: fetches) {
            case .clear:
                try await index.deleteAppEntities(ofType: SashimiMediaEntity.self)
            case .keep:
                return
            case .replace(let entities):
                // Replacing the bounded snapshot removes titles deleted from a
                // server while keeping stale entries from being offered to Siri.
                try await index.deleteAppEntities(ofType: SashimiMediaEntity.self)
                guard !entities.isEmpty else { return }
                try await index.indexAppEntities(entities, priority: 1)
            case .upsert(let entities):
                guard !entities.isEmpty else { return }
                try await index.indexAppEntities(entities, priority: 1)
            }
        } catch is CancellationError {
            return
        } catch {
            Self.logger.error("Could not refresh the media search index: \(error.localizedDescription, privacy: .private)")
        }
    }

    /// Jellyfin requests: a Plex server's address and token stay out.
    nonisolated static func indexed(_ servers: [ServerConfig]) -> [ServerConfig] {
        servers.filter { $0.kind == .jellyfin }
    }

    private func savedConnections() -> [ServerConnection] {
        Self.indexed(SessionManager.shared.servers).compactMap { server in
            guard let accessToken = SessionManager.shared.token(
                for: server,
                allowLegacyFallback: true
            ) else {
                return nil
            }
            return ServerConnection(
                id: server.id,
                name: server.displayName,
                url: server.url,
                accessToken: accessToken,
                userID: server.userId
            )
        }
    }

    /// One fetch per saved server, in saved-server order.
    private func fetchServers(_ connections: [ServerConnection]) async -> [SashimiSpotlightServerFetch] {
        await withTaskGroup(
            of: (Int, SashimiSpotlightServerFetch).self,
            returning: [SashimiSpotlightServerFetch].self
        ) { group in
            for (position, connection) in connections.enumerated() {
                group.addTask {
                    (position, await Self.fetchServer(connection))
                }
            }

            var fetches: [(Int, SashimiSpotlightServerFetch)] = []
            for await fetch in group {
                fetches.append(fetch)
            }
            return fetches.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }

    private static func fetchServer(_ connection: ServerConnection) async -> SashimiSpotlightServerFetch {
        let client = JellyfinClient()
        await client.configure(
            serverURL: connection.url,
            accessToken: connection.accessToken,
            userId: connection.userID
        )

        async let latestItems = client.getLatestMedia(
            limit: latestLimit,
            includeWatched: true,
            groupItems: true
        )
        async let resumeItems = client.getResumeItems(limit: resumeLimit)

        do {
            let latest = try await latestItems
            let resume = try await resumeItems
            let items = latest + resume
            return SashimiSpotlightServerFetch(
                entities: items.map {
                    SashimiMediaEntity(item: $0, serverID: connection.id, serverName: connection.name)
                },
                succeeded: true
            )
        } catch {
            return SashimiSpotlightServerFetch(entities: [], succeeded: false)
        }
    }

    private struct ServerConnection: Sendable {
        let id: String
        let name: String
        let url: URL
        let accessToken: String
        let userID: String
    }
}
