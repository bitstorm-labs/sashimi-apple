import Foundation

/// Loads the channel list and resolves a tune-in.
/// A channel plus what it is airing, which is what the card actually shows.
struct ChannelCard: Identifiable, Equatable {
    let channel: VirtualChannel
    let nowPlaying: ChannelNowPlaying?
    let item: BaseItemDto?
    /// What airs next, so the card can say so — the most TV-like piece of
    /// information the server already sends and the UI was throwing away.
    let nextItem: BaseItemDto?

    var id: String { channel.id }
    var isOffAir: Bool { nowPlaying == nil }

    /// How far through the current programme a viewer would be joining.
    var progress: Double {
        guard let now = nowPlaying else { return 0 }
        let total = now.endUtc.timeIntervalSince(now.startUtc)
        guard total > 0 else { return 0 }
        return min(1, max(0, now.startPositionSeconds / total))
    }

    var endsAt: Date? { nowPlaying?.endUtc }

    var minutesRemaining: Int {
        guard let now = nowPlaying else { return 0 }
        return max(0, Int(now.endUtc.timeIntervalSinceNow / 60))
    }

    /// Time left rendered against a supplied instant, so a view driving a clock
    /// can re-render it every second without re-fetching anything.
    func timeRemaining(at date: Date) -> String {
        guard let end = nowPlaying?.endUtc else { return "" }
        let seconds = max(0, Int(end.timeIntervalSince(date)))
        if seconds >= 3600 {
            return String(localized: "\(seconds / 3600)h \((seconds % 3600) / 60)m left", comment: "time left in the programme now airing")
        }
        if seconds >= 60 { return String(localized: "\(seconds / 60)m left", comment: "time left in the programme now airing") }
        return String(localized: "\(seconds)s left", comment: "time left in the programme now airing")
    }
}

@MainActor
final class ChannelsViewModel: ObservableObject {
    /// Channels with their current programme resolved, for display.
    @Published private(set) var cards: [ChannelCard] = []

    @Published private(set) var channels: [VirtualChannel] = []
    @Published private(set) var isLoading = false
    @Published private(set) var loadFailed = false

    /// Off-air channels stay in the list; a channel that is off air now will be
    /// back on later, and hiding it would make the list flicker in and out
    /// across the day.
    @Published private(set) var offAirChannelIDs: Set<String> = []

    private let client: JellyfinClient
    /// The active server's capabilities: no SashimiTV on Plex.
    private let capabilities: @MainActor () -> ServerCapabilities

    init(client: JellyfinClient? = nil,
         capabilities: @escaping @MainActor () -> ServerCapabilities = { SessionManager.shared.activeCapabilities }) {
        self.client = client ?? JellyfinClient.shared
        self.capabilities = capabilities
    }

    /// A server without SashimiTV (Plex) has no channels: empty, no request,
    /// and not a failure.
    func load() async {
        guard capabilities().channels else {
            channels = []
            cards = []
            loadFailed = false
            return
        }
        isLoading = true
        loadFailed = false
        defer { isLoading = false }

        do {
            channels = try await client.getVirtualChannels()
            await loadCards()
        } catch {
            // An unreachable server is different from a server with no plugin:
            // the client returns [] for the latter, so an error here is real and
            // should not be shown as "you have no channels".
            loadFailed = true
            channels = []
            cards = []
        }
    }

    /// Resolve what each channel is airing so the row can show it.
    ///
    /// Done per channel rather than in one call because a channel that is off
    /// air, or whose current item has since been deleted, must not stop the rest
    /// of the row from rendering.
    private func loadCards() async {
        var built: [ChannelCard] = []
        for channel in channels {
            let now = try? await client.getChannelNowPlaying(channelId: channel.id)
            if now == nil { offAirChannelIDs.insert(channel.id) } else { offAirChannelIDs.remove(channel.id) }
            var item: BaseItemDto?
            var next: BaseItemDto?
            if let now {
                item = try? await client.getItem(itemId: now.itemId)
                if let nextID = now.nextItemId {
                    next = try? await client.getItem(itemId: nextID)
                }
            }
            built.append(ChannelCard(channel: channel, nowPlaying: now, item: item, nextItem: next))
        }
        cards = built
    }

    /// Resolve what to play for a channel.
    ///
    /// Returns the item to open and the context that makes playback ephemeral,
    /// or `nil` when the channel is off air.
    func tuneIn(to channel: VirtualChannel) async -> (itemID: String, context: ChannelPlaybackContext)? {
        do {
            guard let now = try await client.getChannelNowPlaying(channelId: channel.id) else {
                offAirChannelIDs.insert(channel.id)
                return nil
            }

            offAirChannelIDs.remove(channel.id)
            return (
                now.itemId,
                ChannelPlaybackContext(channelID: channel.id, now: now)
            )
        } catch {
            return nil
        }
    }
}
