import Foundation
import AVKit
import AVFoundation
import Combine
import MediaPlayer
import os

extension Notification.Name {
    static let playbackDidEnd = Notification.Name("playbackDidEnd")
}

struct AudioTrackOption: Identifiable, Hashable {
    let id: String
    /// The track's own name. Track selection matches on it, so it never
    /// changes to tell tracks apart; `menuLabel` does that (#808).
    let displayName: String
    let languageCode: String?
    let index: Int
    /// What the Audio pickers show: `displayName`, plus Title, codec or
    /// channels when another track has the same name (see `AudioTrackLabels`).
    private(set) var menuLabel: String

    init(id: String, displayName: String, languageCode: String?, index: Int, menuLabel: String? = nil) {
        self.id = id
        self.displayName = displayName
        self.languageCode = languageCode
        self.index = index
        self.menuLabel = menuLabel ?? displayName
    }

    func withMenuLabel(_ label: String) -> AudioTrackOption {
        var copy = self
        copy.menuLabel = label
        return copy
    }
}

struct SubtitleTrackOption: Identifiable, Hashable {
    let id: String
    let displayName: String
    let languageCode: String?
    let index: Int
    let isOffOption: Bool
    let isExternal: Bool

    init(id: String, displayName: String, languageCode: String?, index: Int, isOffOption: Bool, isExternal: Bool = false) {
        self.id = id
        self.displayName = displayName
        self.languageCode = languageCode
        self.index = index
        self.isOffOption = isOffOption
        self.isExternal = isExternal
    }
}

extension PlayerViewModel {
    struct PendingPlaybackEnd {
        let itemID: String
        let attempt: Int
    }
    struct PlaybackGeneration {
        let itemID: String
        let attempt: Int
    }
}

@MainActor
final class PlayerViewModel: ObservableObject {
    typealias RecoverySetup = @MainActor (BaseItemDto, Int?, Int?, Bool) async throws -> Void

    let serverID: String?
    /// Who the server was signed in as when this player opened: what is
    /// watched here is theirs.
    let userID: String?
    let playbackReporter: any PlayerPlaybackReporting

    /// Set when this player was opened by tuning to a channel rather than by
    /// picking an item. Its presence is what makes playback ephemeral.
    ///
    /// Mutable because it advances with the channel: when a programme ends, the
    /// next one carries its own offset, boundary and successor.
    var channelContext: ChannelPlaybackContext? {
        didSet { updateKeepsScreenAwake() }
    }

    /// A channel is live TV: the screen stays on for as long as one is being
    /// watched, INCLUDING the Up Next breaks between programmes. AVKit only
    /// holds off the screensaver while video plays, so a long break let it
    /// start, and the next programme then played its audio under it. Off when
    /// the channel is paused, so a forgotten pause still lets the TV rest.
    /// Also on while an engine (mpv) plays: it draws to a Metal layer, which,
    /// unlike AVPlayer, does nothing to hold off the screensaver.
    @Published private(set) var keepsScreenAwake = false

    /// The engine is playing (not paused, ended, failed or gone). Set from
    /// its state sink; reset whenever `engine` changes.
    var engineIsPlaying = false {
        didSet { if engineIsPlaying != oldValue { updateKeepsScreenAwake() } }
    }

    private func updateKeepsScreenAwake() {
        let awake = (channelContext != nil && stationPausedAt == nil) || engineIsPlaying
        if keepsScreenAwake != awake { keepsScreenAwake = awake }
    }
    let recoverySetup: RecoverySetup?

    init(
        serverID: String? = nil,
        client: (any MediaServerClient)? = nil,
        reportDelivery: PlaybackReportDelivery? = nil,
        navigationClient: (any PlayerEpisodeNavigationClient)? = nil,
        reporter: (any PlayerPlaybackReporting)? = nil,
        transitionLoader: (any PlayerTransitionLoader)? = nil,
        recoverySetup: RecoverySetup? = nil,
        channelContext: ChannelPlaybackContext? = nil
    ) {
        self.serverID = serverID
        let resolvedServerID = serverID ?? SessionManager.shared.activeServerId
        userID = SessionManager.shared.servers.first { $0.id == resolvedServerID }?.userId
        self.channelContext = channelContext
        keepsScreenAwake = channelContext != nil
        let resolvedClient: any MediaServerClient = client
            ?? resolvedServerID.flatMap { SessionManager.shared.makeMediaClient(for: $0) }
            // A known server must never fall back to the mutable shared client:
            // that client may currently point at a different saved server.
            // An unconfigured client fails visibly and lets the durable report
            // queue retry once the selected server can be restored.
            ?? (resolvedServerID == nil ? JellyfinClient.shared : JellyfinClient.unavailable())
        // Channel viewing writes no watch state. Substituting the reporter is
        // deliberate rather than guarding each call: suppression that lives in
        // the type cannot be forgotten at a call site added later.
        self.playbackReporter = reporter
            ?? (channelContext != nil
                ? ChannelPlaybackReporter()
                : PlaybackSessionReporter(
                    serverID: resolvedServerID,
                    userID: userID,
                    client: resolvedClient,
                    delivery: reportDelivery
                ))
        self.client = resolvedClient
        self.navigationClient = navigationClient ?? resolvedClient
        self.transitionLoader = transitionLoader
        self.recoverySetup = recoverySetup
    }

    @Published var player: AVPlayer?
    /// The non-AVPlayer engine playing the item (mpv). Nil = the AVPlayer
    /// path. Every clock read goes through `+PlaybackClock`.
    @Published var engine: (any PlaybackEngine)? {
        didSet {
            guard engine !== oldValue else { return }
            engineLastKnownTime = nil
            engineSeekTarget = nil
            engineIsPlaying = false
            engineClockCancellable = engine?.statePublisher
                .sink { [weak self] state in self?.followEngineClock(state) }
        }
    }
    /// The engine's last reported position. Its `time` is nil while it
    /// seeks; with no target known, a report or rebuild in that window uses
    /// this, never 0.
    var engineLastKnownTime: Double?
    /// Where the seek under way is going (`seekEngine(to:)`). It goes with its
    /// engine: a failure, a stop and the next title all retire that.
    var engineSeekTarget: EngineSeekTarget?
    var engineClockCancellable: AnyCancellable?
    /// The engine's clock feeding segment detection (`setupSegmentTracking`).
    var engineTickCancellable: AnyCancellable?
    /// The engine's state feeding `engineStateChanged`.
    var engineStateCancellable: AnyCancellable?
    /// Which engine plays the item. Follows `engine`, so it can never
    /// disagree with it.
    var activeEngineKind: PlaybackEngineKind { engine?.kind ?? .avFoundation }
    /// Injectable for tests: builds the engine `setupPlayer` chose.
    var makePlaybackEngine: @MainActor (PlaybackEngineKind) -> (any PlaybackEngine)? = PlaybackEngineFactory.makeEngine
    /// Injectable for tests: downloads a sideloaded subtitle for the engine
    /// and returns the local file (`EngineSubtitleFiles`).
    var fetchEngineSubtitle: @Sendable (URLRequest) async -> URL? = { await EngineSubtitleFiles.fetch($0) }
    /// Whether this build links libmpv (the tvOS app).
    var mpvAvailable: Bool = PlaybackEngineFactory.isMPVAvailable
    /// Injectable for tests: whether the connected display plays Dolby Vision.
    var displaySupportsDolbyVision: () -> Bool = { DeviceMediaCompatibility.deviceSupportsDolbyVision }
    /// The stream `logAndPlay` hands the engine, resolved by `setupPlayer`.
    var pendingEngineURL: (url: URL, headers: [String: String])?
    /// The engine's last `didEnd`, so only its rising edge ends the item.
    var engineDidEnd = false
    /// Whether this load's `phase=engine-media` line has been written.
    var engineMediaLogged = false
    /// Whether this load's engine has listed its tracks and the session's
    /// picks were applied to it (`+EngineTracks`).
    var engineTrackPicksApplied = false
    /// External subtitle stream indexes added to this load's engine, in the
    /// order added: the engine numbers external tracks in that order.
    var engineAddedSubtitleStreams: [Int] = []
    /// The local file each of those was added with (mpv's `external-filename`).
    var engineAddedSubtitleURLs: [String: Int] = [:]
    /// The engine's last reported audio and subtitle track ids and subtitle
    /// count, so menu ticks follow only a change.
    var engineLastTrackSelection: EngineTrackSelectionSnapshot?
    /// A subtitle the transcode carries (Plex's WebVTT rendition) waiting
    /// for the engine to list it (`+EngineTracks`).
    var engineInStreamSubtitle: SubtitleTrackOption?
    /// Test seam: sees every diagnostic line `diag` writes.
    var diagObserver: ((PlayerDiagnostics.Stage, [String]) -> Void)?
    /// The segment an engine was just told to skip past. Its ticks can still
    /// land inside the segment until mpv applies the seek; those must not
    /// skip it again. Cleared by the first tick outside it.
    var engineSkippedSegmentID: String?
    /// mpv's failures this play: retry once or fall back to AVPlayer
    /// (`+EngineFallback`). Reset by `loadMedia`.
    var engineFallback = EngineFallbackPolicy()
    /// No first frame by then falls back. Injectable for tests.
    var engineStartDeadline: TimeInterval = EngineFallbackPolicy.startDeadline
    var engineStartDeadlineTask: Task<Void, Never>?
    /// How long an engine fallback waits for a running transition to
    /// finish before giving up (`fallBack(from:trigger:generation:)`).
    var engineFallbackTransitionTimeout: Duration = .seconds(10)
    /// The engine attempt's start clock: its first reported time (the
    /// deadline is met once it advances) and when it last began playing.
    var engineAttemptClock = EngineAttemptClock()
    /// Injectable for tests: the wall clock `engineFallback` counts play by.
    var engineNow: () -> Date = Date.init
    /// Asks the TV for the playing title's range and frame rate on mpv. Set
    /// by the mpv screen, which is built after the load has started: the
    /// plan in force is handed over on arrival. Tests inject a recorder.
    var displayCriteria: (any DisplayCriteriaApplying)? {
        didSet {
            guard displayCriteria !== oldValue, displayCriteriaRequested else { return }
            displayCriteria?.apply(displayCriteriaPlan)
        }
    }
    /// The plan the last mpv load asked for; meaningful while requested.
    var displayCriteriaPlan: DisplayCriteriaPlan?
    /// An mpv load asked the TV for a mode that has not been let go of.
    var displayCriteriaRequested = false
    /// The engine went for a rebuild: the next load replaces the plan, or
    /// (AVPlayer) clears it, so the TV never drops to its default between.
    var displayCriteriaClearDeferred = false
    /// Why this play left mpv, nil while it has not. A screen that shows
    /// the engine follows `engine` / `player`; this is for diagnostics.
    @Published var lastEngineFallbackReason: String?
    @Published var isPlayerReady = false
    @Published var isLoading = true
    @Published var error: Error?
    @Published var currentItem: BaseItemDto?
    @Published var errorMessage: String?
    @Published var audioTracks: [AudioTrackOption] = []
    @Published var selectedAudioTrackId: String?
    @Published var subtitleTracks: [SubtitleTrackOption] = []
    @Published var selectedSubtitleTrackId: String?
    @Published var subtitleManager = SubtitleManager()
    @Published var playbackEnded = false

    /// Canonical current/previous/next state shared by both player surfaces.
    /// The compatibility accessors below keep existing callers source
    /// compatible while views observe this single published state.
    @Published var transitionState = PlayerTransitionState.empty

    /// The full-screen Up Next card for the episode that just ended (nil
    /// while playing). See `PlayerViewModel+UpNext`.
    @Published var episodeUpNext: EpisodeUpNext?
    /// The playing episode's season, in order, for the mpv Episodes menu.
    /// Filled by `loadSeasonEpisodes()` (in `+EpisodeNavigation`, which is
    /// why the setter is not private).
    @Published var seasonEpisodes: [BaseItemDto] = []
    /// The speed picked in any player's Speed menu (all of them go through
    /// `setPlaybackSpeed`), for the rest of this player: a rebuilt stream, a
    /// retry, a fallback or the next episode starts at it (as a view-mode
    /// pick does).
    @Published var sessionPlaybackSpeed: Float = 1
    /// Items that played to their end in this presentation, in order, each
    /// once. Downloads act on it (Delete after watching) once the player goes.
    @Published var finishedItemIDs: [String] = []
    /// Set by the iOS player: in Picture in Picture there is no full-screen
    /// card to show, so Auto-play starts the next episode straight away.
    var isPictureInPictureActive = false
    var upNextCountdownTask: Task<Void, Never>?
    var upNextLookupTask: Task<Void, Never>?
    /// Injectable for tests: the countdown's clock and its wait.
    var upNextNow: () -> Date = { Date() }
    var upNextSleep: @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds(max(0, $0))) }
    /// What time it is for a channel, by its server.
    var stationTime = StationTime()

    var nextEpisode: BaseItemDto? { transitionState.nextEpisode }
    var previousEpisode: BaseItemDto? { transitionState.previousEpisode }

    /// The outgoing play session's stopped report, sent without waiting when
    /// a rebuild replaces the session (`endOutgoingSessionForRebuild`).
    var outgoingSessionEndTask: Task<Void, Never>?

    /// An in-stream subtitle rendition waiting for its item's readyToPlay
    /// (`applyPendingInStreamSubtitle`).
    var pendingInStreamSubtitle: PendingInStreamSubtitle?

    /// Bumped whenever the player is rebuilt against a different asset, so
    /// views can refresh track menus that would otherwise describe the old one.
    @Published var tracksVersion = 0
    /// Re-entrancy guard for end-of-playback handling (see handlePlaybackEnded).
    var isHandlingEnd = false
    var pendingPlaybackEnd: PendingPlaybackEnd?
    var isChangingQuality = false
    var playbackAttemptItemID: String?
    var sameItemPlaybackAttempts = Set<Int>()
    /// Resume position still waiting to be applied once the item is ready to
    /// play. A pre-ready seek is silently dropped for HLS/transcode streams
    /// (no seekable range yet), so we re-seek from the status observer.
    ///
    /// While it is set it IS the viewer's position: the item's own clock still
    /// reads zero, so every report and teardown path prefers it (#593). It is
    /// cleared when the resume seek lands, not when it is issued.
    var pendingResumeTicks: Int64 = 0 {
        didSet { resumeSeekIssued = false }
    }
    /// The resume seek for `pendingResumeTicks` has been issued and has not
    /// completed. Stops a repeated `.readyToPlay` issuing it twice.
    var resumeSeekIssued = false
    @Published var resumePositionTicks: Int64 = 0
    @Published var selectedQuality: QualityOption = .auto
    /// The bitrate cap the current stream was requested with (the tier's, a
    /// Settings cap, or Auto's measured/default cap). Drives the quality label
    /// and is where Auto's step-down starts from.
    @Published var activeBitrateCap: Int?
    /// The current stream's Auto cap was an unmeasured default, so a
    /// measurement landing later may raise it (#631).
    var activeCapIsUnmeasuredDefault = false
    /// Waits for a measurement to land under a stream started on a default.
    var bandwidthUpgradeTask: Task<Void, Never>?
    /// The one upward rebuild this player session allows has run.
    var bandwidthUpgradeDone = false
    /// Follows the network under the current stream (`+NetworkChange`).
    var networkFollowTask: Task<Void, Never>?
    /// How often the network is looked at, and how long a change must last
    /// before a stream follows it. Injectable for tests.
    var networkPollInterval: Duration = .seconds(2)
    var networkSettleTime: Duration = .seconds(10)
    /// What the server was asked for to get the current stream, besides its
    /// cap (`activeBitrateCap`).
    var activeStreamShape = StreamShape()
    /// A stream change the viewer didn't ask for, and how to undo it. Reset
    /// per item in loadMedia.
    var automaticSwitch = AutomaticSwitch()
    /// The AirPlay receiver the video is on, if any (`+AirPlay`).
    var receiver = ReceiverPlayback()
    var airPlay = AirPlayWatch()
    /// The attempt whose player was last told to play, from its position.
    var startedAttempt: Int?
    /// The audio option on AVPlayer that this app knows about: the one the
    /// item started on, or the last one selected. Another one means a pick in
    /// Apple's own Audio tab (`notePlayerAudioSelection`).
    var knownAudioOption: Int?
    /// When the last stall/error recovery began. An upward rebuild waits out
    /// a quiet period after it.
    var lastRecoveryAt: Date?
    /// A brief player message: "Switching to 480p · 4 Mbps…" while a quality
    /// change rebuilds, "Lowering quality for your connection" after a
    /// bandwidth step-down. Shown by both player surfaces.
    @Published var playbackNotice: String?
    var playbackNoticeTask: Task<Void, Never>?
    /// tvOS: this view model's play/pause and skip handlers are on
    /// `MPRemoteCommandCenter` for the engine (AVPlayerViewController
    /// installs its own for AVPlayer, but nothing does for mpv), so the
    /// iPhone Remote, Control Center and a TV remote over HDMI reach it.
    var engineRemoteCommandsInstalled = false
    @Published var streamInfo: StreamInfo?
    /// What the line under the clock is made from (`+PlayingQuality`).
    @Published var playingStream = PlayingStream()

    /// How playback is actually being delivered, per the server's session —
    /// shown as a chip in the player's top info bar when controls are visible.
    struct StreamInfo: Equatable {
        enum Method: Equatable {
            case directPlay
            case directStream   // container remux / audio conversion; video copied
            case transcode
        }

        let method: Method
        /// Transcode target, e.g. "H264 8 Mbps" (nil unless transcoding). Not
        /// the resolution: the line under the clock has it (`PlayingBadges`).
        let detail: String?
        /// Human-readable primary transcode reason, e.g. "bitrate limit"
        let reason: String?

        var label: String {
            // Viewer-facing wording: "Direct Play" vs "Direct Stream" is server
            // plumbing — both deliver the identical video bits, so both read
            // "Original". Only a transcode changes the picture: "Converted".
            switch method {
            case .directPlay: return String(localized: "Original")
            case .directStream: return String(localized: "Original")
            case .transcode: return String(localized: "Converted")
            }
        }
    }

    // Track when playback actually started (for quick-exit protection)
    var playbackStartDate: Date?
    var isOfflinePlayback = false

    // MARK: Recovery (official-client error fallback)

    /// How many same-quality recovery rebuilds this item has burned. Two max —
    /// first forces a transcode (fresh session at the current position, video
    /// copy still allowed), the second additionally disallows video and audio
    /// stream copy (a genuine re-encode, the last resort). Mirrors jellyfin-web's
    /// onPlaybackError escalation. Reset per item in loadMedia.
    var recoveryAttempts = 0
    /// Bandwidth step-downs taken this item (see PlaybackRecoveryPlan). They
    /// don't spend the rebuild budget: each one lowers the bitrate, so they
    /// end at the 720 kbps floor. Reset per item in loadMedia.
    var qualityStepDowns = 0
    /// Whether the server may copy the audio stream. Cleared by the
    /// last-resort recovery (#806) and kept off for the rest of the item, so
    /// a quality switch does not bring back a copy that could not play.
    /// Reset per item in loadMedia.
    var audioStreamCopyAllowed = true
    /// The lower tier in force came from a stall step-down while the viewer
    /// was on Auto, so adaptive Auto may take it back up (see
    /// PlaybackSelection.sustainedUpgrade). Reset per item in loadMedia.
    var autoSteppedDown = false
    /// Last automatic quality change (a step-down or an upgrade), and the
    /// last upgrade, for the adaptive cool-down. Reset per item.
    var lastAdaptiveChangeAt: Date?
    var lastAdaptiveUpgradeAt: Date?
    /// Upgrades this item that stalled straight back down; each doubles the
    /// cool-down. Reset per item.
    var failedAdaptiveUpgrades = 0
    /// The current stream copies the file's video, so its access-log readings
    /// measure the link and are remembered (see
    /// PlaybackSelection.readingsMeasureLink). Set per stream in setupPlayer.
    var readingsMeasureLink = true
    /// When the current stream's player was made. One that was ever on a
    /// metered network since is not remembered as the Wi-Fi's rate.
    var streamStartedAt = Date()
    /// This item's readings, remembered or not: during a re-encode only they
    /// say anything about the stream that is playing. Reset per item.
    var itemSustainedReadings: [Int] = []
    /// An adaptive upgrade decision or rebuild is in flight.
    var adaptiveUpgradeInFlight = false
    /// Re-entrancy guard: a failed item can fire status + error-log + stall
    /// notifications for the same underlying failure in one runloop.
    var isRecovering = false
    /// Pending stall watchdog — armed on a stall notification, cancelled when
    /// playback recovers on its own or the player is torn down.
    var stallWatchdogTask: Task<Void, Never>?
    /// A watchdog stood down because the viewer paused (#592). It is re-armed
    /// when playback is asked to resume, so a stream that was stalled before
    /// the pause and is still stalled after it is still recovered.
    var stallWatchdogAwaitingResume = false
    /// When the load in flight last made progress (a response arrived). The
    /// load deadline measures from here, not from the start (#594).
    var lastLoadProgress = Date()
    /// How long a load may go without progress before it is abandoned.
    var loadStallBudget: TimeInterval = PlaybackLoadPolicy.stallBudget
    var navigationTask: Task<Void, Never>?

    /// Whether the error/stall fallback can still fire for this item.
    var canAttemptRecovery: Bool {
        !transitionState.isTransitioning && !isRecovering && !isOfflinePlayback && currentItem != nil
            && (recoveryDecision(isStall: false) != .giveUp || receiverStep(isStall: false) != nil)
    }

    /// Subtitles that came down with a download. Injected by the iOS player,
    /// because the download store lives in the app target and this view model
    /// is shared. Empty for online playback.
    var offlineSubtitles: [OfflineSubtitle] = []
    /// Scrubbing pictures that came down with it; nil for online playback.
    var offlinePictures: OfflinePictures?
    /// Episode navigation for local-file playback: previous / next among the
    /// downloads, so a downloaded episode rolls into the next downloaded one.
    /// Injected by the iOS player (the download store lives in the app
    /// target); nil keeps local playback without episode navigation.
    var offlineEpisodeSource: (any OfflineEpisodeSource)?
    /// This play of the loaded item, on this device only: tells two plays of
    /// a download apart.
    var playID = UUID().uuidString

    // Media source info for subtitle/audio selection
    var currentMediaSource: MediaSourceInfo?
    /// The audio and subtitle streams the current stream was requested with
    /// (#590). Nil for offline playback and before the first request.
    var activeTrackRequest: StreamTrackRequest?
    /// Set while a rebuild takes an in-stream subtitle away, so the request
    /// tells a server that stores picks (Plex) to store "none".
    var clearsStoredSubtitle = false

    /// The subtitle track the session wants, described by content rather
    /// than stream index (indexes are not stable across media sources).
    /// Once set, subtitles stay on across quality changes and episode
    /// transitions until explicitly turned off (disableSubtitles/stop).
    typealias SubtitlePreference = PlaybackTrackMemory.Subtitle
    var sessionSubtitlePreference: SubtitlePreference?

    /// The audio track the viewer picked in the player this session.
    ///
    /// Matched by language and display name rather than raw index, for the same
    /// reason subtitles are: a rebuilt player (quality change) or the next
    /// episode is a different asset whose option ordering need not match.
    /// Without this, a manual pick was silently reverted to the default track
    /// on every quality change and every episode -- while the menu kept the
    /// checkmark on the track that was no longer playing.
    typealias AudioPreference = PlaybackTrackMemory.Audio
    var sessionAudioPreference: AudioPreference?

    /// Where the session's picks go when the player is torn down (leaving
    /// the app, closing the player), so reopening the item restores them.
    var trackMemory = PlaybackTrackMemory.shared
    /// Remembered picks are restored once, for the item the player opened on.
    /// After that the session's own picks carry across episodes, so a pick
    /// undone in this player is not brought back by the next episode (#818).
    var hasRestoredRememberedTracks = false

    // Server-side play session: sent with playback reports so the server can
    // correlate them, and used to stop the session's transcode when playback
    // is torn down or rebuilt.
    var playSessionId: String?

    /// Play method reported to the server — keeps the dashboard honest now
    /// that explicit quality picks force transcodes.
    var currentPlayMethod: String {
        currentMediaSource?.transcodingUrl != nil ? "Transcode" : "DirectStream"
    }

    // Skip intro/credits
    @Published var segments: [MediaSegmentDto] = []
    @Published var currentSegment: MediaSegmentDto?
    @Published var showingSkipButton = false

    var segmentObserver: Any?
    var progressReportTask: Task<Void, Never>?
    var subtitleLoadTask: Task<Void, Never>?
    var teardownTask: Task<Void, Never>?
    var statusObserver: NSKeyValueObservation?
    var errorObserver: NSKeyValueObservation?
    var rateObserver: NSKeyValueObservation?
    var endObserver: NSObjectProtocol?
    /// AVPlayerItem error/access log observers — see observeItemLogs.
    var itemErrorLogObserver: NSObjectProtocol?
    var itemAccessLogObserver: NSObjectProtocol?
    /// Time-jump / stall / failed-to-end observers, kept together because they
    /// share a lifetime with the current player item.
    var stallObservers: [NSObjectProtocol] = []
    /// Last stall count already reported, so a climbing counter is logged once
    /// per new stall instead of on every access-log entry.
    var lastReportedStallCount = 0
    /// Serves the current item's rewritten master playlist (tvOS HDR
    /// stream-copy only, #449). `AVAssetResourceLoader` holds its delegate
    /// weakly, so it lives here for as long as the asset it feeds.
    var hlsPlaylistLoader: HLSPlaylistResourceLoader?
    /// The server this player talks to: a scoped `JellyfinClient` for a
    /// Jellyfin server (exactly as before the seam), the server's `PlexClient`
    /// for a Plex server.
    let client: any MediaServerClient
    /// The Jellyfin client, for what only Jellyfin has (SashimiTV stations);
    /// nil on Plex.
    var jellyfinClient: JellyfinClient? { client as? JellyfinClient }
    let navigationClient: any PlayerEpisodeNavigationClient
    let transitionLoader: (any PlayerTransitionLoader)?
    let playbackSettings = PlaybackSettings.shared

    func setCurrentItem(_ item: BaseItemDto?) {
        currentItem = item
        transitionState.currentItem = item
        restoreRememberedTracks(for: item)
    }

    /// Track-memory keys for this player's server (Plex ids repeat across
    /// servers; Jellyfin keys are the bare ids, as before).
    func trackMemoryKey(_ itemID: String) -> String {
        PlaybackTrackMemory.key(itemID: itemID, serverID: trackMemoryServerID, kind: client.kind)
    }

    func trackMemorySeriesKey(_ seriesID: String) -> String {
        PlaybackTrackMemory.seriesKey(seriesID: seriesID, serverID: trackMemoryServerID, kind: client.kind)
    }

    private var trackMemoryServerID: String? {
        (client as? PlexClient)?.serverID ?? serverID ?? SessionManager.shared.activeServerId
    }

    /// A player opened on an item the viewer left earlier (switched apps,
    /// closed the player), or on another episode of that series, starts from
    /// the picks made then, before the stream is requested: an image
    /// subtitle is burned in again and the audio stream is asked for,
    /// instead of falling back to the Settings language.
    /// Picks already made in this player win.
    private func restoreRememberedTracks(for item: BaseItemDto?) {
        guard let item, !hasRestoredRememberedTracks else { return }
        hasRestoredRememberedTracks = true
        guard sessionSubtitlePreference == nil, sessionAudioPreference == nil,
              let remembered = trackMemory.recall(
                key: trackMemoryKey(item.id), seriesKey: item.seriesId.map(trackMemorySeriesKey)
              ) else { return }
        sessionSubtitlePreference = remembered.subtitle
        sessionAudioPreference = remembered.audio
    }

    func resetTransitionState(for item: BaseItemDto?) {
        clearEpisodeUpNext()
        transitionState = PlayerTransitionState(
            currentItem: item,
            previousEpisode: nil,
            nextEpisode: nil,
            lookupStatus: item?.type == .episode ? .loading : .notApplicable,
            endCard: nil,
            isTransitioning: transitionState.isTransitioning
        )
    }

    // MARK: - Diagnostics

    /// Identifies THIS view model instance in the log.
    ///
    /// The production restart loop (transcode starts, client abandons it ~1s
    /// later, a different transcode starts) has two very different causes that
    /// are indistinguishable server-side: one view model loading twice, or two
    /// view models each loading once (SwiftUI recreating the player view).
    /// Tagging every line with the instance is what tells them apart.
    nonisolated let sessionTag = String(UUID().uuidString.prefix(8))
    /// This view model's own handlers on the shared remote command center.
    nonisolated let remoteCommandRegistration = RemoteCommandRegistration()

    /// Incremented by every path that builds a player (loadMedia,
    /// changeQuality). Two `load.begin` lines with the same `vm` and different
    /// `attempt` values mean this instance was asked to load twice.
    var playbackAttempt = 0

    // MARK: - Stations

    @Published var stationBanner: StationBanner?
    @Published var upNext: UpNext?
    @Published var stationMark: StationMark?
    var stationPausedAt: Date? {
        didSet { updateKeepsScreenAwake() }
    }
    var secondsBehindLive: TimeInterval = 0
    var stations: [VirtualChannel] = []

    deinit {
        PlayerDiagnostics.event(.deinitialized, [
            PlayerDiagnostics.field("vm", sessionTag),
            PlayerDiagnostics.field("reason", PlayerDiagnostics.TeardownReason.deallocated.rawValue)
        ])
        progressReportTask?.cancel()
        subtitleLoadTask?.cancel()
        navigationTask?.cancel()
        upNextCountdownTask?.cancel()
        upNextLookupTask?.cancel()
        cleanupRemoteCommands()
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }
        // The diagnostics observers are block-based, so they outlive this
        // object unless they are removed explicitly — same contract as
        // endObserver above.
        if let itemErrorLogObserver {
            NotificationCenter.default.removeObserver(itemErrorLogObserver)
        }
        if let itemAccessLogObserver {
            NotificationCenter.default.removeObserver(itemAccessLogObserver)
        }
        for observer in stallObservers {
            NotificationCenter.default.removeObserver(observer)
        }
    }
}

enum PlayerError: LocalizedError {
    case noMediaSource
    case noStreamURL
    case noPlayableEpisode(String)
    case sourceNotPlayable
    /// The load went `PlaybackLoadPolicy.stallBudget` without progress.
    case loadTimedOut(serverReachable: Bool)

    var errorDescription: String? {
        switch self {
        case .loadTimedOut(let serverReachable):
            return serverReachable
                ? String(localized: "The server is taking too long to respond. Try again in a moment.")
                : String(localized: "Can't reach the server. Check your connection and try again.")
        case .noMediaSource:
            return String(localized: "No playable media source found")
        case .noStreamURL:
            return String(localized: "Could not generate stream URL")
        case .noPlayableEpisode(let name):
            return String(localized: "Couldn't find an episode of \"\(name)\" to play")
        case .sourceNotPlayable:
            return String(localized: "This video can't be played on this device with the current playback settings")
        }
    }
}
