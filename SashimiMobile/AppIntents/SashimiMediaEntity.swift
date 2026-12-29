import AppIntents
import CoreSpotlight
import CoreTransferable
import Foundation
import Nuke
import UniformTypeIdentifiers

/// The server-aware media record shared by Sashimi App Intents.
///
/// This is intentionally an iOS-side projection of the shared Jellyfin model:
/// App Intents can resolve it without exposing the networking model itself to
/// Siri or Shortcuts.
struct SashimiMediaEntity: AppEntity, Codable, Transferable, Hashable, Sendable {
    static var typeDisplayRepresentation: TypeDisplayRepresentation {
        "Sashimi media"
    }

    static var defaultQuery = SashimiMediaEntityQuery()

    static var placeholder: SashimiMediaEntity {
        SashimiMediaEntity(
            id: "0:placeholder",
            title: "",
            serverID: "",
            serverName: "",
            itemID: "",
            mediaType: nil,
            year: nil
        )
    }

    init(
        id: String,
        title: String,
        serverID: String,
        serverName: String,
        itemID: String,
        mediaType: String?,
        year: Int?
    ) {
        self.id = id
        self._title = EntityProperty<String>(title: "Title")
        self.serverID = serverID
        self._serverName = EntityProperty<String>(title: "Server")
        self.itemID = itemID
        self.mediaType = mediaType
        self.year = year
        self.title = title
        self.serverName = serverName
    }

    let id: String
    @Property(title: "Title")
    var title: String
    let serverID: String
    @Property(title: "Server")
    var serverName: String
    let itemID: String
    let mediaType: String?
    let year: Int?

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .json)
    }

    init(item: BaseItemDto, serverID: String, serverName: String) {
        let identifier = SashimiMediaEntityIdentifier(serverID: serverID, itemID: item.id)
        self.id = identifier.rawValue
        self._title = EntityProperty<String>(title: "Title")
        self.serverID = serverID
        self._serverName = EntityProperty<String>(title: "Server")
        self.itemID = item.id
        self.mediaType = item.type?.rawValue
        self.year = item.displayYear
        self.title = item.name
        self.serverName = serverName
    }

    init(result: ServerMediaResult) {
        self.init(item: result.item, serverID: result.serverID, serverName: result.serverName)
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case title
        case serverID
        case serverName
        case itemID
        case mediaType
        case year
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try values.decode(String.self, forKey: .id),
            title: try values.decode(String.self, forKey: .title),
            serverID: try values.decode(String.self, forKey: .serverID),
            serverName: try values.decode(String.self, forKey: .serverName),
            itemID: try values.decode(String.self, forKey: .itemID),
            mediaType: try values.decodeIfPresent(String.self, forKey: .mediaType),
            year: try values.decodeIfPresent(Int.self, forKey: .year)
        )
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id)
        try values.encode(title, forKey: .title)
        try values.encode(serverID, forKey: .serverID)
        try values.encode(serverName, forKey: .serverName)
        try values.encode(itemID, forKey: .itemID)
        try values.encodeIfPresent(mediaType, forKey: .mediaType)
        try values.encodeIfPresent(year, forKey: .year)
    }

    var displayRepresentation: DisplayRepresentation {
        var details: [String] = []
        if let mediaType {
            details.append(ItemType(rawValue: mediaType)?.displayName ?? mediaType)
        }
        if let year {
            details.append(String(year))
        }
        if !serverName.isEmpty {
            details.append(serverName)
        }

        let subtitle: LocalizedStringResource? = details.isEmpty
            ? nil
            : "\(details.joined(separator: " · "))"

        if #available(iOS 27.0, *) {
            let serverID = self.serverID
            let itemID = self.itemID
            return DisplayRepresentation(
                title: "\(title)",
                subtitle: subtitle,
                image: {
                    await Self.posterImage(serverID: serverID, itemID: itemID)
                }
            )
        }

        return DisplayRepresentation(
            title: "\(title)",
            subtitle: subtitle,
            image: DisplayRepresentation.Image(systemName: "play.rectangle")
        )
    }

    static func == (lhs: SashimiMediaEntity, rhs: SashimiMediaEntity) -> Bool {
        lhs.id == rhs.id
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }

    /// A cancelled poster load yields no image rather than the fallback.
    /// Nuke 13 reports cancellation as `ImagePipeline.Error.cancelled`, not
    /// `CancellationError`, so both count.
    static func isCancellation(_ error: Error) -> Bool {
        if case ImagePipeline.Error.cancelled = error { return true }
        return error is CancellationError
    }

    @available(iOS 27.0, *)
    private static func posterImage(
        serverID: String,
        itemID: String
    ) async -> DisplayRepresentation.Image? {
        let fallback = DisplayRepresentation.Image(systemName: "play.rectangle")
        await SessionManager.shared.restoreSessionForIntent()
        let serverURL = await MainActor.run {
            SessionManager.shared.servers.first(where: { $0.id == serverID && $0.kind == .jellyfin })?.url
        }
        guard !serverID.isEmpty,
              !itemID.isEmpty,
              let serverURL,
              let imageURL = posterURL(itemID: itemID, serverURL: serverURL) else {
            return fallback
        }

        do {
            // Use the app's authenticated image pipeline. Passing the token in
            // a URL would expose private Jellyfin credentials to Spotlight or
            // Siri, and URLSession.shared would bypass self-signed certificate
            // allowances already honored by normal Sashimi artwork.
            let request = SashimiImagePipeline.request(url: imageURL, serverID: serverID)
            let (data, _) = try await SashimiImagePipeline.shared.data(for: request)
            guard !data.isEmpty else { return fallback }
            return DisplayRepresentation.Image(data: data, displayStyle: .default)
        } catch {
            return isCancellation(error) ? nil : fallback
        }
    }

    /// The poster Siri and Spotlight show. It carries no credential: the
    /// token travels in the image pipeline's request header (#411).
    static func posterURL(itemID: String, serverURL: URL) -> URL? {
        let imageURL = serverURL
            .appendingPathComponent("Items")
            .appendingPathComponent(itemID)
            .appendingPathComponent("Images")
            .appendingPathComponent("Primary")
        guard var components = URLComponents(
            url: imageURL,
            resolvingAgainstBaseURL: false
        ) else {
            return nil
        }
        components.queryItems = [
            URLQueryItem(name: "maxWidth", value: "400"),
            URLQueryItem(name: "quality", value: "90")
        ]
        return components.url
    }
}

@available(iOS 18.0, *)
extension SashimiMediaEntity: IndexedEntity {}

enum SashimiMediaEntityQueryError: LocalizedError, Equatable, Sendable {
    case invalidIdentifier
    case unavailableServer
    case authenticationRequired
    case itemUnavailable
    /// The server answered that the item no longer exists (404): unlike
    /// `itemUnavailable`, which also covers an unreachable server.
    case itemDeleted

    var errorDescription: String? {
        switch self {
        case .invalidIdentifier:
            return String(localized: "That Sashimi title reference is invalid.")
        case .unavailableServer:
            if SavedServers.areOnlyPlex() { return SavedServers.plexNotSupportedHere }
            return String(localized: "The Sashimi server for that title is no longer available.")
        case .authenticationRequired:
            return String(localized: "Sign in to Sashimi to use that title.")
        case .itemUnavailable, .itemDeleted:
            return String(localized: "That Sashimi title is no longer available.")
        }
    }
}

struct SashimiMediaEntityQuery: EntityStringQuery {
    let entityResolver: @Sendable (SashimiMediaEntityIdentifier) async throws -> SashimiMediaEntity?

    init() {
        entityResolver = { identifier in
            try await Self.resolveEntity(for: identifier)
        }
    }

    init(
        entityResolver: @escaping @Sendable (SashimiMediaEntityIdentifier) async throws -> SashimiMediaEntity?
    ) {
        self.entityResolver = entityResolver
    }

    func entities(for identifiers: [SashimiMediaEntity.ID]) async throws -> [SashimiMediaEntity] {
        await SessionManager.shared.restoreSessionForIntent()

        let parsedIdentifiers = try identifiers.map { rawIdentifier in
            guard let identifier = SashimiMediaEntityIdentifier(rawValue: rawIdentifier) else {
                throw SashimiMediaEntityQueryError.invalidIdentifier
            }
            return identifier
        }

        // Each identifier stands alone: a deleted item, an unreachable
        // server or one server missing its token must not discard the
        // entities that resolve on the other servers (#997).
        var entities: [SashimiMediaEntity] = []
        var signInError: SashimiMediaEntityQueryError?
        for identifier in parsedIdentifiers {
            try Task.checkCancellation()
            do {
                if let entity = try await entityResolver(identifier) {
                    entities.append(entity)
                }
            } catch SashimiMediaEntityQueryError.authenticationRequired {
                signInError = .authenticationRequired
            } catch is SashimiMediaEntityQueryError {
            }
            try Task.checkCancellation()
        }
        // Nothing resolved and a server needs a sign-in: say so, rather than
        // the "not found" an empty answer reads as.
        if entities.isEmpty, let signInError {
            throw signInError
        }
        return entities
    }

    func suggestedEntities() async throws -> [SashimiMediaEntity] {
        await SessionManager.shared.restoreSessionForIntent()
        guard #available(iOS 18.0, *) else { return [] }
        return Array(
            (await SashimiMediaSpotlightIndexer.shared.fetchSuggestedEntities())
                .prefix(24)
        )
    }

    func entities(matching string: String) async throws -> [SashimiMediaEntity] {
        guard !SashimiMediaSearchQuery.normalizedTerm(string).isEmpty else { return [] }

        let session = await SashimiIntentSession.current()
        let spoken = await SashimiSpokenRequest.read(string, in: session)
        guard !spoken.asksForAnEpisode else { return [] }
        let query = spoken.query

        // A season is not returned by the normal title search endpoint. Resolve
        // an explicit season phrase through the playback resolver so OpenIntent
        // can still turn “Season 2 of Ghosts” into the season's server-scoped
        // entity before the detail route is presented.
        let playbackRequest = spoken.playback
        if playbackRequest.hasExplicitPlaybackDirective,
           case .season = playbackRequest.selection {
            let resolution = await SashimiMediaPlaybackResolver.resolve(request: playbackRequest)
            guard !resolution.matches.isEmpty else {
                if resolution.queriedServerCount == 0
                    || resolution.failedServerCount == resolution.queriedServerCount {
                    throw SashimiMediaEntityQueryError.unavailableServer
                }
                return []
            }
            return resolution.matches
        }

        let search = await session.search(query: query)
        if let named = spoken.playback.namedByWholePhrase(search.results) {
            return named.map(SashimiMediaEntity.init(result:))
        }
        if !search.results.isEmpty {
            return search.results.map(SashimiMediaEntity.init(result:))
        }

        // Siri's system search can reduce “season 2 of Ghosts” to “Ghosts 2”
        // before the AppEntity query receives it. Only reinterpret that shape
        // after a normal title search is empty, so a real title such as
        // “Apollo 13” keeps its ordinary search behavior.
        let shorthandRequest = SashimiPlaybackRequest(
            rawTerm: query,
            allowSeasonShorthand: true
        )
        if shorthandRequest.isSeasonShorthand {
            let resolution = await SashimiMediaPlaybackResolver.resolve(request: shorthandRequest)
            if !resolution.matches.isEmpty {
                return resolution.matches
            }
        }

        guard !search.hasServerFailures else {
            throw SashimiMediaEntityQueryError.unavailableServer
        }
        return []
    }

    private static func resolveEntity(for identifier: SashimiMediaEntityIdentifier) async throws -> SashimiMediaEntity? {
        let connection: SashimiMediaServerConnection
        switch await serverConnection(for: identifier.serverID) {
        case .unavailable:
            return nil
        case .authenticationRequired:
            throw SashimiMediaEntityQueryError.authenticationRequired
        case .connected(let value):
            connection = value
        }

        let client = ScopedJellyfinClients.client(
            serverID: connection.id, url: connection.url, token: connection.accessToken, userId: connection.userID,
            deviceId: connection.deviceID)

        do {
            let item = try await client.getItem(itemId: identifier.itemID)
            return SashimiMediaEntity(
                item: item,
                serverID: connection.id,
                serverName: connection.name
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch JellyfinError.httpError(statusCode: 404) {
            throw SashimiMediaEntityQueryError.itemDeleted
        } catch {
            throw SashimiMediaEntityQueryError.itemUnavailable
        }
    }

    private static func serverConnection(for serverID: String) async -> SashimiMediaServerConnectionResult {
        let session = await SashimiIntentSession.current()
        guard let server = session.jellyfinServers.first(where: { $0.id == serverID }) else {
            return .unavailable
        }
        guard let accessToken = session.token(for: server) else {
            return .authenticationRequired
        }
        return .connected(
            SashimiMediaServerConnection(
                id: server.id,
                name: server.displayName,
                url: server.url,
                accessToken: accessToken,
                userID: server.userId,
                deviceID: server.sentDeviceId
            )
        )
    }
}

/// Removes conversational wrappers that Siri may include in a
/// `StringSearchCriteria`. Apple documents that the criteria contains the
/// full term spoken by the person, so the app must not assume that only the
/// title is passed to a `ShowInAppSearchResultsIntent`.
enum SashimiMediaSearchQuery {
    static func isExplicitOpenRequest(_ rawValue: String) -> Bool {
        if let phrase = localPhrase(rawValue), phrase.isRead {
            return phrase.reading.opens && !phrase.isLatestAdditions
        }

        let value = SashimiPhrasePattern.collapseWhitespace(rawValue)
        guard Patterns.openCommand.matches(value) else {
            return false
        }

        // These phrases belong to the latest-additions discovery action, not
        // to the single-title open route.
        return !isLatestAdditionsRequest(value)
    }

    static func isLatestAdditionsRequest(_ rawValue: String) -> Bool {
        if localPhrase(rawValue)?.isLatestAdditions == true { return true }

        var value = normalizedTerm(rawValue).lowercased()
        if value.hasPrefix("the ") {
            value.removeFirst(4)
        }

        switch value {
        case "latest additions", "new additions", "recent additions", "what's new", "what is new":
            return true
        default:
            return false
        }
    }

    static func normalizedTerm(_ rawValue: String) -> String {
        guard let phrase = localPhrase(rawValue) else { return englishTerm(rawValue) }
        return phrase.isRead ? phrase.reading.title : englishTerm(phrase.reading.title)
    }

    /// Read with the words of the app's language; nil in English (#1029).
    private static func localPhrase(_ rawValue: String) -> SashimiSpokenPhrase? {
        SashimiPhraseLanguage.current?.read(rawValue)
    }

    /// The title without English wrappers. One command is cut at most (#1217),
    /// and none when the caller has cut it.
    static func englishTerm(_ rawValue: String, commandCut: Bool = false) -> String {
        var value = SashimiPhrasePattern.collapseWhitespace(rawValue)
        guard !value.isEmpty else { return value }

        for pattern in Patterns.appWrappers {
            value = pattern.removing(from: value)
        }
        if !commandCut, let command = Patterns.commands.first(where: { $0.matches(value) }) {
            value = command.removing(from: value)
        }
        return value.trimmingCharacters(in: CharacterSet(charactersIn: " .,!?:;\n\t"))
    }

    /// The app name is cut first, then the command around the title.
    private enum Patterns {
        static let openCommand = SashimiPhrasePattern(#"^\s*(?:please\s+)?(?:open|go\s+to|show(?:\s+me)?)\b"#)
        static let appWrappers = [
            #"\s+(?:in|on|from|using)\s+(?:the\s+)?sashimi(?:\s+app)?\s*$"#,
            #"\s+(?:the\s+)?sashimi(?:\s+app)?\s*$"#
        ].map(SashimiPhrasePattern.init)
        static let commands = [
            #"^\s*(?:search|find|show|look\s+up)\s+(?:(?:in|on)\s+)?(?:the\s+)?sashimi(?:\s+app)?(?:\s+for)?\s*"#,
            #"^\s*(?:please\s+)?(?:play|resume|watch|start|open|go\s+to)\s+"#,
            #"^\s*(?:search|find|show(?:\s+me)?|look\s+up)(?:\s+for)?\s+"#,
            #"^\s*(?:is|are|can\s+i\s+(?:watch|see|find)|where\s+can\s+i\s+(?:watch|see)|what\s+can\s+i\s+watch|do\s+you\s+have)\s+"#
        ].map(SashimiPhrasePattern.init)
    }
}

@available(iOS 27.0, *)
extension SashimiMediaEntityQuery: IndexedEntityQuery {
    static let allowedExecutionTargets: IntentExecutionTargets = [.main]

    func reindexEntities(
        for identifiers: [SashimiMediaEntity.ID],
        indexDescription _: CSSearchableIndexDescription
    ) async throws {
        let plan = try await reindexPlan(for: identifiers)
        let index = CSSearchableIndex(name: "com.mondominator.sashimi.media")
        if !plan.staleIDs.isEmpty {
            // Deleted items and removed servers must not stay tappable (#411).
            try await index.deleteAppEntities(identifiedBy: plan.staleIDs, ofType: SashimiMediaEntity.self)
        }
        guard !plan.entities.isEmpty else { return }
        try await index.indexAppEntities(plan.entities, priority: 1)
    }

    func reindexAllEntities(indexDescription _: CSSearchableIndexDescription) async throws {
        await SashimiMediaSpotlightIndexer.shared.reindexNow()
    }
}

/// Server-backed entities are not practical to index exhaustively. This
/// iOS 27 query gives Siri and Apple Intelligence a structured live lookup for
/// title references while the existing EntityStringQuery continues to serve
/// Shortcuts and older system resolution paths.
@available(iOS 27.0, *)
extension SashimiMediaEntityQuery: IntentValueQuery {
    typealias Input = StringSearchCriteria

    func values(for input: StringSearchCriteria) async throws -> [SashimiMediaEntity] {
        guard !SashimiMediaSearchQuery.normalizedTerm(input.term).isEmpty else { return [] }

        let session = await SashimiIntentSession.current()
        let spoken = await SashimiSpokenRequest.read(input.term, in: session)
        guard !spoken.asksForAnEpisode else { return [] }
        let query = spoken.query

        let playbackRequest = spoken.playback
        if playbackRequest.hasExplicitPlaybackDirective,
           case .season = playbackRequest.selection {
            let resolution = await SashimiMediaPlaybackResolver.resolve(request: playbackRequest)
            guard !resolution.matches.isEmpty else {
                if resolution.queriedServerCount == 0
                    || resolution.failedServerCount == resolution.queriedServerCount {
                    throw SashimiMediaEntityQueryError.unavailableServer
                }
                return []
            }
            return Array(resolution.matches.prefix(6))
        }

        let search = await session.search(query: query)
        guard !search.results.isEmpty || !search.hasServerFailures else {
            throw SashimiMediaEntityQueryError.unavailableServer
        }

        return ServerMediaResultGrouping.groups(
            from: spoken.playback.namedByWholePhrase(search.results) ?? search.results,
            preferredServerID: session.activeServerID
        )
        .prefix(6)
        .map { SashimiMediaEntity(result: $0.primary) }
    }
}

private enum SashimiMediaServerConnectionResult: Sendable {
    case unavailable
    case authenticationRequired
    case connected(SashimiMediaServerConnection)
}

private struct SashimiMediaServerConnection: Sendable {
    let id: String
    let name: String
    let url: URL
    let accessToken: String
    let userID: String
    let deviceID: String
}
