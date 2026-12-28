import AppIntents
import Foundation

// The resolver keeps the server fan-out, Jellyfin selection rules, and
// deterministic ranking together so every Siri/Shortcuts entry point shares
// exactly the same playback behavior.
// swiftlint:disable file_length type_body_length

/// The playback or navigation target expressed by a natural-language request.
/// Keeping this separate from App Intent types lets the same behavior serve
/// PlayVideoIntent, the in-app search fallback, and Shortcuts actions.
enum SashimiPlaybackSelection: Hashable, Sendable {
    case automatic
    case resume
    case upNext
    case newestEpisode
    case season(number: Int)
}

struct SashimiPlaybackRequest: Equatable, Sendable {
    let title: String
    let selection: SashimiPlaybackSelection
    private(set) var hasExplicitPlaybackDirective: Bool
    let isSeasonShorthand: Bool
    /// The phrase, when words of the app's language were cut from it: they
    /// may have been part of the title. Nil for English.
    let localPhrase: SashimiSpokenPhrase?

    /// The phrase before English words were cut from it, when any were: it can
    /// be a title itself (“Play Misty for Me”, #1217).
    private(set) var wholeTitle: String?

    /// A title picked from a list: all of it is the title.
    init(pickedTitle: String, selection: SashimiPlaybackSelection) {
        title = pickedTitle
        self.selection = selection
        hasExplicitPlaybackDirective = false
        isSeasonShorthand = false
        localPhrase = nil
    }

    /// The request for the whole phrase as a title. Resume stays: the title is
    /// then one found in Continue Watching.
    var asWholeTitle: SashimiPlaybackRequest {
        var request = SashimiPlaybackRequest(
            pickedTitle: wholeTitle ?? title, selection: selection == .resume ? .resume : .automatic
        )
        request.hasExplicitPlaybackDirective = hasExplicitPlaybackDirective
        return request
    }

    /// The results the whole phrase names; nil when none does. A search for the
    /// cut title finds them too, as it is part of the whole phrase.
    func namedByWholePhrase(_ results: [ServerMediaResult]) -> [ServerMediaResult]? {
        guard let wholeTitle else { return nil }
        let named = results.filter {
            SashimiMediaPlaybackResolver.titleMatches(query: wholeTitle, names: [$0.item.name])
        }
        return named.isEmpty ? nil : named
    }

    /// One reading of a phrase in the app's language.
    init(_ reading: SashimiSpokenPhrase.Reading, of phrase: SashimiSpokenPhrase) {
        title = reading.title
        selection = reading.selection ?? .automatic
        hasExplicitPlaybackDirective = reading.plays
        isSeasonShorthand = false
        localPhrase = phrase
    }

    init(
        rawTerm: String,
        defaultSelection: SashimiPlaybackSelection = .automatic,
        allowSeasonShorthand: Bool = false,
        language: SashimiPhraseLanguage? = .current
    ) {
        // The app's language first, then English: titles are often English,
        // and so are the phrases Siri hands over (#1029).
        let phrase = language?.read(rawTerm, allowSeasonShorthand: allowSeasonShorthand)
        if let phrase, phrase.isRead {
            title = phrase.reading.title
            selection = phrase.reading.selection ?? defaultSelection
            hasExplicitPlaybackDirective = phrase.reading.plays
            isSeasonShorthand = phrase.isSeasonShorthand
            localPhrase = phrase
            return
        }
        localPhrase = phrase.flatMap { $0.isCut ? $0 : nil }

        // Strip the app name, then the command (“play”, “go to”, “is”…), so a
        // directive is read only at the start or end of what is left (#997):
        // a title such as “The Resume Game” keeps its own words.
        var core = SashimiPhrasePattern.collapseWhitespace(phrase?.reading.title ?? rawTerm)
        core = Patterns.appSuffix.removing(from: core)
        core = Patterns.bareAppSuffix.removing(from: core)
        let isPlayCommand = Patterns.playCommand.matches(core)
        let hasCommand = Patterns.command.matches(core)
        let whole = SashimiMediaSearchQuery.englishTerm(core, commandCut: true)
        core = Patterns.command.removing(from: core)

        if let directive = Self.directive(in: core, afterCommand: hasCommand) {
            selection = directive.selection
            title = SashimiMediaSearchQuery.englishTerm(
                directive.title, commandCut: hasCommand || directive.selection == .resume
            )
            hasExplicitPlaybackDirective = true
            isSeasonShorthand = false
        } else if allowSeasonShorthand,
                  let rest = Patterns.trailingNumber.capture(1, in: core),
                  let number = Patterns.trailingNumber.capture(2, in: core).flatMap(Self.number(from:)) {
            selection = .season(number: number)
            title = SashimiMediaSearchQuery.englishTerm(rest)
            hasExplicitPlaybackDirective = true
            isSeasonShorthand = true
        } else {
            selection = defaultSelection
            title = SashimiMediaSearchQuery.englishTerm(core, commandCut: hasCommand)
            hasExplicitPlaybackDirective = isPlayCommand
            isSeasonShorthand = false
        }
        // A season shorthand is read in a title already searched for.
        wholeTitle = whole == title || isSeasonShorthand ? nil : whole
    }

    /// The directive at the start or end of `core`, and the title around it.
    /// Resume is read only when it is the phrase's own verb (“resume Ghosts”),
    /// never after another command (“play The Resume Game”).
    private static func directive(
        in core: String,
        afterCommand: Bool
    ) -> (selection: SashimiPlaybackSelection, title: String)? {
        if let number = Patterns.leadingSeason.capture(1, in: core).flatMap(number(from:)),
           let rest = Patterns.leadingSeason.capture(2, in: core) {
            return (.season(number: number), rest)
        }
        if let rest = Patterns.trailingSeason.capture(1, in: core),
           let number = Patterns.trailingSeason.capture(2, in: core).flatMap(number(from:)),
           isTitle(rest) {
            return (.season(number: number), rest)
        }
        if let rest = Patterns.leadingUpNext.capture(1, in: core) {
            return (.upNext, rest)
        }
        if let rest = Patterns.trailingUpNext.capture(1, in: core), isTitle(rest) {
            return (.upNext, rest)
        }
        if let rest = Patterns.leadingNewest.capture(1, in: core) {
            return (.newestEpisode, rest)
        }
        if let rest = Patterns.trailingNewest.capture(1, in: core), isTitle(rest) {
            return (.newestEpisode, rest)
        }
        if !afterCommand, let rest = Patterns.leadingResume.capture(1, in: core) {
            return (.resume, rest)
        }
        return nil
    }

    /// “The” left in front of a trailing directive means the directive words
    /// were the title (“The Next Episode”).
    private static func isTitle(_ value: String) -> Bool {
        !["the", "a", "an"].contains(value.lowercased())
    }

    private static func number(from component: String) -> Int? {
        let component = component.lowercased()
        if let number = Int(component) {
            return number
        }
        return numberWords.firstIndex(of: component).map { $0 + 1 }
    }

    private static let numberWords = [
        "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten",
        "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen",
        "eighteen", "nineteen", "twenty"
    ]

    /// English; the other shipped languages are `SashimiPhraseWords`.
    private enum Patterns {
        static let number = #"(\d{1,3}|"# + SashimiPlaybackRequest.numberWords.joined(separator: "|") + ")"

        static let appSuffix = SashimiPhrasePattern(#"\s+(?:in|on|from|using)\s+(?:the\s+)?sashimi(?:\s+app)?\s*$"#)
        static let bareAppSuffix = SashimiPhrasePattern(#"\s+(?:the\s+)?sashimi(?:\s+app)?\s*$"#)
        static let playCommand = SashimiPhrasePattern(#"^\s*(?:please\s+)?(?:play|watch|start)\b"#)
        static let command = SashimiPhrasePattern(
            #"^\s*(?:please\s+)?(?:go\s+to|open|show(?:\s+me)?|play|watch|start|find|search(?:\s+for)?|is|are|"#
                + #"can\s+i\s+(?:watch|see|find)|where\s+can\s+i\s+(?:watch|see)|what\s+can\s+i\s+watch|"#
                + #"do\s+you\s+have)\s+"#
        )

        static let leadingSeason = SashimiPhrasePattern(
            #"^(?:the\s+)?season\s+"# + number + #"(?:\s+(?:of|for))?\s+(.+)$"#
        )
        static let trailingSeason = SashimiPhrasePattern(#"^(.+?)\s+(?:the\s+)?season\s+"# + number + "$")
        static let leadingUpNext = SashimiPhrasePattern(
            #"^(?:the\s+)?(?:up\s+next|next)(?:\s+episode)?\s+(?:of|for)\s+(.+)$"#
        )
        static let trailingUpNext = SashimiPhrasePattern(#"^(.+?)\s+(?:the\s+)?(?:up\s+next|next\s+episode)$"#)
        static let leadingNewest = SashimiPhrasePattern(
            #"^(?:the\s+)?(?:newest|latest|most\s+recent|recent)\s+episode(?:\s+(?:of|for))?\s+(.+)$"#
        )
        static let trailingNewest = SashimiPhrasePattern(
            #"^(.+?)\s+(?:the\s+)?(?:newest|latest|most\s+recent|recent)\s+episode$"#
        )
        static let leadingResume = SashimiPhrasePattern(#"^(?:resume|continue\s+watching|keep\s+watching)\s+(.+)$"#)
        static let trailingNumber = SashimiPhrasePattern(#"^(.+?)\s+"# + number + "$")
    }
}

enum SashimiPlaybackDialog {
    static func make(
        for request: SashimiPlaybackRequest,
        entity: SashimiMediaEntity
    ) -> IntentDialog {
        switch request.selection {
        case .resume:
            return IntentDialog(
                full: "Resuming \(request.title) in Sashimi.",
                supporting: "Picking up from Continue Watching."
            )
        case .upNext:
            return IntentDialog(
                full: "Playing the next episode of \(request.title) in Sashimi.",
                supporting: "Now playing \(entity.title)."
            )
        case .newestEpisode:
            return IntentDialog(
                full: "Playing the newest episode of \(request.title) in Sashimi.",
                supporting: "Now playing \(entity.title)."
            )
        case .season(let number):
            return IntentDialog(
                full: "Opening Season \(number) of \(request.title) in Sashimi.",
                supporting: "Showing the episodes in that season."
            )
        case .automatic:
            return IntentDialog(
                full: "Playing \(request.title) in Sashimi.",
                supporting: "Now playing \(entity.title)."
            )
        }
    }
}

/// Resolves title requests against the saved servers without changing the
/// active server shown in the app chrome. Every returned entity retains its
/// server identity because Jellyfin item IDs are only meaningful on one
/// server.
enum SashimiMediaPlaybackResolver {
    struct Resolution: Sendable {
        let matches: [SashimiMediaEntity]
        let queriedServerCount: Int
        let failedServerCount: Int
        /// Set when the matches are called what the whole phrase says.
        var wholeTitleRequest: SashimiPlaybackRequest?

        /// No server could be asked, or none answered: Siri must say the
        /// server is unavailable, not that the title wasn't found (#997).
        var noServerAnswered: Bool {
            queriedServerCount == 0 || failedServerCount == queriedServerCount
        }

        /// Why there is no match for `selection`.
        func emptyReason(for selection: SashimiPlaybackSelection) -> SashimiSiriIntentError {
            if noServerAnswered { return .unavailableServer }
            switch selection {
            case .resume: return .resumeNotFound
            case .season: return .seasonNotFound
            default: return .playbackNotFound
            }
        }
    }

    private struct ServerConnection: Sendable {
        let id: String
        let name: String
        let url: URL
        let accessToken: String
        let userID: String
        let deviceID: String
        let rank: Int
    }

    private struct Candidate: Sendable {
        let entity: SashimiMediaEntity
        let searchableNames: [String]
        let itemRank: Int
        let serverRank: Int
    }

    private struct ServerResponse: Sendable {
        let candidates: [Candidate]
        let succeeded: Bool
    }

    static func resolve(request: SashimiPlaybackRequest) async -> Resolution {
        let resolution = await resolveOnAllServers(request: request)
        // “Resume Speed” can name a title that isn't in Continue Watching.
        guard resolution.matches.isEmpty, request.selection == .resume, let title = request.wholeTitle else {
            return resolution
        }
        let whole = SashimiPlaybackRequest(pickedTitle: title, selection: .automatic)
        var retried = await resolveOnAllServers(request: whole)
        guard !retried.matches.isEmpty else { return resolution }
        retried.wholeTitleRequest = whole
        return retried
    }

    private static func resolveOnAllServers(request: SashimiPlaybackRequest) async -> Resolution {
        guard !request.title.isEmpty else {
            return Resolution(matches: [], queriedServerCount: 0, failedServerCount: 0)
        }

        let connections = serverConnections(in: await SashimiIntentSession.current())
        let responses = await withTaskGroup(
            of: ServerResponse.self,
            returning: [ServerResponse].self
        ) { group in
            for connection in connections {
                group.addTask {
                    await fetchCandidates(from: connection, request: request)
                }
            }

            var responses: [ServerResponse] = []
            for await response in group {
                responses.append(response)
            }
            return responses
        }

        let all = responses.flatMap(\.candidates)
        let whole = request.wholeTitle.map { title in
            all.filter { titleMatches(query: title, names: $0.searchableNames) }
        } ?? []
        let named = whole.isEmpty
            ? all.filter { titleMatches(query: request.title, names: $0.searchableNames) }
            : whole
        let candidates = named
            .sorted {
                if $0.serverRank != $1.serverRank {
                    return $0.serverRank < $1.serverRank
                }
                return $0.itemRank < $1.itemRank
            }

        return Resolution(
            matches: candidates.map(\.entity),
            queriedServerCount: responses.count,
            failedServerCount: responses.count(where: { !$0.succeeded }),
            wholeTitleRequest: whole.isEmpty ? nil : request.asWholeTitle
        )
    }

    /// Resolves a title on the server already encoded in an AppEntity.
    /// Entity-based playback must stay server-local: the same Jellyfin item ID
    /// can refer to unrelated media on another saved server.
    static func resolve(
        request: SashimiPlaybackRequest,
        serverID: String
    ) async -> Resolution {
        guard !request.title.isEmpty else {
            return Resolution(matches: [], queriedServerCount: 0, failedServerCount: 0)
        }

        let session = await SashimiIntentSession.current()
        guard let connection = serverConnections(in: session).first(where: { $0.id == serverID }) else {
            return Resolution(matches: [], queriedServerCount: 0, failedServerCount: 0)
        }

        let response = await fetchCandidates(from: connection, request: request)
        let candidates = response.candidates
            .filter { candidate in
                titleMatches(query: request.title, names: candidate.searchableNames)
            }
            .sorted { $0.itemRank < $1.itemRank }

        return Resolution(
            matches: candidates.map(\.entity),
            queriedServerCount: 1,
            failedServerCount: response.succeeded ? 0 : 1
        )
    }

    static func newestEpisode(from episodes: [BaseItemDto]) -> BaseItemDto? {
        episodes.reduce(nil) { newest, candidate in
            guard let newest else { return candidate }
            return isNewer(candidate, than: newest) ? candidate : newest
        }
    }

    static func seasonNumber(for season: BaseItemDto) -> Int? {
        if let indexNumber = season.indexNumber {
            return indexNumber
        }
        return seasonNamePattern.capture(1, in: season.name).flatMap { Int($0) }
    }

    private static let seasonNamePattern = SashimiPhrasePattern(#"\bseason\s+(\d{1,3})\b"#)

    static func titleMatches(query: String, names: [String]) -> Bool {
        let normalizedQuery = normalize(query)
        guard !normalizedQuery.isEmpty else { return false }
        return names.contains { normalize($0) == normalizedQuery }
    }

    private static func serverConnections(in session: SashimiIntentSessionState) -> [ServerConnection] {
        session.servers.enumerated().compactMap { index, server in
            // Jellyfin requests: a Plex server's address and token stay out.
            guard server.kind == .jellyfin, let accessToken = session.token(for: server) else {
                return nil
            }
            return ServerConnection(
                id: server.id,
                name: server.displayName,
                url: server.url,
                accessToken: accessToken,
                userID: server.userId,
                deviceID: server.sentDeviceId,
                rank: serverPreferenceRank(for: server.id, savedIndex: index, session: session)
            )
        }
    }

    /// Up Next, newest episode or automatic playback for the exact item a
    /// shortcut picked (#409). Searching by its title again could land on
    /// another show with the same name, and an episode's title is the
    /// episode's own name, so Up Next/Newest from an episode found nothing.
    static func resolve(
        request: SashimiPlaybackRequest,
        serverID: String,
        itemID: String
    ) async -> Resolution {
        let session = await SashimiIntentSession.current()
        guard let connection = serverConnections(in: session).first(where: { $0.id == serverID }) else {
            return Resolution(matches: [], queriedServerCount: 0, failedServerCount: 0)
        }
        let client = ScopedJellyfinClients.client(
            serverID: connection.id, url: connection.url, token: connection.accessToken, userId: connection.userID,
            deviceId: connection.deviceID)
        do {
            let matches = try await exactTargets(
                client: client,
                connection: connection,
                itemID: itemID,
                selection: request.selection
            )
            return Resolution(matches: matches, queriedServerCount: 1, failedServerCount: 0)
        } catch {
            return Resolution(matches: [], queriedServerCount: 1, failedServerCount: 1)
        }
    }

    /// The test seam for `resolve(request:serverID:itemID:)`.
    static func exactTargets(
        client: JellyfinClient,
        serverID: String,
        serverName: String,
        itemID: String,
        selection: SashimiPlaybackSelection
    ) async throws -> [SashimiMediaEntity] {
        // Only id, name and rank reach a candidate; the client is already configured.
        let connection = ServerConnection(
            id: serverID, name: serverName, url: URL(fileURLWithPath: "/"),
            accessToken: "", userID: "", deviceID: "", rank: 0
        )
        return try await exactTargets(client: client, connection: connection, itemID: itemID, selection: selection)
    }

    private static func exactTargets(
        client: JellyfinClient,
        connection: ServerConnection,
        itemID: String,
        selection: SashimiPlaybackSelection
    ) async throws -> [SashimiMediaEntity] {
        let item = try await client.getItem(itemId: itemID)
        let show: BaseItemDto
        if item.type == .series {
            show = item
        } else if let seriesID = item.seriesId {
            show = try await client.getItem(itemId: seriesID)
        } else {
            return []      // a movie has no next or newest episode
        }
        return try await resolveSeriesTargets(
            client: client,
            connection: connection,
            title: show.name,
            selection: selection,
            matchingSeries: [show]
        ).map(\.entity)
    }

    /// Every request error propagates: a server that stops answering part
    /// way through is a failed server, never an empty answer (#997).
    private static func fetchCandidates(
        from connection: ServerConnection,
        request: SashimiPlaybackRequest
    ) async -> ServerResponse {
        let client = ScopedJellyfinClients.client(
            serverID: connection.id, url: connection.url, token: connection.accessToken, userId: connection.userID,
            deviceId: connection.deviceID)

        do {
            let candidates: [Candidate]
            switch request.selection {
            case .resume:
                let items = try await client.getResumeItems(limit: 50)
                candidates = items.enumerated().map { index, item in
                    candidate(
                        item: item,
                        connection: connection,
                        names: [item.name, item.seriesName].compactMap { $0 },
                        rank: index
                    )
                }
            case .upNext, .newestEpisode, .season, .automatic:
                candidates = try await searchedCandidates(client: client, connection: connection, request: request)
            }
            return ServerResponse(candidates: candidates, succeeded: true)
        } catch {
            return ServerResponse(candidates: [], succeeded: false)
        }
    }

    /// One search for the title answers for the whole phrase too.
    private static func searchedCandidates(
        client: JellyfinClient,
        connection: ServerConnection,
        request: SashimiPlaybackRequest
    ) async throws -> [Candidate] {
        let limit = 50
        let results = try await client.search(query: request.title, limit: limit)

        if let whole = request.wholeTitle {
            func named(_ items: [BaseItemDto]) -> [BaseItemDto] {
                items.filter { titleMatches(query: whole, names: [$0.name]) }
            }
            var found = named(results)
            // A short cut title (“Me”) can fill the answer without it.
            if found.isEmpty, results.count >= limit {
                found = named(try await client.search(query: whole, limit: limit))
            }
            if !found.isEmpty {
                return try await resolveAutomaticTargets(
                    client: client, connection: connection, title: whole, results: found
                )
            }
        }

        guard request.selection == .automatic else {
            return try await resolveSeriesTargets(
                client: client,
                connection: connection,
                title: request.title,
                selection: request.selection,
                matchingSeries: results.filter { result in
                    result.type == .series
                        && titleMatches(query: request.title, names: [result.name, result.seriesName].compactMap { $0 })
                }
            )
        }
        return try await resolveAutomaticTargets(
            client: client, connection: connection, title: request.title, results: results
        )
    }

    private static func resolveAutomaticTargets(
        client: JellyfinClient,
        connection: ServerConnection,
        title: String,
        results: [BaseItemDto]
    ) async throws -> [Candidate] {
        let matchingResults = results.filter { result in
            titleMatches(query: title, names: [result.name, result.seriesName].compactMap { $0 })
        }

        let directItems = matchingResults.filter { $0.type?.isPlayableMediaType == true }
        if let directItem = directItems.first {
            return [candidate(
                item: directItem,
                connection: connection,
                names: [directItem.name, directItem.seriesName].compactMap { $0 },
                rank: 0
            )]
        }

        return try await resolveSeriesTargets(
            client: client,
            connection: connection,
            title: title,
            selection: .automatic,
            matchingSeries: matchingResults.filter { $0.type == .series }
        )
    }

    private static func resolveSeriesTargets(
        client: JellyfinClient,
        connection: ServerConnection,
        title: String,
        selection: SashimiPlaybackSelection,
        matchingSeries series: [BaseItemDto]
    ) async throws -> [Candidate] {
        var candidates: [Candidate] = []
        for (seriesIndex, show) in series.enumerated() {
            let target: BaseItemDto?
            var names = [show.name]
            switch selection {
            case .upNext:
                target = try await client.getNextUp(seriesId: show.id, limit: 1).first
            case .newestEpisode:
                target = newestEpisode(from: try await client.getEpisodes(seriesId: show.id))
            case .season(let number):
                target = try await client.getSeasons(seriesId: show.id)
                    .first(where: { seasonNumber(for: $0) == number })
            case .automatic:
                target = try await automaticEpisode(client: client, series: show)
            case .resume:
                target = nil
            }
            guard let target else { continue }
            if target.type != .season, let seriesName = target.seriesName {
                names.insert(seriesName, at: 0)
            }
            names.insert(target.name, at: 0)
            candidates.append(candidate(item: target, connection: connection, names: names, rank: seriesIndex))
        }
        return candidates
    }

    /// The episode "play <show>" starts: the one in Continue Watching, then
    /// Up Next, then the first unwatched, then the first. An empty answer
    /// moves to the next choice; a failed request fails the server.
    private static func automaticEpisode(
        client: JellyfinClient,
        series: BaseItemDto
    ) async throws -> BaseItemDto? {
        // PlayVideoIntent may receive only the title even when the person said
        // “resume”. Prefer a matching Continue Watching item first so the
        // system video contract still picks up the saved playback position.
        if let resumed = try await client.getResumeItems(limit: 50).first(where: {
            $0.seriesId == series.id
                || titleMatches(query: series.name, names: [$0.seriesName].compactMap { $0 })
        }) {
            return resumed
        }
        if let nextUp = try await client.getNextUp(seriesId: series.id, limit: 1).first {
            return nextUp
        }
        if let unwatched = try await client.getItems(
            parentId: series.id,
            includeTypes: [.episode],
            sortBy: "ParentIndexNumber,IndexNumber",
            limit: 1,
            isPlayed: false
        ).items.first {
            return unwatched
        }
        return try await client.getEpisodes(seriesId: series.id).first
    }

    private static func candidate(
        item: BaseItemDto,
        connection: ServerConnection,
        names: [String],
        rank: Int
    ) -> Candidate {
        Candidate(
            entity: SashimiMediaEntity(
                item: item,
                serverID: connection.id,
                serverName: connection.name
            ),
            searchableNames: names,
            itemRank: rank,
            serverRank: connection.rank
        )
    }

    private static func isNewer(_ candidate: BaseItemDto, than current: BaseItemDto) -> Bool {
        let candidateDate = parseDate(candidate.premiereDate)
        let currentDate = parseDate(current.premiereDate)
        if let candidateDate, let currentDate, candidateDate != currentDate {
            return candidateDate > currentDate
        }
        if candidateDate != nil, currentDate == nil {
            return true
        }
        if candidateDate == nil, currentDate != nil {
            return false
        }

        let candidateSeason = candidate.parentIndexNumber ?? -1
        let currentSeason = current.parentIndexNumber ?? -1
        if candidateSeason != currentSeason {
            return candidateSeason > currentSeason
        }

        let candidateEpisode = candidate.indexNumber ?? -1
        let currentEpisode = current.indexNumber ?? -1
        if candidateEpisode != currentEpisode {
            return candidateEpisode > currentEpisode
        }
        return candidate.name.localizedStandardCompare(current.name) == .orderedDescending
    }

    /// Jellyfin's PremiereDate carries seven fractional digits
    /// (`2026-03-01T20:00:00.0000000Z`), which a default ISO 8601 formatter
    /// rejects (#997). Both styles are values Foundation caches, so nothing
    /// is allocated per comparison.
    static func parseDate(_ value: String?) -> Date? {
        guard let value else { return nil }
        return (try? fractionalDateStyle.parse(value)) ?? (try? wholeSecondDateStyle.parse(value))
    }

    private static let fractionalDateStyle = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let wholeSecondDateStyle = Date.ISO8601FormatStyle()

    private static func normalize(_ value: String) -> String {
        value
            .folding(
                options: [.diacriticInsensitive, .caseInsensitive],
                locale: Locale(identifier: "en_US_POSIX")
            )
            .filter { $0.isLetter || $0.isNumber }
    }

    private static func serverPreferenceRank(for id: String, savedIndex: Int, session: SashimiIntentSessionState) -> Int {
        if id == session.activeServerID { return 0 }
        if id == session.defaultServerID { return 1 }
        return savedIndex + 2
    }
}
