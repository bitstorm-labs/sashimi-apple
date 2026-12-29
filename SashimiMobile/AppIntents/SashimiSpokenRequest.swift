import Foundation

/// A spoken term, read for the intents: what to search for and what to play.
///
/// Titles hold the same words as commands (“Abre los ojos”, “Auf und ab”). So
/// when words of the app's language were cut from the term, the servers are
/// asked which of the longer readings is a title, and the longest one wins
/// (#1029). Without such words, English included, nothing is asked here.
struct SashimiSpokenRequest: Sendable {
    let query: String
    let playback: SashimiPlaybackRequest
    /// Whether the term asks to open a title, so a single match opens.
    let opensSingleResult: Bool

    /// Whether the app's language asked for a next or newest episode. A title
    /// lookup can't answer with the show: the caller would play another episode.
    var asksForAnEpisode: Bool {
        playback.localPhrase != nil && [.upNext, .newestEpisode].contains(playback.selection)
    }

    static func read(_ term: String, in session: SashimiIntentSessionState) async -> SashimiSpokenRequest {
        let playback = SashimiPlaybackRequest(rawTerm: term)
        if let phrase = playback.localPhrase, let reading = await longestTitle(in: phrase, session: session) {
            return SashimiSpokenRequest(
                query: reading.title,
                playback: SashimiPlaybackRequest(reading, of: phrase),
                opensSingleResult: reading.opens
            )
        }
        return SashimiSpokenRequest(
            query: SashimiMediaSearchQuery.normalizedTerm(term),
            playback: playback,
            opensSingleResult: SashimiMediaSearchQuery.isExplicitOpenRequest(term)
        )
    }

    /// The first of the phrase's longer readings whose title a server has. All
    /// are looked up at once, so a slow server is waited for once.
    private static func longestTitle(
        in phrase: SashimiSpokenPhrase,
        session: SashimiIntentSessionState
    ) async -> SashimiSpokenPhrase.Reading? {
        let found = await withTaskGroup(of: (String, [String]).self) { group in
            for title in Set(phrase.longerReadings.map(\.title)) {
                group.addTask { (title, await session.search(query: title).results.map(\.item.name)) }
            }
            return await group.reduce(into: [:]) { $0[$1.0] = $1.1 }
        }
        return phrase.longerReadings.first { reading in
            let names = found[reading.title] ?? []
            // What plays needs the exact name anyway. The rest can be part of
            // a title: people type and say half of one.
            return reading.plays
                ? SashimiMediaPlaybackResolver.titleMatches(query: reading.title, names: names)
                : names.contains { isPart(reading.title, of: $0) }
        }
    }

    /// Whether `spoken` stands in `title`, from the start of a word. Checked
    /// here because a server's search can be fuzzy.
    static func isPart(_ spoken: String, of title: String) -> Bool {
        let spoken = words(spoken)
        return !spoken.isEmpty && " \(words(title))".contains(" \(spoken)")
    }

    /// Without case and accents, and with one space for any punctuation.
    private static func words(_ value: String) -> String {
        let folded = value.folding(
            options: [.diacriticInsensitive, .caseInsensitive],
            locale: Locale(identifier: "en_US_POSIX")
        )
        return folded.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: " ")
    }
}

extension SashimiMediaPlaybackResolver {
    /// What `request` plays or opens, or nil when it is better searched for:
    /// words of the app's language were cut from the phrase, and no title is
    /// called what is left. Throws why there is nothing otherwise.
    /// The request answered with it is the whole phrase's when that is a title.
    static func target(
        for request: SashimiPlaybackRequest
    ) async throws -> (entity: SashimiMediaEntity, request: SashimiPlaybackRequest)? {
        let resolution = await resolve(request: request)
        try Task.checkCancellation()
        if let entity = resolution.matches.first {
            return (entity, resolution.wholeTitleRequest ?? request)
        }
        if request.localPhrase != nil, !resolution.noServerAnswered { return nil }
        throw resolution.emptyReason(for: request.selection)
    }
}
