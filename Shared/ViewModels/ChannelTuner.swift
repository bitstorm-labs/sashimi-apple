import Foundation

/// One channel tune at a time, from Home's SashimiTV row, the Guide or a
/// reminder.
///
/// Tuning takes two round trips (what is on now, then the item), and nothing
/// marked one as under way: a second Select press during them started a
/// second tune that replaced the player the first had just opened, and a
/// failed item fetch did nothing at all.
@MainActor
final class ChannelTuner: ObservableObject {
    enum Outcome: Equatable {
        case tuned(TunedChannel)
        /// Nothing airs on the channel now.
        case offAir
        /// The server did not answer, or the programme could not be fetched.
        case failed
        /// Another tune was already under way; this press is ignored.
        case busy
    }

    /// The channel being tuned, for the card's spinner.
    @Published private(set) var tuningChannelID: String?

    /// Opens what the channel airs now, by the server's answer. Asked at the
    /// moment of tuning: a card or a guide may have been on screen for a while.
    func tune(to channelID: String, client: JellyfinClient = .shared) async -> Outcome {
        await tune(
            channelID: channelID,
            resolve: {
                guard let now = try await client.getChannelNowPlaying(channelId: channelID) else { return nil }
                return (now.itemId, ChannelPlaybackContext(channelID: channelID, now: now))
            },
            item: { try await client.getItem(itemId: $0) }
        )
    }

    /// `resolve` finds what the channel airs now, `item` fetches it.
    func tune(
        channelID: String,
        resolve: () async throws -> (itemID: String, context: ChannelPlaybackContext)?,
        item: (String) async throws -> BaseItemDto
    ) async -> Outcome {
        guard tuningChannelID == nil else { return .busy }
        tuningChannelID = channelID
        defer { tuningChannelID = nil }
        do {
            guard let now = try await resolve() else { return .offAir }
            return .tuned(TunedChannel(item: try await item(now.itemID), context: now.context))
        } catch {
            return .failed
        }
    }

    /// The toast for a programme that could not be opened.
    static func failureMessage(channelName: String) -> String {
        String(localized: "Couldn't tune to \(channelName). Try again.")
    }
}
