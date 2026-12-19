import Foundation

/// One channel tune at a time, from Home's SashimiTV row or the Guide.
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
        /// The programme was found but could not be fetched.
        case failed
        /// Another tune was already under way; this press is ignored.
        case busy
    }

    /// The channel being tuned, for the card's spinner.
    @Published private(set) var tuningChannelID: String?

    /// `resolve` finds what the channel airs now, `item` fetches it.
    func tune(
        channelID: String,
        resolve: () async -> (itemID: String, context: ChannelPlaybackContext)?,
        item: (String) async throws -> BaseItemDto
    ) async -> Outcome {
        guard tuningChannelID == nil else { return .busy }
        tuningChannelID = channelID
        defer { tuningChannelID = nil }
        guard let now = await resolve() else { return .offAir }
        do {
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
