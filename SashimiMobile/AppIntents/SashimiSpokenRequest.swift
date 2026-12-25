import Foundation

/// A spoken term, read for the intents: what to search for and what to play.
///
/// Many titles start with a command in their own language (“Abre los ojos”,
/// “Spiel mir das Lied vom Tod”). So when words of the app's language were cut
/// from the term, the servers are asked first whether the whole phrase is in a
/// title (#1029), and then the phrase without its command. Without such words,
/// English included, nothing is asked here.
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
        if let phrase = playback.localPhrase {
            if await isInATitle(phrase.spoken, in: session) {
                return SashimiSpokenRequest(
                    query: phrase.spoken,
                    playback: SashimiPlaybackRequest(knownTitle: phrase.spoken, plays: false, localPhrase: phrase),
                    opensSingleResult: false
                )
            }
            if let title = phrase.widerTitle, await isInATitle(title, in: session) {
                return SashimiSpokenRequest(
                    query: title,
                    playback: SashimiPlaybackRequest(
                        knownTitle: title, plays: phrase.command == .play, localPhrase: phrase
                    ),
                    opensSingleResult: phrase.command == .open
                )
            }
        }
        return SashimiSpokenRequest(
            query: SashimiMediaSearchQuery.normalizedTerm(term),
            playback: playback,
            opensSingleResult: SashimiMediaSearchQuery.isExplicitOpenRequest(term)
        )
    }

    private static func isInATitle(_ spoken: String, in session: SashimiIntentSessionState) async -> Bool {
        await session.search(query: spoken).results.contains { isPart(spoken, of: $0.item.name) }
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
    static func target(for request: SashimiPlaybackRequest) async throws -> SashimiMediaEntity? {
        let resolution = await resolve(request: request)
        try Task.checkCancellation()
        if let entity = resolution.matches.first { return entity }
        if request.localPhrase != nil, !resolution.noServerAnswered { return nil }
        throw resolution.emptyReason(for: request.selection)
    }
}
