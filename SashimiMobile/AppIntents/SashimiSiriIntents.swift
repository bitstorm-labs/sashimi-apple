import AppIntents
import Foundation

enum SashimiSiriIntentError: LocalizedError, Equatable, Sendable {
    case emptySearchQuery
    case authenticationRequired
    case unavailableServer
    case noResults
    case resumeNotFound
    case playbackNotFound
    case seasonNotFound

    var errorDescription: String? {
        switch self {
        case .emptySearchQuery:
            return String(localized: "Tell Sashimi which title to search for.")
        case .authenticationRequired:
            return String(localized: "Sign in to Sashimi before using Siri search.")
        case .unavailableServer:
            if SavedServers.areOnlyPlex() { return SavedServers.plexNotSupportedHere }
            return String(localized: "Sashimi cannot reach the server for that title right now.")
        case .noResults:
            return String(localized: "Sashimi could not find a matching title.")
        case .resumeNotFound:
            return String(localized: "Sashimi could not find that title in Continue Watching.")
        case .playbackNotFound:
            return String(localized: "Sashimi could not find a playable episode for that title.")
        case .seasonNotFound:
            return String(localized: "Sashimi could not find that season for the requested show.")
        }
    }
}

@available(iOS 27.0, *)
enum SashimiSiriIntentDependencies {
    /// Lets integration tests execute the exact OpenIntent returned by a
    /// navigation branch without replacing the production handoff contract.
    typealias OpenIntentFactory = @Sendable (SashimiMediaEntity) -> SashimiOpenMediaIntent

    @TaskLocal
    static var openIntentFactory: OpenIntentFactory = { entity in
        SashimiOpenMediaIntent(target: entity)
    }
}

@available(iOS 26.0, *)
typealias SashimiInAppSearchResult = ReturnsValue<[SashimiMediaEntity]>
    & OpensIntent
    & ShowsSnippetIntent
    & ProvidesDialog

// The system.searchInApp schema needs the Xcode 27 SDK, which every iOS and
// Mac build uses (see the toolchain table in .github/workflows/ci.yml).
@available(iOS 27.0, *)
@AppIntent(schema: .system.searchInApp)
struct SashimiInAppSearchIntent: ShowInAppSearchResultsIntent {
    static var title: LocalizedStringResource {
        "Search Sashimi"
    }

    static var description: IntentDescription {
        IntentDescription(
            "Search Sashimi for movies, shows, and videos across your connected servers.",
            categoryName: "Media search",
            searchKeywords: ["Sashimi", "search", "movie", "show", "video"]
        )
    }

    static var parameterSummary: some ParameterSummary {
        Summary("Search Sashimi for \(\.$criteria)")
    }

    static var authenticationPolicy: IntentAuthenticationPolicy {
        // The iOS 27 system schema is exposed to Siri only after local device
        // authentication, even though the intent still uses the app session.
        .requiresLocalDeviceAuthentication
    }

    static let allowedExecutionTargets: IntentExecutionTargets = [.main]
    // ShowInAppSearchResultsIntent does not support the explicit `.background`
    // mode. Its dynamic foreground mode lets the system keep a rich search
    // response in Siri when possible. Explicit playback can still opt into
    // the foreground below, while explicit title opens return an OpenIntent
    // for the system to run through its normal scene handoff.
    static let supportedModes: IntentModes = [.foreground(.dynamic)]

    static let searchScopes: [StringSearchScope] = [.movies, .tv, .freeformVideo]

    @Parameter(
        title: "Search",
        description: "The movie, show, or video title to find."
    )
    var criteria: StringSearchCriteria

    // This method intentionally coordinates search, playback, and open routes
    // because the system search schema can deliver all of those phrases here.
    // swiftlint:disable:next function_body_length
    func perform() async throws -> some SashimiInAppSearchResult {
        let query = SashimiMediaSearchQuery.normalizedTerm(criteria.term)
        guard !query.isEmpty else {
            throw SashimiSiriIntentError.emptySearchQuery
        }

        let session = try await SashimiSiriIntentReadiness.requireReachableSession()

        if SashimiMediaSearchQuery.isLatestAdditionsRequest(criteria.term) {
            let resolution = try await SashimiLatestAdditionsResolver.resolve()
            return .result(
                value: resolution.entities,
                dialog: IntentDialog(
                    full: "Here are the latest additions in Sashimi.",
                    supporting: "From \(resolution.serverName)."
                ),
                snippetIntent: SashimiLatestAdditionsSnippetIntent(results: resolution.entities)
            )
        }

        // Apple can choose the system search schema for a phrase that contains
        // a playback verb. Keep this path owned by Sashimi too, so a request
        // such as “resume Ghosts in Sashimi” cannot fall through to another
        // PlayVideo provider such as Apple Music.
        let playbackRequest = SashimiPlaybackRequest(rawTerm: criteria.term)
        if playbackRequest.hasExplicitPlaybackDirective {
            let entity = try await resolvePlaybackEntity(for: playbackRequest)
            let dialog = SashimiPlaybackDialog.make(for: playbackRequest, entity: entity)

            if case .season = playbackRequest.selection {
                return .result(
                    value: [],
                    opensIntent: SashimiSiriIntentDependencies.openIntentFactory(entity),
                    dialog: dialog,
                    snippetIntent: EmptySnippetIntent()
                )
            }

            try await continueInForegroundForPlayback(dialog: dialog)
            await MainActor.run {
                SashimiIntentCoordinator.shared.requestPlay(entity: entity)
            }

            let playbackEntities = [entity]
            return .result(
                value: playbackEntities,
                dialog: dialog,
                snippetIntent: SashimiSearchResultsSnippetIntent(results: playbackEntities)
            )
        }

        let search = await session.search(query: query)
        try Task.checkCancellation()
        let entities = SashimiSearchCards.entities(
            from: search.results,
            preferredServerID: session.activeServerID,
            limit: 6
        )

        if let seasonRoute = await resolveSeasonShorthand(query: query, entities: entities) {
            let dialog = SashimiPlaybackDialog.make(
                for: seasonRoute.request,
                entity: seasonRoute.entity
            )
            return .result(
                value: [],
                opensIntent: SashimiSiriIntentDependencies.openIntentFactory(seasonRoute.entity),
                dialog: dialog,
                snippetIntent: EmptySnippetIntent()
            )
        }

        try SashimiSearchCards.checkReachable(search)
        if SashimiMediaSearchQuery.isExplicitOpenRequest(criteria.term), entities.count == 1,
           let entity = entities.first {
            let dialog = IntentDialog(
                full: "Opening \(entity.title) in Sashimi.",
                supporting: "Opening the title page."
            )
            return .result(
                value: [],
                opensIntent: SashimiSiriIntentDependencies.openIntentFactory(entity),
                dialog: dialog,
                snippetIntent: EmptySnippetIntent()
            )
        }

        let dialog = entities.isEmpty
            ? IntentDialog(
                full: "Sashimi found no titles for \(query).",
                supporting: "Try another movie, show, or video title."
            )
            : IntentDialog(
                full: entities.count == 1
                    ? "Sashimi found 1 title for \(query)."
                    : "Sashimi found \(entities.count) titles for \(query).",
                supporting: "Choose a title to open it in Sashimi."
            )
        return .result(
            value: entities,
            dialog: dialog,
            snippetIntent: SashimiSearchResultsSnippetIntent(results: entities)
        )
    }

    private func continueInForegroundForPlayback(dialog: IntentDialog) async throws {
        guard systemContext.currentMode == .background else { return }
        try await continueInForeground(dialog, alwaysConfirm: false)
    }

    private func resolveSeasonShorthand(
        query: String,
        entities: [SashimiMediaEntity]
    ) async -> (request: SashimiPlaybackRequest, entity: SashimiMediaEntity)? {
        guard entities.isEmpty else { return nil }
        let request = SashimiPlaybackRequest(
            rawTerm: query,
            allowSeasonShorthand: true
        )
        guard request.isSeasonShorthand else { return nil }
        let resolution = await SashimiMediaPlaybackResolver.resolve(request: request)
        guard let entity = resolution.matches.first else { return nil }
        return (request: request, entity: entity)
    }

    private func resolvePlaybackEntity(
        for request: SashimiPlaybackRequest
    ) async throws -> SashimiMediaEntity {
        let resolution = await SashimiMediaPlaybackResolver.resolve(request: request)
        try Task.checkCancellation()
        guard let entity = resolution.matches.first else {
            throw resolution.emptyReason(for: request.selection)
        }
        return entity
    }
}

/// The checks every Siri entry point makes before it asks a server.
enum SashimiSiriIntentReadiness {
    /// Signed in, whatever the network. Throws `authenticationRequired`.
    static func requireSignedInSession() async throws -> SashimiIntentSessionState {
        let session = await SashimiIntentSession.current()
        guard session.isAuthenticated else {
            throw SashimiSiriIntentError.authenticationRequired
        }
        return session
    }

    /// Signed in and online. Throws `authenticationRequired` or
    /// `unavailableServer`.
    static func requireReachableSession() async throws -> SashimiIntentSessionState {
        let session = try await requireSignedInSession()
        guard session.isConnected else {
            throw SashimiSiriIntentError.unavailableServer
        }
        return session
    }
}

@available(iOS 27.0, *)
@AppIntent(schema: .system.open)
struct SashimiOpenMediaIntent: OpenIntent {
    static var title: LocalizedStringResource {
        "Open Sashimi Title"
    }

    static var description: IntentDescription {
        IntentDescription(
            "Open a movie, show, season, or episode in Sashimi.",
            categoryName: "Media navigation",
            searchKeywords: ["Sashimi", "open", "title", "movie", "show"]
        )
    }

    static var parameterSummary: some ParameterSummary {
        Summary("Open \(\.$target) in Sashimi")
    }

    static var authenticationPolicy: IntentAuthenticationPolicy {
        .requiresLocalDeviceAuthentication
    }

    static let allowedExecutionTargets: IntentExecutionTargets = [.main]
    static let supportedModes: IntentModes = [.foreground(.immediate)]

    @Parameter(
        title: "Title",
        description: "The Sashimi title to open."
    )
    var target: SashimiMediaEntity

    init() {
        target = .placeholder
    }

    init(target: SashimiMediaEntity) {
        self.target = target
    }

    func perform() async throws -> some IntentResult {
        // Make cold-launch entity opens use the same persisted-session path as
        // normal app startup before checking the server-scoped target.
        let session = try await SashimiSiriIntentReadiness.requireSignedInSession()
        guard let server = session.servers.first(where: { $0.id == target.serverID }) else {
            throw SashimiSiriIntentError.unavailableServer
        }
        guard session.token(for: server) != nil else {
            throw SashimiSiriIntentError.authenticationRequired
        }
        try Task.checkCancellation()

        await MainActor.run {
            SashimiIntentCoordinator.shared.requestOpen(entity: target)
        }
        return .result()
    }
}

/// Plays or opens a title using the system video contract Siri understands.
///
/// `PlayVideoIntent` is intentionally the one Sashimi playback entry point.
/// It resolves explicit requests for Continue Watching, Up Next, newest
/// episodes, and seasons before handing a server-scoped entity to the existing
/// player or detail route. Keeping the title and summary play-oriented makes
/// Siri classify Sashimi as the requested video provider instead of handing a
/// resume phrase to an unrelated audio provider.
@available(iOS 27.0, *)
struct SashimiPlayVideoIntent: PlayVideoIntent {
    static var title: LocalizedStringResource {
        "Play or Resume in Sashimi"
    }

    // Keep the legacy free-form PlayVideo contract available to existing
    // integrations, but keep it out of new Siri/App Shortcut discovery. A
    // raw String target is ambiguous with audio providers; the entity-based
    // intent below carries Sashimi's resolved media identity instead.
    static let isDiscoverable = false

    static var description: IntentDescription {
        IntentDescription(
            "Play movies, shows, and videos in Sashimi. Resume Continue Watching, play Up Next or the newest episode, or open a season.",
            categoryName: "Video playback",
            searchKeywords: [
                "Sashimi", "play", "resume", "watch", "continue watching", "up next",
                "next episode", "newest episode", "latest episode", "season", "movie", "show"
            ]
        )
    }

    static var parameterSummary: some ParameterSummary {
        Summary("Play \(\.$term) in Sashimi")
    }

    static var authenticationPolicy: IntentAuthenticationPolicy {
        .requiresLocalDeviceAuthentication
    }

    static let allowedExecutionTargets: IntentExecutionTargets = [.main]
    static let supportedModes: IntentModes = [.foreground(.immediate)]
    static let supportedCategories: [VideoCategory] = [.movies, .tv, .freeform]

    @Parameter(
        title: "Title",
        description: "The movie, show, or video to play in Sashimi."
    )
    var term: String

    init() {
        term = ""
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let request = SashimiPlaybackRequest(rawTerm: term)
        guard !request.title.isEmpty else {
            throw SashimiSiriIntentError.emptySearchQuery
        }

        _ = try await SashimiSiriIntentReadiness.requireSignedInSession()

        let resolution = await SashimiMediaPlaybackResolver.resolve(request: request)
        try Task.checkCancellation()
        guard let entity = resolution.matches.first else {
            throw resolution.emptyReason(for: request.selection)
        }

        await MainActor.run {
            switch request.selection {
            case .season:
                SashimiIntentCoordinator.shared.requestOpen(entity: entity)
            default:
                SashimiIntentCoordinator.shared.requestPlay(entity: entity)
            }
        }

        return .result(dialog: SashimiPlaybackDialog.make(for: request, entity: entity))
    }
}

@available(iOS 27.0, *)
enum SashimiPlaybackMode: String, AppEnum, CaseIterable, Sendable {
    case automatic
    case resume
    case upNext
    case newestEpisode

    static var typeDisplayRepresentation: TypeDisplayRepresentation {
        "Playback mode"
    }

    static var caseDisplayRepresentations: [SashimiPlaybackMode: DisplayRepresentation] {
        [
            .automatic: "Play",
            .resume: "Resume",
            .upNext: "Up Next",
            .newestEpisode: "Newest episode"
        ]
    }

    var selection: SashimiPlaybackSelection {
        switch self {
        case .automatic:
            return .automatic
        case .resume:
            return .resume
        case .upNext:
            return .upNext
        case .newestEpisode:
            return .newestEpisode
        }
    }
}

/// Resolves a concrete Sashimi media entity before choosing how to play it.
/// Unlike `PlayVideoIntent`, this action gives Siri an AppEntity parameter, so
/// App Shortcut phrases can bind the requested title to Sashimi's server-aware
/// entity query instead of competing with audio providers on a free-form
/// string.
@available(iOS 27.0, *)
struct SashimiEntityPlaybackIntent: AppIntent {
    static var title: LocalizedStringResource {
        "Play a Sashimi Title"
    }

    static var description: IntentDescription {
        IntentDescription(
            "Play or resume a movie, show, or video in Sashimi.",
            categoryName: "Video playback",
            searchKeywords: [
                "Sashimi", "play", "resume", "watch", "continue watching", "up next",
                "newest episode", "latest episode", "movie", "show", "video"
            ]
        )
    }

    static var parameterSummary: some ParameterSummary {
        Summary("Play \(\.$target) in Sashimi")
    }

    static var authenticationPolicy: IntentAuthenticationPolicy {
        .requiresLocalDeviceAuthentication
    }

    static let allowedExecutionTargets: IntentExecutionTargets = [.main]
    static let supportedModes: IntentModes = [.foreground(.immediate)]

    @Parameter(
        title: "Title",
        description: "The movie, show, season, or video to play in Sashimi."
    )
    var target: SashimiMediaEntity

    @Parameter(
        title: "Playback",
        description: "How Sashimi should choose the item to play.",
        default: .automatic
    )
    var mode: SashimiPlaybackMode

    init() {
        target = .placeholder
        mode = .automatic
    }

    init(target: SashimiMediaEntity = .placeholder, mode: SashimiPlaybackMode) {
        self.target = target
        self.mode = mode
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        _ = try await SashimiSiriIntentReadiness.requireSignedInSession()

        if target.mediaType == ItemType.season.rawValue {
            await MainActor.run {
                SashimiIntentCoordinator.shared.requestOpen(entity: target)
            }
            return .result(
                dialog: IntentDialog(
                    full: "Opening \(target.title) in Sashimi.",
                    supporting: "Showing the episodes in that season."
                )
            )
        }

        // A movie or episode already identifies the exact server-local item.
        // Hand it directly to the existing player so Jellyfin's stored resume
        // position is preserved without a second title search.
        if isDirectPlayableTarget, mode == .automatic || mode == .resume {
            await MainActor.run {
                SashimiIntentCoordinator.shared.requestPlay(entity: target)
            }
            let request = SashimiPlaybackRequest(
                rawTerm: target.title,
                defaultSelection: mode.selection
            )
            return .result(dialog: SashimiPlaybackDialog.make(for: request, entity: target))
        }

        let request = SashimiPlaybackRequest(
            rawTerm: target.title,
            defaultSelection: mode.selection
        )
        // Resume searches Continue Watching by name; every other mode starts
        // from the exact item that was picked (#409).
        let resolution = mode == .resume
            ? await SashimiMediaPlaybackResolver.resolve(request: request, serverID: target.serverID)
            : await SashimiMediaPlaybackResolver.resolve(
                request: request, serverID: target.serverID, itemID: target.itemID
            )
        try Task.checkCancellation()
        guard let entity = resolution.matches.first else {
            throw resolution.emptyReason(for: mode.selection)
        }

        await MainActor.run {
            SashimiIntentCoordinator.shared.requestPlay(entity: entity)
        }
        return .result(dialog: SashimiPlaybackDialog.make(for: request, entity: entity))
    }

    private var isDirectPlayableTarget: Bool {
        guard let mediaType = target.mediaType,
              let itemType = ItemType(rawValue: mediaType) else {
            return false
        }
        return itemType.isPlayableMediaType
    }
}
