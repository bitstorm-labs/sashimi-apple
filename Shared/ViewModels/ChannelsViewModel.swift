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
    /// The server's clock, as of `nowPlaying`.
    var clock = ServerClock()

    var id: String { channel.id }
    var isOffAir: Bool { nowPlaying == nil }

    /// How far through the current programme a viewer would be joining.
    var progress: Double {
        guard let now = nowPlaying else { return 0 }
        let total = now.endUtc.timeIntervalSince(now.startUtc)
        guard total > 0 else { return 0 }
        return min(1, max(0, now.startPositionSeconds / total))
    }

    /// When the programme ends, by the device's clock: what the minutes left
    /// and the next refresh are counted with.
    var endsAt: Date? { nowPlaying.map { clock.deviceTime(at: $0.endUtc) } }

    /// Time left rendered against a supplied instant, so a view driving a clock
    /// can re-render it every second without re-fetching anything.
    func timeRemaining(at date: Date) -> String {
        guard let end = endsAt else { return "" }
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
    /// The first load is over, whatever came of it.
    @Published private(set) var hasLoaded = false

    private let client: JellyfinClient
    /// The active server's capabilities: no SashimiTV on Plex.
    private let capabilities: @MainActor () -> ServerCapabilities
    private let deviceNow: @Sendable () -> Date
    private let reminders: StationReminders
    /// The server's clock, as of the last answer that told the time.
    private var clock = ServerClock()

    init(client: JellyfinClient? = nil,
         capabilities: @escaping @MainActor () -> ServerCapabilities = { SessionManager.shared.activeCapabilities },
         reminders: StationReminders? = nil,
         deviceNow: @escaping @Sendable () -> Date = { Date() }) {
        self.client = client ?? JellyfinClient.shared
        self.reminders = reminders ?? .shared
        self.deviceNow = deviceNow
        self.capabilities = capabilities
    }

    /// A server without SashimiTV (Plex) has no channels: empty, no request,
    /// and not a failure.
    func load() async {
        defer { hasLoaded = true }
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
        let client = self.client
        let deviceNow = self.deviceNow
        let previous = Dictionary(cards.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        // Channels are independent, so ask for them together (up to three
        // requests each) and keep the server's order.
        let built = await withTaskGroup(of: (Int, ChannelCard).self) { group in
            for (index, channel) in channels.enumerated() {
                group.addTask {
                    (index, await Self.card(for: channel, using: client, previous: previous[channel.id], deviceNow: deviceNow))
                }
            }
            var results: [(Int, ChannelCard)] = []
            for await result in group { results.append(result) }
            return results.sorted { $0.0 < $1.0 }.map(\.1)
        }
        if let told = built.first(where: { $0.nowPlaying?.serverTime != nil }) {
            clock = told.clock
            reminders.follow(clock)
        }
        // A channel in a break doesn't say what time it is; another one does.
        cards = built.map { card in
            guard card.nowPlaying?.isBreak == true else { return card }
            var card = card
            card.clock = clock
            return card
        }
    }

    /// A request that failed is not "off air": the row keeps what it last
    /// showed for that channel rather than flipping it to off air on a blip.
    nonisolated private static func card(
        for channel: VirtualChannel,
        using client: JellyfinClient,
        previous: ChannelCard?,
        deviceNow: @Sendable () -> Date
    ) async -> ChannelCard {
        let now: ChannelNowPlaying?
        let askedAt = deviceNow()
        do {
            now = try await client.getChannelNowPlaying(channelId: channel.id)
        } catch {
            return previous ?? ChannelCard(channel: channel, nowPlaying: nil, item: nil, nextItem: nil)
        }
        guard let now else {
            return ChannelCard(channel: channel, nowPlaying: nil, item: nil, nextItem: nil)
        }
        let answeredAt = deviceNow()
        let clock = now.serverTime.map { ServerClock(serverTime: $0, askedAt: askedAt, answeredAt: answeredAt) } ?? ServerClock()
        let nextID = now.nextItemId
        async let item = try? client.getItem(itemId: now.itemId)
        async let next: BaseItemDto? = {
            guard let nextID else { return nil }
            return try? await client.getItem(itemId: nextID)
        }()
        return ChannelCard(channel: channel, nowPlaying: now, item: await item, nextItem: await next, clock: clock)
    }

    /// Resolve what to play for a channel.
    ///
    /// Returns the item to open and the context that makes playback ephemeral,
    /// or `nil` when the channel is off air.
    func tuneIn(to channel: VirtualChannel) async -> (itemID: String, context: ChannelPlaybackContext)? {
        do {
            guard let now = try await client.getChannelNowPlaying(channelId: channel.id) else {
                return nil
            }

            return (
                now.itemId,
                ChannelPlaybackContext(channelID: channel.id, now: now)
            )
        } catch {
            return nil
        }
    }

    /// Resolve what a tapped card is airing and fetch it, ready to present.
    ///
    /// Resolved at the moment of tapping rather than from the card: the row may
    /// have been on screen for a while, and a channel moves on whether or not
    /// anyone is looking at it. A channel that went off air in between reloads
    /// the row, so it tells the truth rather than appearing to do nothing.
    func tunedChannel(for card: ChannelCard) async -> TunedChannel? {
        guard let tuned = await tuneIn(to: card.channel) else {
            await load()
            return nil
        }
        guard let item = try? await client.getItem(itemId: tuned.itemID) else { return nil }
        return TunedChannel(item: item, context: tuned.context)
    }

    /// Keep the row honest while Home is on screen until the task is cancelled.
    ///
    /// Wake when the soonest programme actually ends rather than on a fixed
    /// tick — a poll shows a finished programme for up to its whole interval,
    /// and that is exactly the moment someone is looking at it. Five minutes is
    /// only a ceiling, for when nothing ends soon and because the schedule can
    /// be rebuilt underneath us when the library changes.
    func keepCurrent() async {
        while !Task.isCancelled {
            let wait = ChannelRefreshSchedule.wait(untilSoonestOf: cards.compactMap(\.endsAt))
            try? await Task.sleep(nanoseconds: UInt64(wait * Double(NSEC_PER_SEC)))
            guard !Task.isCancelled else { break }
            await load()
        }
    }
}
