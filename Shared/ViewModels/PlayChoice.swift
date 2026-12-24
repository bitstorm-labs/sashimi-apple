import Foundation

/// What a series' or season's Play button plays. The button is on the page
/// before that is known, so it keeps its place and the first focus (#1166).
enum PlayChoice<Target: Equatable>: Equatable {
    case finding
    case found(Target)
    /// Looked, and there are no episodes.
    case nothing
    /// The look didn't get through. Pressing Play looks again.
    case failed

    var target: Target? {
        if case .found(let target) = self { return target }
        return nil
    }

    /// Whether the page has a Play button.
    var offersPlay: Bool { self != .nothing }

    /// Looking again: what was found may be watched by now. A page without a
    /// Play button gets one only when there is something to play.
    var lookingAgain: PlayChoice { offersPlay ? .finding : self }
}

extension PlayChoice where Target == BaseItemDto {
    /// A series' next episode: Next Up's, otherwise the first unwatched one,
    /// specials last. Once all are watched it starts over at the first regular
    /// one, as on Roku and Android. `seasonID` keeps it to one season.
    static func nextEpisode(
        of seriesID: String, seasons: [BaseItemDto], seasonID: String? = nil, client: any MediaLibraryClient
    ) async -> PlayChoice {
        do {
            let nextUp = try await client.getNextUp(limit: 50)
            if let next = nextUp.first(where: { $0.seriesId == seriesID && (seasonID == nil || $0.seasonId == seasonID) }) {
                return .found(next)
            }
            var watched: [BaseItemDto] = []
            for season in seasons.filter({ seasonID == nil || $0.id == seasonID }).specialsLast {
                let episodes = try await client.getEpisodes(seriesId: seriesID, seasonId: season.id)
                if let unwatched = episodes.first(where: { !($0.userData?.played ?? false) }) { return .found(unwatched) }
                watched += episodes
            }
            guard let first = watched.first(where: { !$0.isSpecial }) ?? watched.first else { return .nothing }
            return .found(first)
        } catch {
            return .failed
        }
    }
}

/// A press on Play. Made before the episode is known, it waits for it.
struct PlayPress: Equatable {
    enum Outcome<Target: Equatable>: Equatable {
        case wait
        case play(Target)
        /// The last look failed: look again, then settle.
        case lookAgain
        /// Nothing to play: what to tell the viewer.
        case tell(String)
    }

    private(set) var isWaiting = false

    mutating func press<Target>(_ choice: PlayChoice<Target>) -> Outcome<Target> {
        isWaiting = true
        return choice == .failed ? .lookAgain : settle(choice)
    }

    /// For every change of the choice: ends the wait of an earlier press.
    mutating func settle<Target>(_ choice: PlayChoice<Target>) -> Outcome<Target> {
        guard isWaiting, choice != .finding else { return .wait }
        isWaiting = false
        switch choice {
        case .found(let target): return .play(target)
        case .failed: return .tell(String(localized: "Failed to load episodes"))
        case .nothing, .finding: return .tell(String(localized: "Nothing to play here."))
        }
    }

    /// The viewer has moved on: nothing may start on its own any more.
    mutating func cancel() { isWaiting = false }
}
