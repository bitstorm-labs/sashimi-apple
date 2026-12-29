import Combine
import Foundation
import os
import SwiftData
import UIKit

// swiftlint:disable type_body_length file_length
// DownloadManager coordinates background downloads, URLSession delegate, and SwiftData persistence:
// a large but cohesive type; splitting it would require a risky refactor of the URLSession delegate wiring.

@MainActor
final class DownloadManager: NSObject, ObservableObject, OfflinePositionKeeping {
    static let shared = DownloadManager()

    nonisolated private static let sessionIdentifier = "com.mondominator.sashimi.mobile.downloads"
    private static let handedOverKey = "downloadPositionsHandedOver"
    /// The attempts whose files the last launch still waited for.
    private static let undeliveredKey = "downloadUndeliveredAttempts"

    /// recordID -> shown fraction (0...0.99), or negative when there is
    /// neither a Content-Length nor anything to estimate a total from.
    @Published var activeDownloads: [String: Double] = [:]
    /// recordID -> bytes, total (exact or estimated), speed and time left.
    /// Republished with `activeDownloads` on the progress timer.
    @Published private(set) var progressDetails: [String: DownloadProgressDetail] = [:]
    @Published var stateVersion: Int = 0 { // bumped on any download state change
        didSet {
            refreshFailedCount()
            refreshSubtitlesWaiting()
        }
    }
    /// How the downloads list opened this launch (`DownloadStoreLoader`);
    /// the Downloads screen explains anything but `.none`.
    @Published var storeRecovery: DownloadStoreLoader.Recovery = .none
    @Published var downloadSpeed: String = "" // human-readable bandwidth
    /// Failed downloads, for the iPad rail's badge. Recounted on each state
    /// change rather than fetched by the rail's body on every redraw.
    @Published private(set) var failedCount = 0
    /// Downloads whose subtitles are on the server and will be fetched on the
    /// next Wi-Fi connection, by record ID (see `refreshSubtitlesWaiting`).
    @Published private(set) var subtitlesWaitingForWiFi: Set<String> = []

    // swiftlint:disable:next implicitly_unwrapped_optional
    private var backgroundSession: URLSession!
    private var backgroundCompletionHandler: (() -> Void)?
    /// The session has delivered everything it woke the app for.
    private var backgroundEventsDelivered = false
    private(set) var modelContainer: ModelContainer?
    private var cachedContext: ModelContext?

    private func downloadKey(itemId: String, serverID: String?) -> String {
        DownloadRecordKey.make(itemId: itemId, serverID: serverID)
    }

    // Pending image/subtitle downloads (non-background, fire-and-forget)
    private var pendingAssetTasks: [String: [Task<Void, Never>]] = [:]

    let persistence = DownloadPersistence()
    private let logger = Logger(subsystem: "com.mondominator.sashimi", category: "DownloadManager")

    #if DEBUG
    /// Tests only: stands in for the saved servers and their tokens; a nil
    /// answer is a server that is signed out.
    var signInForTesting: ((_ serverID: String?) -> (server: ServerConfig, token: String)?)?
    /// Tests only: stands in for the Plex account signed in on this device.
    var plexPassForTesting: PlexPass?
    #endif

    private struct ServerDownloadContext {
        let server: ServerConfig
        let token: String

        /// Made when it is needed: a Plex server's brings a client along.
        @MainActor var source: any DownloadSource {
            switch server.kind {
            case .jellyfin: return JellyfinDownloadSource(server: server, token: token)
            case .plex:
                let client = SessionManager.shared.makeMediaClient(for: server.id) as? PlexClient
                    ?? SessionManager.makePlexClient(config: server, token: token)
                #if DEBUG
                if let pass = DownloadManager.shared.plexPassForTesting { return PlexDownloadSource(client: client) { pass } }
                #endif
                return PlexDownloadSource(client: client) { try await PlexPass.ofViewer(client.accountUUID) }
            }
        }
    }

    /// Everything needed to build a download's request, from the item when
    /// it is queued or from its stored record afterwards: a retry or a
    /// relaunch needs no network to queue it again.
    private struct DownloadJob {
        let itemId: String
        let serverID: String?
        var quality: DownloadQuality
        /// Original was confirmed playable on this device (or downgraded).
        var originalVerified = false
        /// What the server said to ask for, if it had to be asked.
        var request: URLRequest?
        var askedAt: Date?
        let itemType: ItemType?
        let runTimeTicks: Int64?
        let seriesId: String?

        init(item: BaseItemDto, quality: DownloadQuality, serverID: String?) {
            itemId = item.id
            self.serverID = serverID
            self.quality = quality
            itemType = item.type
            runTimeTicks = item.runTimeTicks
            seriesId = item.seriesId
        }

        init(record: DownloadedItem) {
            itemId = record.itemId
            serverID = record.serverID
            quality = record.downloadQuality
            itemType = record.itemType
            runTimeTicks = record.runTimeTicks
            seriesId = record.seriesId
        }
    }

    /// A download handed to the background session.
    private struct ScheduledTask {
        let recordID: String
        let host: String
        let task: URLSessionTask
    }

    /// Downloads whose artwork and subtitles are being fetched, so two passes
    /// can't fetch (and record) the same files twice.
    private var assetClaims: [String: UUID] = [:]
    /// Downloads whose server answered 404 for the title. Not asked again this
    /// launch, and never saved: a reverse proxy answers 404 by itself while
    /// the server restarts, which must not settle a whole library.
    private var goneThisLaunch: Set<String> = []
    /// Downloads whose server had no poster for them when asked this launch.
    private var posterlessThisLaunch: Set<String> = []
    /// By server ID, a saved token the server has refused: until another one
    /// is saved, that server counts as signed out (`serverSession`).
    private var refusedTokens: [String: String] = [:]
    /// By download key, the token a refused download was last put back in the
    /// queue for: each token does that once (`downloadRefused`).
    private var requeuedForToken: [String: String] = [:]
    /// By server ID, a saved token the server refused when asked about a
    /// download. Asked again on every pass: it may be back by then.
    private var refusedWhenAsked: [String: String] = [:]
    /// Servers whose queued downloads wait for the user to sign in.
    @Published private(set) var serversToSignInTo: Set<String> = []
    /// Downloads the server was asked to prepare a second time.
    private var preparedAgain: Set<String> = []
    /// When the server was last asked whether a download is allowed. Not
    /// saved: after a relaunch it is asked again.
    private var allowedAt: [String: Date] = [:]
    /// Downloads whose chapters and pictures are being fetched, and those not
    /// to be asked about again this launch.
    private var timelineTasks: [String: Task<Void, Never>] = [:]
    private var timelinesAskedThisLaunch: Set<String> = []
    private(set) var isBackfillingAssets = false
    private var backfillAssetsAgain = false
    /// Servers `backfillAssets` couldn't reach in this pass: not asked for the
    /// pictures of every other download too.
    private var outOfReachThisPass: Set<String> = []

    private struct ImageDownload {
        let request: URLRequest?
        let destination: URL
        let itemID: String
        let serverID: String
        let keyPath: String
        let fileName: String

        var isPoster: Bool { destination.lastPathComponent != "backdrop.jpg" }
    }

    /// Queued downloads with no task yet, in queue order: being handed over,
    /// or (Original only) waiting for the server to answer the check.
    private var pendingJobs: [String: DownloadJob] = [:]
    private var pendingOrder: [String] = []
    /// Pending downloads the server is being asked about.
    private var askingServer: Set<String> = []
    /// By server ID, the last round of questions that one was asked.
    private var lastRound: [String?: Task<Void, Never>] = [:]
    /// taskIdentifier -> the download it runs.
    private var scheduledTasks: [Int: ScheduledTask] = [:]
    /// What each scheduled download's row last showed (see recomputeSchedule).
    private var appliedSlots: [String: DownloadTaskSlot] = [:]
    /// Artwork and subtitles are fetched one download at a time.
    private var assetChain: Task<Void, Never>?
    /// Failed downloads already queued again once by the recovery sweep.
    nonisolated static let recoveredKey = "downloadInterruptionRecovered"

    var queuedCount: Int {
        pendingJobs.count + appliedSlots.values.filter { $0 == .queued }.count
    }

    // Progress throttling
    private var pendingProgress: [String: Double] = [:]
    // recordID -> (written, expected) bytes, for the global progress ring.
    // Not published: activeDownloads republishes on the same timer.
    private var byteCounts: [String: (written: Int64, expected: Int64)] = [:]
    private var lastProgressSave: [String: Date] = [:]
    private var progressTimer: Timer?

    // Smoothed speed per record, sampled on the progress timer.
    private var speedTrackers: [String: DownloadSpeedTracker] = [:]
    /// What each record's size estimate is derived from; mirrored in
    /// UserDefaults (DownloadEstimateStore) so it survives a relaunch.
    private var estimateInputs: [String: DownloadEstimateInput] = [:]

    // In-memory preparing state (items waiting for first bytes from server)
    @Published var preparingItems: Set<String> = []

    // Toast notification
    @Published var toastMessage: String? { didSet { toastID += 1 } }
    /// Tells the same message twice in a row apart.
    private(set) var toastID = 0

    /// Automatic retries of failed downloads (see DownloadRetryPolicy).
    let retryStore = DownloadRetryStore()
    private var retryTimer: Task<Void, Never>?
    /// Retries started but not yet back in the queue, so overlapping
    /// evaluations don't start one twice.
    private var retriesInFlight: Set<String> = []
    private var cancellables: Set<AnyCancellable> = []
    /// Set once the relaunch reconciliation has run; queue work waits for it
    /// so a task iOS still holds is never handed over a second time.
    private var hasReconciled = false
    /// The network the downloads last acted on: a change counts once it has
    /// settled (`downloadStatusPublisher`). Nil until the first change.
    private(set) var settledNetwork: DownloadNetworkStatus?

    override private init() {
        super.init()

        let config = URLSessionConfiguration.background(withIdentifier: Self.sessionIdentifier)
        config.sessionSendsLaunchEvents = true
        config.isDiscretionary = false
        // Stays true: "Download over Cellular" is applied to each request
        // (DownloadNetworkPolicy), and false here would override it.
        config.allowsCellularAccess = true
        // The whole queue is handed to the session up front; this is what
        // makes nsurlsessiond run it a couple at a time (see
        // DownloadQueuePolicy.maxConcurrentDownloads).
        config.httpMaximumConnectionsPerHost = DownloadQueuePolicy.maxConcurrentDownloads
        backgroundSession = URLSession(configuration: config, delegate: self, delegateQueue: nil)

        // Reconnect any in-flight downloads from previous launch
        reconnectTasks()

        NetworkMonitor.shared.downloadStatusPublisher
            .dropFirst()
            .sink { [weak self] status in
                self?.settledNetwork = status
                self?.downloadConditionsChanged()
            }
            .store(in: &cancellables)
        // Not dropFirst: the app may launch on cellular, or signed out.
        NetworkMonitor.shared.downloadStatusPublisher
            .sink { [weak self] _ in self?.refreshSubtitlesWaiting() }
            .store(in: &cancellables)
        SessionManager.shared.offlinePositions = self
        // @Published emits before the property is stored, hence the hop.
        Publishers.CombineLatest(SessionManager.shared.$servers, SessionManager.shared.$isAuthenticated)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.sessionChanged() }
            .store(in: &cancellables)
        // Signing out by hand and removing a server take its entry out of
        // this list; an expired session keeps it. Only servers seen here and
        // then gone: never a guess made from a list that hasn't loaded.
        SessionManager.shared.$servers
            .map { Set($0.map(\.id)) }
            .scan((previous: Set<String>(), current: Set<String>())) { (previous: $0.current, current: $1) }
            .sink { [weak self] change in
                for serverID in change.previous.subtracting(change.current) {
                    Task { await self?.removeUnfinishedDownloads(of: serverID) }
                }
            }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in self?.appBecameActive() }
            .store(in: &cancellables)
        // What waited for the player. It lets go of the screen's Now Playing
        // card a moment after this.
        NotificationCenter.default.publisher(for: .playbackDidStop)
            .debounce(for: .seconds(2), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in Task { await self?.backfillAssets() } }
            .store(in: &cancellables)
    }

    private func sessionChanged() {
        refreshSubtitlesWaiting()
        // What waited for a sign-in goes on.
        if !pendingJobs.isEmpty { handOffPending() }
    }

    private func appBecameActive() {
        fillRebuiltMetadata()
        guard hasReconciled else { return }
        Task {
            await saveEmbeddedSubtitles()
            await clearPreparedVideos()
        }
        resumeFailedDownloads(inForeground: true)
        handOffPending()
    }

    /// Failed downloads start again by themselves, where trying again can
    /// help and the network rules allow it. Only the foreground gives those
    /// out of retries another try; a background launch must not spend it.
    private func resumeFailedDownloads(inForeground: Bool) {
        recoverInterruptedFailures()
        if inForeground { retryStore.rearmExhausted(canRetry: { serverContext(for: $0.serverID) != nil }) }
        evaluateRetries()
    }

    func setModelContainer(_ container: ModelContainer) {
        self.modelContainer = container
        // The container's own main context, i.e. the one the views' @Query
        // observes. A separate ModelContext(container) here meant a newly
        // queued record reached the Downloads list only if and when SwiftData
        // merged that sibling context's save into the main one; an insert
        // into the observed context itself needs no merge.
        self.cachedContext = container.mainContext
        persistence.setModelContainer(container)
        rebuildListIfReset()
        noteOwnersOnce()
    }

    // MARK: - Rebuilding the list after a store reset (#989)

    /// A store that was set aside leaves the files on disk and the list
    /// empty: put a record back for each finished download. Pending until it
    /// has run against a real store (never into this launch's in-memory one,
    /// which would be lost), so a launch that dies first tries again.
    private func rebuildListIfReset() {
        // Files that came in for the lost list go into their folders first.
        landIncoming()
        // The request is written by DownloadStoreLoader the moment it sets
        // a store aside, so a launch whose fresh store also failed to open
        // still leaves it for the next one.
        let defaults = UserDefaults.standard
        guard DownloadLibraryRebuilder.shouldRebuild(recovery: storeRecovery, defaults: defaults),
              let context = mainContext else { return }
        let created = DownloadLibraryRebuilder.rebuild(
            knownServerIDs: SessionManager.shared.servers.map(\.id),
            in: context
        )
        defaults.removeObject(forKey: DownloadLibraryRebuilder.pendingKey)
        // What was unfinished went with the old store.
        DownloadOwner.clearAll()
        logger.info("Rebuilt \(created.count, privacy: .public) downloads from the files on disk")
        stateVersion += 1
        fillRebuiltMetadata()
    }

    private var isFillingMetadata = false

    /// Names and details for rebuilt records, from their servers, once online.
    private func fillRebuiltMetadata() {
        guard !isFillingMetadata, NetworkMonitor.shared.isConnected, let context = mainContext,
              !(UserDefaults.standard.stringArray(forKey: DownloadLibraryRebuilder.needsMetadataKey) ?? []).isEmpty
        else { return }
        isFillingMetadata = true
        Task { [weak self] in
            await DownloadLibraryRebuilder.fillMetadata(in: context) { serverID, itemId in
                guard let self else { throw JellyfinError.notConfigured }
                return try await self.source(for: serverID).item(itemId)
            }
            self?.isFillingMetadata = false
            self?.stateVersion += 1
        }
    }

    /// The main-actor context for reads and for the writes the UI must see
    /// at once (new and deleted records).
    private var mainContext: ModelContext? {
        cachedContext
    }

    func setBackgroundCompletionHandler(_ handler: @escaping () -> Void) {
        backgroundEventsDelivered = false
        backgroundCompletionHandler = handler
    }

    /// iOS may suspend the app as soon as the handler runs, so not before
    /// every file the session handed over is in its place.
    private func finishBackgroundEvents() {
        guard backgroundEventsDelivered, hasReconciled else { return }
        landIncoming()
        backgroundCompletionHandler?()
        backgroundCompletionHandler = nil
    }

    // MARK: - Progress Timer

    private func startProgressTimer() {
        guard progressTimer == nil else { return }
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.publishProgress()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        progressTimer = timer
    }

    private func stopProgressTimer() {
        progressTimer?.invalidate()
        progressTimer = nil
    }

    private func publishProgress() {
        guard !pendingProgress.isEmpty else { return }
        let now = Date().timeIntervalSinceReferenceDate
        var details: [String: DownloadProgressDetail] = [:]
        var fractions: [String: Double] = [:]
        for key in pendingProgress.keys {
            speedTrackers[key, default: DownloadSpeedTracker()]
                .record(totalBytes: byteCounts[key]?.written ?? 0, at: now)
            let detail = progressDetail(for: key)
            details[key] = detail
            fractions[key] = detail.display.fraction ?? -1
        }
        progressDetails = details
        activeDownloads = fractions

        // Combined across everything running at once.
        let rates = details.values.compactMap(\.bytesPerSecond)
        let speed = rates.isEmpty ? "" : DownloadProgressText.speed(rates.reduce(0, +))
        if downloadSpeed != speed { downloadSpeed = speed }
    }

    /// Bytes, total and speed for one in-flight download. The total is the
    /// server's Content-Length when it sent one, else the estimate.
    private func progressDetail(for key: String) -> DownloadProgressDetail {
        let bytes = byteCounts[key]
        return DownloadProgressDetail.make(
            receivedBytes: bytes?.written ?? 0,
            exactTotalBytes: bytes?.expected,
            estimatedTotalBytes: estimateInput(for: key).flatMap(DownloadSizeEstimate.expectedBytes(for:)),
            bytesPerSecond: speedTrackers[key]?.bytesPerSecond
        )
    }

    private func estimateInput(for key: String) -> DownloadEstimateInput? {
        if let cached = estimateInputs[key] { return cached }
        // After a relaunch: the task kept running, the memory didn't.
        guard let stored = DownloadEstimateStore.input(recordID: key) else { return nil }
        estimateInputs[key] = stored
        return stored
    }

    private func updateEstimateInput(for key: String, _ change: (inout DownloadEstimateInput) -> Void) {
        var input = estimateInput(for: key) ?? DownloadEstimateInput()
        change(&input)
        estimateInputs[key] = input
        DownloadEstimateStore.set(input, recordID: key)
    }

    /// The source's bitrates, from playback info that is fetched anyway (the
    /// Original compatibility check, the subtitle list): the server caps a
    /// transcode's video at the source's, and an Original is the source.
    private func noteSource(_ source: MediaSourceInfo, for key: String) {
        let video = source.mediaStreams?.first { $0.type == "Video" }?.bitRate
        guard source.bitrate != nil || video != nil else { return }
        updateEstimateInput(for: key) { input in
            input.sourceBitrate = source.bitrate ?? input.sourceBitrate
            input.sourceVideoBitrate = video ?? input.sourceVideoBitrate
        }
    }

    private func forgetEstimate(for key: String) {
        estimateInputs.removeValue(forKey: key)
        DownloadEstimateStore.forget(recordID: key)
    }

    /// Drops every piece of in-flight progress state for a record.
    private func clearProgress(for key: String) {
        pendingProgress.removeValue(forKey: key)
        byteCounts.removeValue(forKey: key)
        activeDownloads.removeValue(forKey: key)
        progressDetails.removeValue(forKey: key)
        speedTrackers.removeValue(forKey: key)
        preparingItems.remove(key)
        lastProgressSave.removeValue(forKey: key)
    }

    // MARK: - Public API

    /// Count and overall progress for the global download indicator.
    var activitySnapshot: DownloadActivitySnapshot {
        let active = activeDownloads.reduce(into: [String: DownloadItemProgress]()) { result, entry in
            // The shown total, so an estimated-size download counts toward
            // the ring the same way an exact one does.
            let display = progressDetails[entry.key]?.display
            result[entry.key] = DownloadItemProgress(
                fraction: entry.value,
                bytesWritten: display?.receivedBytes ?? 0,
                bytesExpected: display?.totalBytes ?? 0
            )
        }
        return DownloadActivitySnapshot(active: active, preparingKeys: preparingItems, queuedCount: queuedCount)
    }

    /// Hidden download buttons aren't enough: Keep Next and the bulk menus
    /// come here too.
    private func canDownload(from serverID: String?) -> Bool {
        SessionManager.shared.capabilities(forServerID: serverID).downloads
    }

    /// Whether this device holds any download, from any server, in any state.
    var hasSavedDownloads: Bool {
        _ = stateVersion
        guard let context = mainContext else { return false }
        return ((try? context.fetchCount(FetchDescriptor<DownloadedItem>())) ?? 0) > 0
    }

    /// A new download (the user's, or keep-next's). Starts with a clean
    /// automatic-retry count. `originalCheck` is the answer the caller already
    /// has from `checkOriginal(itemID:itemType:serverID:)`: without one, an
    /// Original download asks the server before it starts.
    func enqueueDownload(
        item: BaseItemDto,
        quality: DownloadQuality,
        serverID: String? = nil,
        originalCheck: OriginalDownloadCheck? = nil,
        byKeepNext: Bool = false
    ) {
        let resolvedServerID = serverID ?? SessionManager.shared.activeServerId
        guard canDownload(from: resolvedServerID) else { return }
        guard enqueue(item: item, quality: quality, serverID: resolvedServerID, originalCheck: originalCheck) else {
            if !byKeepNext { noteDownloadedByHand([item.id], serverID: resolvedServerID) }
            return
        }
        retryStore.clear(itemId: item.id, serverID: resolvedServerID)
        KeepNextEpisodesStore.shared.noteQueued(
            recordID: downloadKey(itemId: item.id, serverID: resolvedServerID), byKeepNext: byKeepNext)
        // Downloaded again by hand: Keep Next may manage it again.
        if let resolvedServerID { KeepNextEpisodesStore.shared.clearRemoved(itemId: item.id, serverID: resolvedServerID) }
        announceIfWaitingForNetwork(count: 1)
    }

    /// The user asked for these and they are here already, maybe because Keep
    /// Next queued them: they are the user's now, and stay once watched.
    func noteDownloadedByHand(_ itemIds: [String], serverID: String?) {
        let serverID = serverID ?? SessionManager.shared.activeServerId
        for itemId in itemIds {
            guard let record = mainRecord(itemId: itemId, serverID: serverID) else { continue }
            KeepNextEpisodesStore.shared.noteQueued(recordID: record.recordID, byKeepNext: false)
        }
    }

    private func enqueue(
        item: BaseItemDto,
        quality: DownloadQuality,
        serverID: String?,
        originalCheck: OriginalDownloadCheck?
    ) -> Bool {
        guard insertQueuedRecord(item: item, quality: quality, serverID: serverID) else { return false }
        // Known here when the title page loaded them: Wi-Fi may be gone before
        // the server is asked again.
        if let streams = originalCheck?.source?.mediaStreams ?? item.mediaStreams {
            noteSubtitles(in: streams, for: downloadKey(itemId: item.id, serverID: serverID))
        }
        var job = DownloadJob(item: item, quality: quality, serverID: serverID)
        if quality == .original, let originalCheck, originalCheck.isAllowed, originalCheck.itemID == item.id {
            job.originalVerified = true
            if let source = originalCheck.source {
                noteSource(source, for: downloadKey(itemId: item.id, serverID: serverID))
            }
        }
        addPending(job)
        stateVersion += 1
        handOffPending()
        return true
    }

    /// Queued while downloads can't use this network: say so, or a tap on
    /// Download looks like it did nothing.
    private func announceIfWaitingForNetwork(count: Int) {
        let reason = DownloadNetworkPolicy.waitReason(
            allowCellular: DownloadNetworkPolicy.allowsCellular,
            network: .current
        )
        switch reason {
        case .cellular: toastMessage = count == 1 ? String(localized: "Will download on Wi-Fi")
            : String(localized: "\(count) episodes will download on Wi-Fi")
        case .lowDataMode: toastMessage = count == 1 ? String(localized: "Will download when Low Data Mode is off")
            : String(localized: "\(count) episodes will download when Low Data Mode is off")
        case .offline, nil: break
        }
    }

    /// Insert a queued download record on the main actor's context so @Query sees it immediately.
    /// Not for a server that was removed meanwhile: a season may still have
    /// been loading, or Keep Next at work.
    private func insertQueuedRecord(item: BaseItemDto, quality: DownloadQuality, serverID: String?) -> Bool {
        guard let context = mainContext, !isRemoved(serverID) else { return false }
        let itemId = item.id
        let existing = mainRecord(itemId: itemId, serverID: serverID)
        if let existing {
            if existing.status == .completed || existing.status == .downloading
                || existing.status == .preparing || existing.status == .queued {
                return false
            }
            context.delete(existing)
        }
        let record = DownloadedItem(
            itemId: itemId,
            name: item.name,
            itemType: item.type ?? .unknown,
            quality: quality,
            serverID: serverID,
            seriesName: item.seriesName,
            seasonNumber: item.parentIndexNumber,
            episodeNumber: item.indexNumber,
            overview: item.overview,
            runTimeTicks: item.runTimeTicks,
            productionYear: item.productionYear,
            seriesId: item.seriesId,
            seasonId: item.seasonId
        )
        context.insert(record)
        try? context.save()
        DownloadOwner.set(currentUserID(of: serverID), recordID: record.recordID)
        return true
    }

    private func mainRecord(itemId: String, serverID: String?) -> DownloadedItem? {
        // By item id: a store-level lookup, not a read of the whole table.
        guard let context = mainContext,
              let records = try? context.fetch(FetchDescriptor<DownloadedItem>(predicate: #Predicate { $0.itemId == itemId }))
        else { return nil }
        if let serverID {
            if let exact = records.first(where: { $0.itemId == itemId && $0.serverID == serverID }) {
                return exact
            }
            guard serverID == SessionManager.shared.activeServerId,
                  SessionManager.shared.activeCapabilities.downloads,
                  // From before there were other kinds of server.
                  SessionManager.shared.activeServer?.kind != .plex,
                  let legacy = records.first(where: { $0.itemId == itemId && $0.serverID == nil }) else {
                return nil
            }
            // Bind pre-multi-server records to the active server before they
            // are reused. Move their files so the old download remains intact.
            guard (try? DownloadFileManager.migrateItemDirectory(itemId: itemId, to: serverID)) == true else {
                return nil
            }
            legacy.serverID = serverID
            try? context.save()
            // Its record ID changes ("legacy:<id>" to "<server>:<id>"): carry
            // the state kept under the old ID over with it.
            rebindLegacyState(of: legacy, to: serverID)
            return legacy
        }
        return records.first { $0.itemId == itemId && $0.serverID == nil }
            ?? records.first { $0.itemId == itemId }
    }

    /// Moves every piece of per-download state keyed by the legacy record
    /// ID to the server-scoped one.
    private func rebindLegacyState(of record: DownloadedItem, to serverID: String) {
        let itemId = record.itemId
        let old = downloadKey(itemId: itemId, serverID: nil)
        let new = downloadKey(itemId: itemId, serverID: serverID)
        DownloadKeyMigration.rebindLegacy(itemId: itemId, to: serverID)
        retryStore.rebind(itemId: itemId, to: serverID)
        KeepNextEpisodesStore.shared.rebindQueued(from: old, to: new)
        if let input = estimateInputs.removeValue(forKey: old), estimateInputs[new] == nil {
            estimateInputs[new] = input
        }
        // Its task and its place in the queue too, or the finished file
        // would belong to nothing.
        DownloadTaskMap.rebindLegacy(itemId: itemId, to: serverID)
        for (identifier, scheduled) in scheduledTasks where scheduled.recordID == old {
            scheduledTasks[identifier] = ScheduledTask(recordID: new, host: scheduled.host, task: scheduled.task)
        }
        if let job = pendingJobs.removeValue(forKey: old) {
            var moved = DownloadJob(record: record)
            moved.originalVerified = job.originalVerified
            pendingJobs[new] = moved
            pendingOrder = pendingOrder.map { $0 == old ? new : $0 }
        }
    }

    /// A finished download's video is in place: the record says so (on the
    /// main context, so the queue and rows see it at once).
    private func recordCompletion(itemId: String, serverID: String?, videoFileName: String) {
        retryStore.clear(itemId: itemId, serverID: serverID)
        if let context = mainContext {
            DownloadRecordWriter.markCompleted(
                itemId: itemId,
                serverID: serverID,
                videoFileName: videoFileName,
                totalBytes: DownloadFileManager.itemSize(for: itemId, serverID: serverID),
                in: context
            )
            DownloadOwner.set(nil, recordID: downloadKey(itemId: itemId, serverID: serverID))
        }
        // Its artwork or subtitles may have waited for Wi-Fi, or failed. Also
        // in the background, where the app may next be opened offline.
        Task { await backfillAssets() }
        NotificationCenter.default.post(name: .downloadDidComplete, object: nil)
    }

    // MARK: - Finished files (#1141)

    /// Deals with every file the session has handed over (`DownloadIncoming`):
    /// each goes to its download, or away if it belongs to none.
    private func landIncoming() {
        let files = DownloadIncoming.files()
        guard !files.isEmpty, let context = mainContext else { return }
        let entries = Dictionary(DownloadTaskMap.entries().values.map { ($0.attempt, $0) }, uniquingKeysWith: { first, _ in first })
        for file in files {
            guard let entry = entries[file.attempt] else {
                DownloadIncoming.discard(file)
                continue
            }
            if let record = DownloadPersistence.record(itemId: entry.itemId, serverID: entry.serverID, in: context) {
                land(file, for: record)
            } else if storeRecovery == .inMemory || UserDefaults.standard.bool(forKey: DownloadLibraryRebuilder.pendingKey) {
                // Not removed: the list itself couldn't be opened or was lost.
                // The next launch or the rebuild finds the video in its folder.
                _ = try? placeVideo(file, itemId: entry.itemId, serverID: entry.serverID)
                forgetTasks(of: entry.recordID)
            } else {
                forgetTasks(of: entry.recordID)
            }
        }
        recomputeSchedule()
        // Downloads held back for disk space (DownloadDiskBudget) may fit now.
        if !pendingJobs.isEmpty { handOffPending() }
    }

    private func land(_ file: DownloadIncoming.File, for record: DownloadedItem) {
        // A second task's file: the first one's stays.
        guard !record.isComplete, !finishIfVideoIsThere(record) else {
            forgetTasks(of: record.recordID)
            DownloadIncoming.discard(file)
            return
        }
        do {
            finish(record, videoFileName: try placeVideo(file, itemId: record.itemId, serverID: record.serverID))
        } catch {
            forgetTasks(of: record.recordID)
            clearProgress(for: record.recordID)
            appliedSlots.removeValue(forKey: record.recordID)
            markFailed(
                itemId: record.itemId,
                serverID: record.serverID,
                message: String(localized: "File move failed: \(error.localizedDescription)"),
                kind: DownloadRetryPolicy.classify(error: error)
            )
        }
    }

    /// The one place that puts a video in a download's folder, in a single
    /// rename: a video there is always whole. Never over another one.
    private func placeVideo(_ file: DownloadIncoming.File, itemId: String, serverID: String?) throws -> String {
        let folder = DownloadFileManager.itemDirectory(for: itemId, serverID: serverID)
        if let present = DownloadLibraryRebuilder.download(in: folder, serverID: serverID) { return present.videoFileName }
        try DownloadFileManager.createItemDirectory(for: itemId, serverID: serverID)
        let destination = DownloadFileManager.videoPath(for: itemId, container: file.fileExtension, serverID: serverID)
        try FileManager.default.moveItem(at: file.url, to: destination)
        return destination.lastPathComponent
    }

    /// A video in the folder means the download is finished, whatever its
    /// record says: the app may have been killed in between.
    private func finishIfVideoIsThere(_ record: DownloadedItem) -> Bool {
        let folder = DownloadFileManager.itemDirectory(for: record.itemId, serverID: record.serverID)
        guard !record.isComplete,
              let present = DownloadLibraryRebuilder.download(in: folder, serverID: record.serverID) else { return false }
        finish(record, videoFileName: present.videoFileName)
        return true
    }

    /// The video is in place: the record says so, and what else was under
    /// way for this download stops.
    private func finish(_ record: DownloadedItem, videoFileName: String) {
        let key = record.recordID
        recordCompletion(itemId: record.itemId, serverID: record.serverID, videoFileName: videoFileName)
        forgetTasks(of: key)
        removePending(key)
        clearProgress(for: key)
        appliedSlots.removeValue(forKey: key)
        forgetEstimate(for: key)
        preparedAgain.remove(key)
        PlexDownloadEntries.finish(key)
        Task {
            await saveEmbeddedSubtitles()
            await clearPreparedVideos()
        }
    }

    // MARK: - Videos a Plex server prepares (#1221)

    /// The server answers for a video it is still preparing, or no longer has.
    /// While it is at work the task is set up again for later, so that the
    /// video comes in with the app in the background too.
    private func preparedVideoIsMissing(status: Int, taskId: Int, entry: DownloadTaskMap.Entry, sent: URLRequest) async {
        guard isCurrent(taskId, entry) else { return }
        let key = entry.recordID
        var state: PlexDownloadState?
        let kept = PlexDownloadEntries.kept(key)
        if let kept, let source = serverContext(for: entry.serverID)?.source as? PlexDownloadSource {
            state = await withBackgroundTime("prepared-video") { try? await source.client.state(of: kept.entry) }
        }
        guard isCurrent(taskId, entry) else { return }
        let step = kept.map {
            PlexDownloadEntries.step(status: status, state: state, added: $0.added, allowedAt: allowedAt[key])
        } ?? .prepareAgain
        switch step {
        case .askLater(let delay):
            forgetTask(taskId)
            startTask(sent, itemId: entry.itemId, serverID: entry.serverID, after: delay)
            return
        case .giveUp:
            failForGood(taskId, entry: entry, message: String(localized: "The server took too long to prepare this video."))
            return
        case .askAgainWhetherAllowed: break
        case .prepareAgain:
            PlexDownloadEntries.finish(key)
            guard preparedAgain.insert(key).inserted else {
                preparedAgain.remove(key)
                failTask(taskId, entry: entry, message: String(localized: "The server couldn't prepare this video."), kind: .transient)
                return
            }
        }
        forgetTask(taskId)
        requeueInterrupted(itemId: entry.itemId, serverID: entry.serverID)
        recomputeSchedule()
        // In the background too.
        handOffPending()
    }

    /// Trying again wouldn't help, so what the server prepared isn't kept.
    private func failForGood(_ taskId: Int, entry: DownloadTaskMap.Entry, message: String) {
        guard isCurrent(taskId, entry) else { return }
        PlexDownloadEntries.finish(entry.recordID)
        failTask(taskId, entry: entry, message: message, kind: .permanent)
        Task { await clearPreparedVideos() }
    }

    /// A server is about to leave the list, and its token with it: what it
    /// prepared goes now or, if it doesn't answer, when it expires there.
    func willRemoveServer(_ serverID: String) {
        guard let source = serverContext(for: serverID)?.source as? PlexDownloadSource else { return }
        let kept = PlexDownloadEntries.keptIDs.filter { DownloadRecordKey.split($0)?.serverID == serverID }
        let entries = kept.compactMap { PlexDownloadEntries.kept($0)?.entry } + (PlexDownloadEntries.done[serverID] ?? [])
        guard !entries.isEmpty else { return }
        Task {
            await withBackgroundTime("prepared-videos") {
                for entry in entries { try? await source.client.removeDownload(entry) }
            }
        }
    }

    /// Takes what is fetched or no longer wanted off the servers. What one
    /// doesn't answer for waits for the next time.
    private func clearPreparedVideos() async {
        for (serverID, entries) in PlexDownloadEntries.done {
            if isRemoved(serverID) { PlexDownloadEntries.forget(entries, serverID: serverID) }
            guard let source = serverContext(for: serverID)?.source as? PlexDownloadSource else { continue }
            await withBackgroundTime("prepared-videos") {
                for entry in entries {
                    do {
                        try await source.client.removeDownload(entry)
                    } catch PlexError.network, PlexError.unauthorized {
                        return
                    } catch {
                        // Refused: asking again wouldn't change that.
                    }
                    PlexDownloadEntries.forget([entry], serverID: serverID)
                }
            }
        }
    }

    /// The text track inside a finished video goes into a file beside it, like
    /// any other download's subtitles.
    private func saveEmbeddedSubtitles() async {
        for (key, subtitle) in PlexDownloadEntries.subtitles {
            guard let (itemId, serverID) = DownloadRecordKey.split(key),
                  let record = mainRecord(itemId: itemId, serverID: serverID), record.isComplete,
                  let video = record.videoFileURL else { continue }
            let file = DownloadFileManager.subtitlePath(
                for: itemId, index: subtitle.index, language: subtitle.language, serverID: serverID)
            let lines: Result<[EmbeddedSubtitles.Line], Error>
            do {
                lines = .success(try await EmbeddedSubtitles.lines(in: video))
            } catch {
                lines = .failure(error)
            }
            // Deleted meanwhile, or started over: its folder is gone.
            guard PlexDownloadEntries.subtitle(key) == subtitle,
                  mainRecord(itemId: itemId, serverID: serverID)?.isComplete == true else { continue }
            PlexDownloadEntries.forgetSubtitle(key)
            let saved: Bool
            do {
                saved = try EmbeddedSubtitles.save(lines.get(), to: file)
            } catch {
                logger.error("Could not save the subtitles of \(itemId, privacy: .public): \((error as NSError).code, privacy: .public)")
                saved = false
            }
            guard saved else { continue }
            persistence.addSubtitle(
                itemId: itemId, serverID: serverID, language: subtitle.language, displayTitle: subtitle.title,
                subtitleIndex: subtitle.index,
                fileName: DownloadFileManager.subtitleFileName(index: subtitle.index, language: subtitle.language)
            )
        }
    }

    /// At launch, before anything is queued again: records and files are made
    /// to agree, and what a removed server left unfinished goes.
    private func settleAtLaunch(tasks: [URLSessionTask]) {
        landIncoming()
        guard let context = mainContext, let records = try? context.fetch(FetchDescriptor<DownloadedItem>()) else { return }
        // Nil if the list can't be read: then no server is known to be gone.
        let saved = SessionManager.shared.savedServers.map { Set($0.map(\.id)) }
        var stranded: [DownloadedItem] = []
        for record in records {
            if record.isComplete {
                settleFinished(record)
            } else if !finishIfVideoIsThere(record), storeRecovery != .inMemory,
                      // One that was finished before is the user's to retry or delete.
                      record.dateCompleted == nil,
                      let saved, let serverID = record.serverID, !saved.contains(serverID) {
                stranded.append(record)
            }
        }
        stranded = leavingOutUndelivered(stranded, tasks: tasks)
        guard !stranded.isEmpty else { return }
        let removed = stranded.filter { remove(itemId: $0.itemId, serverID: $0.serverID, record: $0) }.count
        logger.info("Removed \(removed, privacy: .public) unfinished downloads of removed servers")
    }

    /// Leaves out downloads with a task that no longer runs: it may have
    /// finished while the app was gone, with its file still to be handed over.
    /// For one launch only, since that file may never come.
    private func leavingOutUndelivered(_ records: [DownloadedItem], tasks: [URLSessionTask]) -> [DownloadedItem] {
        let running = Set(tasks.filter { $0.state == .running || $0.state == .suspended }.map(\.taskIdentifier))
        let waitedFor = Set(UserDefaults.standard.stringArray(forKey: Self.undeliveredKey) ?? [])
        let ended = Dictionary(grouping: DownloadTaskMap.entries().filter { !running.contains($0.key) }.values, by: \.recordID)
        var undelivered: Set<String> = []
        let left = records.filter { record in
            let attempts = Set((ended[record.recordID] ?? []).map(\.attempt)).subtracting(waitedFor)
            undelivered.formUnion(attempts)
            return attempts.isEmpty
        }
        UserDefaults.standard.set(undelivered.isEmpty ? nil : undelivered.sorted(), forKey: Self.undeliveredKey)
        return left
    }

    /// A finished download whose video is gone says so and can be retried.
    private func settleFinished(_ record: DownloadedItem) {
        if let video = record.videoFileURL, DownloadFileManager.fileExists(at: video) { return }
        let folder = DownloadFileManager.itemDirectory(for: record.itemId, serverID: record.serverID)
        if let present = DownloadLibraryRebuilder.download(in: folder, serverID: record.serverID) {
            record.videoFileName = present.videoFileName
            try? mainContext?.save()
        } else {
            setStatus(record, .failed, errorMessage: String(localized: "The downloaded file is missing."))
        }
    }

    /// Writes a status on the main context (see DownloadRecordWriter).
    private func writeStatus(itemId: String, serverID: String?, _ status: DownloadStatus, errorMessage: String? = nil) {
        guard let context = mainContext else { return }
        DownloadRecordWriter.setStatus(
            itemId: itemId,
            serverID: serverID,
            status: status,
            errorMessage: errorMessage,
            in: context
        )
    }

    private func refreshFailedCount() {
        let count = mainContext.map(Self.failedCount(in:)) ?? 0
        if failedCount != count { failedCount = count }
    }

    /// Which downloads' subtitles wait for Wi-Fi: known to be on the server,
    /// not settled, and on a server that is still signed in, so the next Wi-Fi
    /// connection does fetch them. A title the server answered 404 for is not
    /// asked again this launch, so it isn't waiting.
    private func refreshSubtitlesWaiting() {
        var waiting: Set<String> = []
        if DownloadNetworkPolicy.isWaitingForWiFi(allowCellular: DownloadNetworkPolicy.allowsCellular, network: .current) {
            let missing = DownloadSubtitlesOnServer.recordIDs()
                .subtracting(DownloadSubtitleCompletion.completed())
                .subtracting(goneThisLaunch)
            // One credential lookup per server, not per download.
            for (serverID, keys) in Dictionary(grouping: missing, by: { DownloadRecordKey.split($0)?.serverID })
                where serverContext(for: serverID) != nil {
                waiting.formUnion(keys)
            }
        }
        if subtitlesWaitingForWiFi != waiting { subtitlesWaitingForWiFi = waiting }
    }

    /// Remembers whether the title has subtitles that can be saved with it.
    private func noteSubtitles(in streams: [MediaStream], for key: String) {
        let subtitles = Self.subtitleStreamsToFetch(streams.filter { $0.type == "Subtitle" }, skipping: [])
        DownloadSubtitlesOnServer.set(!subtitles.isEmpty, recordID: key)
    }

    static func failedCount(in context: ModelContext) -> Int {
        let failed = DownloadStatus.failed.rawValue
        let descriptor = FetchDescriptor<DownloadedItem>(predicate: #Predicate { $0.statusRaw == failed })
        return (try? context.fetchCount(descriptor)) ?? 0
    }

    // MARK: - Handing downloads to the session

    private func addPending(_ job: DownloadJob, atFront: Bool = false) {
        let key = downloadKey(itemId: job.itemId, serverID: job.serverID)
        pendingJobs[key] = job
        pendingOrder.removeAll { $0 == key }
        if atFront {
            pendingOrder.insert(key, at: 0)
        } else {
            pendingOrder.append(key)
        }
    }

    private func removePending(_ key: String) {
        pendingJobs.removeValue(forKey: key)
        pendingOrder.removeAll { $0 == key }
        askingServer.remove(key)
        noteSignIns([:])
    }

    /// Creates a background task for every queued download that has none,
    /// at once: nsurlsessiond runs them in turn whether or not the app is
    /// awake. Only an Original download, and any from a Plex server, asks
    /// the server something first.
    private func handOffPending() {
        guard hasReconciled else { return }
        let freeBytes = DownloadFileManager.availableDiskSpace()
        var budget = diskBudget(freeBytes: freeBytes)
        var questions: [(key: String, source: any DownloadSource)] = []
        // Read once per server: each one is a Keychain read.
        var sessions: [String?: ServerSession] = [:]
        var sources: [String?: any DownloadSource] = [:]
        for key in pendingOrder {
            guard let job = pendingJobs[key], !askingServer.contains(key) else { continue }
            guard needsTask(job, key: key) else {
                removePending(key) // Cancelled, finished, or already handed over.
                continue
            }
            let session = sessions[job.serverID] ?? serverSession(for: job.serverID)
            sessions[job.serverID] = session
            let context: ServerDownloadContext
            switch session {
            case .signedIn(let current): context = current
            // Stays queued until the sign-in (`sessionChanged`).
            case .signedOut: continue
            case .removed:
                removePending(key)
                markFailed(itemId: job.itemId, serverID: job.serverID, message: DownloadHandOff.serverRemovedMessage, kind: .permanent)
                continue
            }
            guard DownloadOwner.userID(recordID: key) == context.server.userId else {
                removePending(key)
                markFailed(itemId: job.itemId, serverID: job.serverID, message: DownloadOwner.retryMessage, kind: .permanent)
                continue
            }
            let source = sources[job.serverID] ?? context.source
            sources[job.serverID] = source
            switch DownloadHandOff.step(
                quality: job.quality, originalVerified: job.originalVerified, freeBytes: freeBytes,
                asksServer: needsAnswer(job, from: source)
            ) {
            case .handOver:
                // Only what fits beside what is already downloading goes now;
                // the rest stays queued until those finish (see
                // DownloadDiskBudget), instead of each failing out of space.
                guard budget.admit(estimatedBytes: estimatedBytes(for: job, key: key)) else { continue }
                handOver(job, from: source, context: context)
            case .checkOriginal, .askServer:
                questions.append((key, source))
            case .fail(let message):
                removePending(key)
                markFailed(itemId: job.itemId, serverID: job.serverID, message: message, kind: .permanent)
            }
        }
        noteSignIns(sessions)
        ask(questions)
    }

    private func diskBudget(freeBytes: Int64) -> DownloadDiskBudget {
        DownloadDiskBudget(freeBytes: freeBytes, inFlightRemainingBytes: inFlightRemainingBytes())
    }

    /// For the rows: which of these servers downloads wait to be signed in to.
    private func noteSignIns(_ sessions: [String?: ServerSession]) {
        var waiting = serversToSignInTo
        for case (let serverID?, let session) in sessions {
            let isWaiting = switch session {
            case .signedOut: true
            case .signedIn(let context): refusedWhenAsked[serverID] == context.token
            case .removed: false
            }
            if isWaiting { waiting.insert(serverID) } else { waiting.remove(serverID) }
        }
        // Only while a download of its waits: nothing would look at it again.
        waiting.formIntersection(pendingJobs.values.compactMap(\.serverID))
        if serversToSignInTo != waiting { serversToSignInTo = waiting }
    }

    private func ask(_ questions: [(key: String, source: any DownloadSource)]) {
        guard !questions.isEmpty else { return }
        questions.forEach { askingServer.insert($0.key) }
        askInTurn(questions.filter { !$0.source.asksFirst }, after: nil)
        // One at a time on each server: how many it prepares already counts.
        let asking = Dictionary(grouping: questions.filter(\.source.asksFirst)) { DownloadRecordKey.split($0.key)?.serverID }
        for (serverID, questions) in asking {
            lastRound[serverID] = askInTurn(questions, after: lastRound[serverID])
        }
    }

    @discardableResult
    private func askInTurn(
        _ questions: [(key: String, source: any DownloadSource)], after previous: Task<Void, Never>?
    ) -> Task<Void, Never>? {
        guard !questions.isEmpty else { return nil }
        // The answers need the network; finish them even if the app is
        // backgrounded straight after queueing.
        let time = BackgroundTime("check-original-downloads")
        return Task { [weak self] in
            defer { time.end() }
            await previous?.value
            var hasNewSignIn = false
            var refused: Set<String> = []
            for (key, source) in questions {
                guard source.asksFirst else {
                    await self?.checkOriginal(key: key)
                    continue
                }
                guard let self else { return }
                if refused.contains(source.token) {
                    self.askingServer.remove(key)
                } else if self.isSignedIn(with: source, for: key) {
                    if await self.askServer(key: key, source: source) { refused.insert(source.token) }
                } else {
                    self.askingServer.remove(key)
                    hasNewSignIn = true
                }
            }
            if hasNewSignIn { self?.handOffPending() }
        }
    }

    /// Not once the server was signed out or signed in to anew: a round of
    /// questions can take long.
    private func isSignedIn(with source: any DownloadSource, for key: String) -> Bool {
        guard case .signedIn(let context) = serverSession(for: DownloadRecordKey.split(key)?.serverID) else { return false }
        return context.token == source.token
    }

    /// Whether the server still has to be asked: it hasn't said yes yet, or
    /// too long ago, or to a sign-in it no longer has.
    private func needsAnswer(_ job: DownloadJob, from source: any DownloadSource) -> Bool {
        guard source.asksFirst else { return false }
        guard let request = job.request, let askedAt = job.askedAt else { return true }
        return DownloadClock.now.timeIntervalSince(askedAt) >= DownloadVideoAnswer.lifetime || source.token(sentIn: request) == .replaced
    }

    /// - Returns: whether the server refused the sign-in.
    private func askServer(key: String, source: any DownloadSource) async -> Bool {
        guard let job = pendingJobs[key], case .afterAsking(let ask) = source.video(itemID: job.itemId, quality: job.quality) else {
            askingServer.remove(key)
            return false
        }
        var budget = diskBudget(freeBytes: DownloadFileManager.availableDiskSpace())
        // One the server already has takes up no more room.
        guard PlexDownloadEntries.kept(key) != nil || !isPreparingEnough(on: job.serverID, besides: key),
              budget.admit(estimatedBytes: estimatedBytes(for: job, key: key)) else {
            // It couldn't start yet. Its turn comes when one of the others is
            // in (`landIncoming`).
            askingServer.remove(key)
            return false
        }
        let answer: Result<DownloadVideoAnswer, Error>
        do {
            answer = .success(try await ask())
        } catch {
            answer = .failure(error)
        }
        var isRefused = false
        if case .failure(PlexError.unauthorized) = answer { isRefused = true }
        if let serverID = job.serverID {
            refusedWhenAsked[serverID] = isRefused ? source.token : nil
            noteSignIns([serverID: serverSession(for: serverID)])
        }

        askingServer.remove(key)
        guard var current = pendingJobs[key] else {
            // Cancelled while the server was asked: it may have begun.
            if !scheduledTasks.values.contains(where: { $0.recordID == key }) {
                PlexDownloadEntries.finish(key)
                PlexDownloadEntries.forgetSubtitle(key)
                await clearPreparedVideos()
            }
            return isRefused
        }
        // Queued again as another meanwhile.
        guard current.quality == job.quality else {
            handOffPending()
            return isRefused
        }
        switch answer {
        case .success(let video):
            allowedAt[key] = video.askedAt
            noteSource(video.source, for: key)
            current.request = video.request
            current.askedAt = video.askedAt
            // The answer covers that too.
            current.originalVerified = true
            saveQuality(video.quality, of: &current)
            pendingJobs[key] = current
            handOffPending()
        case .failure(let error):
            switch DownloadHandOff.refusalOutcome(error) {
            case .waitForNetwork, .waitForTurn: break
            case .waitForSignIn: askAgainIfSignInChanged(serverID: job.serverID, askedWith: source.token)
            case .fail(let reason):
                removePending(key)
                // Allowed before, and prepared since.
                PlexDownloadEntries.finish(key)
                markFailed(itemId: job.itemId, serverID: job.serverID, message: reason, kind: .permanent)
                await clearPreparedVideos()
            }
        }
        return isRefused
    }

    /// Each video a server prepares takes up room there until it is fetched.
    /// A failed download's doesn't hold up the others, nor one the server has
    /// been at for long.
    func isPreparingEnough(on serverID: String?, besides key: String) -> Bool {
        PlexDownloadEntries.keptIDs.filter { other in
            guard other != key, PlexDownloadEntries.holdsUpOthers(other), let (itemId, owner) = DownloadRecordKey.split(other), owner == serverID,
                  let record = mainRecord(itemId: itemId, serverID: owner) else { return false }
            return record.status != .failed
        }.count >= PlexDownloadEntries.limit
    }

    private func saveQuality(_ quality: DownloadQuality, of job: inout DownloadJob) {
        if quality != job.quality, let record = mainRecord(itemId: job.itemId, serverID: job.serverID) {
            // The main context is what the @Query-backed rows observe.
            record.downloadQuality = quality
            try? mainContext?.save()
        }
        job.quality = quality
    }

    /// Things may have changed while the server was asked, and the queue
    /// skipped this download meanwhile.
    private func askAgainIfSignInChanged(serverID: String?, askedWith token: String?) {
        switch serverSession(for: serverID) {
        case .signedOut: return
        case .signedIn(let context) where context.token == token: return
        case .signedIn, .removed: handOffPending()
        }
    }

    /// Whether a queued download is still to be handed over. Never one whose
    /// video is there: that finishes it, and nothing is deleted.
    private func needsTask(_ job: DownloadJob, key: String) -> Bool {
        guard let record = mainRecord(itemId: job.itemId, serverID: job.serverID),
              [.queued, .downloading, .preparing].contains(record.status),
              !scheduledTasks.values.contains(where: { $0.recordID == key }) else { return false }
        return !finishIfVideoIsThere(record)
    }

    /// The expected size of a queued download, from its tier, runtime and
    /// whatever is known about the source; nil when it can't be estimated.
    private func estimatedBytes(for job: DownloadJob, key: String) -> Int64? {
        let stored = estimateInput(for: key)
        return DownloadSizeEstimate.expectedBytes(
            quality: job.quality,
            runTimeTicks: job.runTimeTicks,
            sourceBitrate: stored?.sourceBitrate,
            sourceVideoBitrate: stored?.sourceVideoBitrate
        )
    }

    /// What the downloads already handed to the session still have to write.
    private func inFlightRemainingBytes() -> Int64 {
        scheduledTasks.values.reduce(Int64(0)) { total, scheduled in
            let key = scheduled.recordID
            let written = byteCounts[key]?.written ?? 0
            let exact = byteCounts[key].flatMap { $0.expected > 0 ? $0.expected : nil }
            let expected = exact ?? estimateInput(for: key).flatMap(DownloadSizeEstimate.expectedBytes(for:))
            return total + max((expected ?? 0) - written, 0)
        }
    }

    /// Asks the server whether `itemID` can be downloaded as Original here.
    func checkOriginal(itemID: String, itemType: ItemType?, serverID: String?) async throws -> OriginalDownloadCheck {
        let info = try await source(for: serverID ?? SessionManager.shared.activeServerId).playbackInfo(itemID: itemID, itemType: itemType)
        return OriginalDownloadCheck(itemID: itemID, info: info)
    }

    /// Subtitles inside the video to choose one from: the server leaves the
    /// others out of a download.
    func subtitlesToChoose(itemID: String, serverID: String?) async -> [DownloadSubtitleChoice] {
        let source = serverContext(for: serverID ?? SessionManager.shared.activeServerId)?.source as? PlexDownloadSource
        return await source?.subtitlesToChoose(itemID: itemID) ?? []
    }

    func choose(_ subtitle: DownloadSubtitleChoice, itemID: String, serverID: String?) async {
        let source = serverContext(for: serverID ?? SessionManager.shared.activeServerId)?.source as? PlexDownloadSource
        await source?.choose(subtitle, itemID: itemID)
    }

    /// For Original: downgrades to High unless the source can direct-play
    /// here, persisting the downgrade so the row shows what is downloaded.
    /// If the server can't be reached the download stays queued and the
    /// check runs again when the app is active or the network changes.
    private func checkOriginal(key: String) async {
        guard var job = pendingJobs[key] else {
            askingServer.remove(key)
            return
        }
        let askedWith = serverContext(for: job.serverID)?.token
        let compatible: Result<Bool, Error>
        do {
            let check = try await checkOriginal(itemID: job.itemId, itemType: nil, serverID: job.serverID)
            if let source = check.source { noteSource(source, for: key) }
            compatible = .success(check.isAllowed)
        } catch {
            compatible = .failure(error)
        }

        askingServer.remove(key)
        // Cancelled while the check was in flight.
        guard pendingJobs[key] != nil else { return }
        switch DownloadHandOff.originalCheckOutcome(compatible) {
        case .waitForNetwork:
            return
        case .waitForSignIn:
            askAgainIfSignInChanged(serverID: job.serverID, askedWith: askedWith)
        case .quality(let effective):
            saveQuality(effective, of: &job)
            job.originalVerified = true
            pendingJobs[key] = job
            handOffPending()
        }
    }

    /// Builds the request with the (already-resolved) quality and creates
    /// the background task. The row stays Queued until the session gives
    /// the task a connection (recomputeSchedule).
    private func handOver(_ job: DownloadJob, from source: any DownloadSource, context: ServerDownloadContext) {
        let itemId = job.itemId
        let serverID = job.serverID
        let key = downloadKey(itemId: itemId, serverID: serverID)
        removePending(key)

        // URLRequest (not bare URL) so the token travels in a header and the
        // background task keeps it across app relaunches.
        // Jellyfin's is only made here: it takes a Keychain read.
        let request: URLRequest? = switch source.video(itemID: itemId, quality: job.quality) {
        case .request(let request): request
        case .afterAsking: job.request
        }
        guard let request else {
            markFailed(itemId: itemId, serverID: serverID, message: String(localized: "Could not build download URL"), kind: .permanent)
            return
        }
        if job.quality != .original {
            DownloadEncodingAudit.markEncodedWithVideoBitrate(recordID: key)
        }

        do {
            try DownloadFileManager.createItemDirectory(for: itemId, serverID: serverID)
        } catch {
            markFailed(
                itemId: itemId,
                serverID: serverID,
                message: String(localized: "Could not create directory: \(error.localizedDescription)"),
                kind: DownloadRetryPolicy.classify(error: error)
            )
            return
        }

        updateEstimateInput(for: key) { input in
            input.quality = job.quality.rawValue
            input.runTimeTicks = job.runTimeTicks
        }
        startTask(request, itemId: itemId, serverID: serverID)
        fetchAssets(for: job, context: context)
    }

    private func startTask(_ request: URLRequest, itemId: String, serverID: String?, after delay: TimeInterval = 0) {
        let key = downloadKey(itemId: itemId, serverID: serverID)
        // Per task: each request carries the cellular / Low Data Mode rule
        // in force when it was created (see reconcileTaskNetworkAccess).
        var request = request
        DownloadNetworkPolicy.apply(to: &request, allowCellular: DownloadNetworkPolicy.allowsCellular)
        let task = backgroundSession.downloadTask(with: request)
        if delay > 0 { task.earliestBeginDate = Date().addingTimeInterval(delay) }
        DownloadTaskMap.add(task.taskIdentifier, itemId: itemId, serverID: serverID)
        scheduledTasks[task.taskIdentifier] = ScheduledTask(recordID: key, host: Self.hostKey(for: request.url), task: task)
        byteCounts.removeValue(forKey: key)
        speedTrackers.removeValue(forKey: key)
        task.resume()
        recomputeSchedule()
    }

    nonisolated private static func hostKey(for url: URL?) -> String {
        guard let url else { return "" }
        return "\(url.host ?? ""):\(url.port.map(String.init) ?? url.scheme ?? "")"
    }

    /// Re-derives which handed-over downloads are running and which are
    /// waiting their turn, and shows that: a task waiting behind the limit is
    /// Queued (no progress, no "Preparing..."), one with a connection but no
    /// bytes is Preparing, and one receiving bytes is Downloading.
    private func recomputeSchedule() {
        let entries = scheduledTasks.map { taskIdentifier, scheduled in
            DownloadTaskSchedule.Entry(
                recordID: scheduled.recordID,
                host: scheduled.host,
                taskIdentifier: taskIdentifier,
                bytesReceived: byteCounts[scheduled.recordID]?.written ?? 0
            )
        }
        let slots = DownloadTaskSchedule.slots(entries)
        for (key, slot) in slots {
            switch slot {
            case .queued:
                pendingProgress.removeValue(forKey: key)
                activeDownloads.removeValue(forKey: key)
                progressDetails.removeValue(forKey: key)
                preparingItems.remove(key)
            case .preparing:
                if pendingProgress[key] == nil { pendingProgress[key] = 0 }
                preparingItems.insert(key)
            case .downloading:
                if pendingProgress[key] == nil { pendingProgress[key] = 0 }
                preparingItems.remove(key)
            }
            guard appliedSlots[key] != slot else { continue }
            let wasQueued = appliedSlots[key].map { $0 == .queued } ?? true
            appliedSlots[key] = slot
            if wasQueued != (slot == .queued), let (itemId, serverID) = DownloadRecordKey.split(key) {
                writeStatus(itemId: itemId, serverID: serverID, slot == .queued ? .queued : .downloading)
            }
        }
        for key in appliedSlots.keys where slots[key] == nil {
            appliedSlots.removeValue(forKey: key)
        }
        if slots.values.contains(where: { $0 != .queued }) {
            startProgressTimer()
        } else {
            stopProgressTimer()
            pendingProgress.removeAll()
            if !downloadSpeed.isEmpty { downloadSpeed = "" }
        }
        stateVersion += 1
    }

    /// Writes a status on the main context, so the rows and the queue see
    /// it at once.
    private func setStatus(_ record: DownloadedItem, _ status: DownloadStatus, errorMessage: String? = nil) {
        record.status = status
        record.errorMessage = errorMessage
        try? mainContext?.save()
    }

    /// Forgets a task the app no longer tracks (finished, failed, cancelled).
    private func forgetTask(_ taskIdentifier: Int) {
        DownloadTaskMap.remove([taskIdentifier])
        scheduledTasks.removeValue(forKey: taskIdentifier)
    }

    /// Whether a task still runs this try at its download.
    private func isCurrent(_ taskIdentifier: Int, _ entry: DownloadTaskMap.Entry) -> Bool {
        DownloadTaskMap.entry(taskIdentifier)?.attempt == entry.attempt
    }

    /// Forgets and stops every task of a download (there is normally one),
    /// with any file it has handed over. By the saved map and not by the
    /// session's list, which can lack a task that finished while the app was
    /// gone. A file that comes in later belongs to nothing.
    private func forgetTasks(of key: String) {
        let mapped = DownloadTaskMap.entries().filter { $0.value.recordID == key }
        let scheduled = scheduledTasks.filter { $0.value.recordID == key }
        guard !mapped.isEmpty || !scheduled.isEmpty else { return }
        DownloadTaskMap.remove(Set(mapped.keys).union(scheduled.keys))
        for (identifier, running) in scheduled {
            scheduledTasks.removeValue(forKey: identifier)
            running.task.cancel()
        }
        DownloadIncoming.discard(attempts: Set(mapped.values.map(\.attempt)))
        cancelForgottenTasks()
    }

    private func isComingIn(_ key: String) -> Bool {
        DownloadIncoming.isPreparing(
            anyOf: Set(DownloadTaskMap.entries().values.filter { $0.recordID == key }.map(\.attempt)))
    }

    /// Stops the session's tasks that the app has forgotten.
    private func cancelForgottenTasks() {
        backgroundSession.getAllTasks { tasks in
            Task { @MainActor in
                // Read now: a task made meanwhile is in the map.
                let known = DownloadTaskMap.entries()
                tasks.filter { known[$0.taskIdentifier] == nil }.forEach { $0.cancel() }
            }
        }
    }

    /// The device slept, the app was suspended or killed, or the network
    /// dropped: the download goes back to Queued without using a retry, and
    /// is handed over again once the app is active.
    private func requeueInterrupted(itemId: String, serverID: String?) {
        let key = downloadKey(itemId: itemId, serverID: serverID)
        clearProgress(for: key)
        appliedSlots.removeValue(forKey: key)
        if let record = mainRecord(itemId: itemId, serverID: serverID), !record.isComplete, !finishIfVideoIsThere(record) {
            setStatus(record, .queued)
            var job = DownloadJob(record: record)
            job.originalVerified = true // Checked when it was first handed over.
            addPending(job, atFront: true)
        }
        stateVersion += 1
        if UIApplication.shared.applicationState == .active {
            handOffPending()
        }
    }

    /// Stops everything under way for a download.
    private func stopWork(on key: String) {
        forgetTasks(of: key)
        removePending(key)
        appliedSlots.removeValue(forKey: key)
        pendingAssetTasks[key]?.forEach { $0.cancel() }
        pendingAssetTasks.removeValue(forKey: key)
        assetClaims.removeValue(forKey: key)
        timelineTasks.removeValue(forKey: key)?.cancel()
        clearProgress(for: key)
        forgetEstimate(for: key)
    }

    /// Forgets what is kept about a download beside its record.
    private func forgetState(of key: String) {
        DownloadEncodingAudit.forget(recordID: key)
        DownloadSubtitleCompletion.forget(recordID: key)
        DownloadArtworkCompletion.forget(recordID: key)
        DownloadTimelineCompletion.set(false, recordID: key)
        timelinesAskedThisLaunch.remove(key)
        goneThisLaunch.remove(key)
        posterlessThisLaunch.remove(key)
        requeuedForToken.removeValue(forKey: key)
        preparedAgain.remove(key)
        allowedAt.removeValue(forKey: key)
    }

    /// Deletes a download's files. Failing that, its record must stay, or
    /// they would take up space with nothing to delete them by: an unfinished
    /// one says what went wrong.
    private func deleteFiles(itemId: String, serverID: String?, record: DownloadedItem?) -> Bool {
        do {
            try DownloadFileManager.deleteItemDirectory(for: itemId, serverID: serverID)
            return true
        } catch {
            logger.error("Could not delete the files of \(itemId, privacy: .public): \((error as NSError).code, privacy: .public)")
            if let record, !record.isComplete { setStatus(record, .failed, errorMessage: error.localizedDescription) }
            return false
        }
    }

    /// Removes a download: its tasks, its files, then its record, with no
    /// `await` in between. False if the files could not be deleted.
    private func remove(itemId: String, serverID: String?, record: DownloadedItem?) -> Bool {
        let key = downloadKey(itemId: itemId, serverID: serverID)
        stopWork(on: key)
        defer { recomputeSchedule() }
        guard deleteFiles(itemId: itemId, serverID: serverID, record: record) else { return false }
        if let record, let context = mainContext {
            context.delete(record)
            try? context.save()
        }
        forgetState(of: key)
        retryStore.clear(itemId: itemId, serverID: serverID)
        DownloadSubtitlesOnServer.set(false, recordID: key)
        DownloadOwner.set(nil, recordID: key)
        KeepNextEpisodesStore.shared.forgetQueued(recordID: key)
        PlexDownloadEntries.finish(key)
        PlexDownloadEntries.forgetSubtitle(key)
        Task { await clearPreparedVideos() }
        // Another one's turn to be prepared.
        if !pendingJobs.isEmpty { handOffPending() }
        return true
    }

    /// Also removes a video that finished in this very moment, except with
    /// `unlessComplete`. False if the download is still there.
    @discardableResult
    func cancelDownload(itemId: String, serverID: String? = nil, unlessComplete: Bool = false) async -> Bool {
        if unlessComplete {
            // Its file is coming in at this very moment: as good as finished.
            guard !isComingIn(downloadKey(itemId: itemId, serverID: serverID)) else { return false }
            landIncoming()
        }
        // Binds a legacy record to this server first, if that is what it is:
        // the bind moves its folder.
        let record = mainRecord(itemId: itemId, serverID: serverID)
        if unlessComplete, let record, record.isComplete || finishIfVideoIsThere(record) { return false }
        return remove(itemId: itemId, serverID: record?.serverID ?? serverID, record: record)
    }

    /// `userInitiated` is false only for Keep Next's own clean-up of watched
    /// episodes; the user's delete of an episode is remembered so Keep Next
    /// doesn't download it straight back (KeepNextEpisodesStore).
    func deleteDownload(itemId: String, serverID: String? = nil, userInitiated: Bool = true) async {
        if userInitiated { noteDeliberateRemoval(itemId: itemId, serverID: serverID) }
        await cancelDownload(itemId: itemId, serverID: serverID)
        stateVersion += 1
    }

    /// An exact lookup: no legacy rebinding (which moves files) on the way
    /// to a delete. Keep Next only manages server-scoped downloads.
    private func noteDeliberateRemoval(itemId: String, serverID: String?) {
        guard let serverID, let context = mainContext,
              let record = DownloadPersistence.record(itemId: itemId, serverID: serverID, in: context),
              record.itemType == .episode,
              let seriesId = record.seriesId else { return }
        KeepNextEpisodesStore.shared.noteRemoved(itemId: itemId, serverID: serverID, seriesId: seriesId)
    }

    /// Deletes several completed downloads at once (Remove watched, Edit-mode
    /// delete) with one state bump and one toast.
    func deleteDownloads(_ items: [(itemId: String, serverID: String?)]) async {
        guard !items.isEmpty else { return }
        var deleted = 0
        for item in items {
            noteDeliberateRemoval(itemId: item.itemId, serverID: item.serverID)
            if await cancelDownload(itemId: item.itemId, serverID: item.serverID) { deleted += 1 }
        }
        stateVersion += 1
        guard deleted > 0 else { return }
        toastMessage = deleted == 1 ? String(localized: "Deleted 1 download") : String(localized: "Deleted \(deleted) downloads")
    }

    /// The downloads of these servers that have not finished, failed ones
    /// included.
    func unfinishedDownloads(of serverIDs: Set<String>) -> [DownloadedItem] {
        let completed = DownloadStatus.completed.rawValue
        let descriptor = FetchDescriptor<DownloadedItem>(predicate: #Predicate { $0.statusRaw != completed })
        let unfinished = (try? mainContext?.fetch(descriptor)) ?? []
        return unfinished.filter { item in item.serverID.map(serverIDs.contains) ?? false }
    }

    /// A server that is no longer saved: signing in again makes a new entry,
    /// so its unfinished downloads could never go on (#1116).
    private func removeUnfinishedDownloads(of serverID: String) async {
        let itemIds = unfinishedDownloads(of: [serverID]).map(\.itemId)
        guard !itemIds.isEmpty else { return }
        for itemId in itemIds {
            await cancelDownload(itemId: itemId, serverID: serverID, unlessComplete: true)
        }
        stateVersion += 1
    }

    /// Called once the player is gone, for each downloaded item it played:
    /// `stopped` is nil for one that played to its end, otherwise where it
    /// stopped (passed in: the saved position is written asynchronously).
    /// What the server is to know is in the report queue already, except that
    /// one stopped past its watched line counts as watched. It then goes out.
    /// With "Delete downloads after watching" on, one that was watched is
    /// deleted; an unreachable server never holds that up.
    func handleOfflinePlaybackFinished(
        itemId: String, serverID: String?, userID: String? = nil, stopped: StoppedDownload? = nil
    ) async {
        let record = downloadStatus(for: itemId, serverID: serverID)
        let resolvedServerID = record?.serverID ?? serverID ?? SessionManager.shared.activeServerId
        let line = resolvedServerID.map {
            PlaybackReportLine(serverID: $0, userID: userID ?? currentUserID(of: $0), itemID: itemId)
        }
        // After the report below, and beside the delete.
        defer { if let line { Task { await sendReports(in: line) } } }

        let enabled = UserDefaults.standard.bool(forKey: DownloadWatchPolicy.deleteAfterWatchingKey)
        guard DownloadWatchPolicy.shouldAutoDelete(
            settingEnabled: enabled,
            isCompletedDownload: record?.isComplete == true,
            positionTicks: stopped?.positionTicks ?? 0,
            runTimeTicks: record?.runTimeTicks,
            reachedEnd: stopped == nil
        ), let record else { return }

        let recordServerID = record.serverID
        let name = record.displayTitle
        // Persisted before the delete, so the server still learns it was
        // watched after the record is gone.
        if let stopped, let line {
            PlaybackReportDelivery.shared.enqueue(PendingPlaybackReport(
                serverID: line.serverID,
                userID: line.userID,
                itemID: itemId,
                playSessionID: nil,
                playID: stopped.playID,
                kind: .completion,
                positionTicks: record.runTimeTicks ?? stopped.positionTicks
            ))
        }

        let deleted = await cancelDownload(itemId: itemId, serverID: recordServerID)
        stateVersion += 1
        if deleted { toastMessage = String(localized: "Deleted \(name) after watching") }
    }

    /// Only as the user they belong to.
    private func sendReports(in line: PlaybackReportLine) async {
        await PlaybackReportDelivery.shared.send(line) {
            guard SessionManager.shared.isSignedIn(as: line.userID, toServer: line.serverID) else { return nil }
            return SessionManager.shared.makeMediaClient(for: line.serverID)
        }
    }

    /// Restarts a download from scratch. `userInitiated` (a Retry tap) also
    /// resets the automatic-retry count; the automatic retries and the
    /// relaunch requeue pass false so the count survives them.
    func retryDownload(itemId: String, serverID: String? = nil, userInitiated: Bool = true) async {
        guard let record = downloadStatus(for: itemId, serverID: serverID) else { return }
        let resolvedServerID = record.serverID
        if userInitiated {
            retryStore.clear(itemId: itemId, serverID: resolvedServerID)
            // Whoever asks for it now, it is theirs (`DownloadOwner`).
            DownloadOwner.set(currentUserID(of: resolvedServerID), recordID: record.recordID)
        }
        landIncoming()
        guard record.isComplete || !finishIfVideoIsThere(record) else {
            stateVersion += 1
            return
        }
        requeueFromScratch(record)
        if userInitiated {
            announceIfWaitingForNetwork(count: 1)
        }
    }

    /// Starts a download over from its stored record: the old task and files
    /// go, the record is reset to Queued and handed to the session again. Its
    /// metadata is what was saved when it was queued, so this works offline
    /// (the task then waits for the network) -- it used to refetch the item
    /// first, and fail with "Could not fetch item info" when it couldn't.
    private func requeueFromScratch(_ record: DownloadedItem) {
        let itemId = record.itemId
        let serverID = record.serverID
        let key = downloadKey(itemId: itemId, serverID: serverID)
        stopWork(on: key)
        guard deleteFiles(itemId: itemId, serverID: serverID, record: record) else {
            recomputeSchedule()
            return
        }
        forgetState(of: key)
        PlexDownloadEntries.restartWait(key)

        for subtitle in record.subtitles {
            mainContext?.delete(subtitle)
        }
        record.subtitles = []
        record.videoFileName = nil
        record.posterFileName = nil
        record.backdropFileName = nil
        record.progress = 0
        record.downloadedBytes = 0
        record.totalBytes = 0
        record.dateCompleted = nil
        setStatus(record, .queued)

        addPending(DownloadJob(record: record))
        recomputeSchedule()
        handOffPending()
    }

    /// Whether a completed download was made by the pre-fix transcode URL
    /// (1 kbps video) and should be downloaded again.
    func needsRedownload(_ item: DownloadedItem, fixedRecordIDs: Set<String> = DownloadEncodingAudit.fixedRecordIDs()) -> Bool {
        DownloadEncodingAudit.needsRedownload(
            quality: item.downloadQuality,
            isComplete: item.isComplete,
            recordID: item.recordID,
            fixedRecordIDs: fixedRecordIDs
        )
    }

    /// Replaces unwatchable pre-fix downloads: each file is deleted and the
    /// download queued again at its own quality, from its stored record --
    /// offline it waits for the network as Queued instead of failing.
    func redownload(_ items: [(itemId: String, serverID: String?)]) async {
        guard !items.isEmpty else { return }
        for item in items {
            await retryDownload(itemId: item.itemId, serverID: item.serverID, userInitiated: true)
        }
        toastMessage = items.count == 1 ? String(localized: "Downloading again") : String(localized: "Downloading \(items.count) items again")
    }

    // MARK: - Failure and automatic retry

    /// Marks a download failed and, for a transient failure, schedules its
    /// next automatic retry.
    private func markFailed(itemId: String, serverID: String?, message: String, kind: DownloadFailureKind) {
        writeStatus(itemId: itemId, serverID: serverID, .failed, errorMessage: message)
        retryStore.recordFailure(itemId: itemId, serverID: serverID, kind: kind)
        stateVersion += 1
        evaluateRetries()
    }

    /// The failed row's retry note: "Retrying in 5 min", "Will retry on
    /// Wi-Fi", or nil when no automatic retry is coming.
    func retryLabel(for item: DownloadedItem, now: Date, waitReason: DownloadWaitReason?) -> String? {
        guard item.status == .failed,
              let next = retryStore.entry(itemId: item.itemId, serverID: item.serverID)?.nextRetryAt,
              // Due, but its server is signed out: nothing is retrying it.
              next > now || serverContext(for: item.serverID) != nil else { return nil }
        return DownloadRetryPolicy.label(nextRetryAt: next, now: now, waitReason: waitReason)
    }

    /// Fires the retries that are due (when downloads may use the network)
    /// and sets a timer for the next one. Runs on every failure, network
    /// change, setting change and return to the foreground; a suspended app
    /// catches up when it is next opened.
    func evaluateRetries() {
        retryTimer?.cancel()
        retryTimer = nil
        let now = Date()

        for entry in retryStore.entries.values {
            guard let record = mainRecord(itemId: entry.itemId, serverID: entry.serverID) else {
                // Deleted (or never re-created): nothing left to retry.
                retryStore.clear(itemId: entry.itemId, serverID: entry.serverID)
                continue
            }
            if record.status == .completed {
                retryStore.clear(itemId: entry.itemId, serverID: entry.serverID)
            }
        }

        let canDownload = DownloadNetworkPolicy.canDownloadNow(
            allowCellular: DownloadNetworkPolicy.allowsCellular,
            network: .current
        )
        if canDownload {
            // A retry in flight keeps its entry (its record is queued or
            // downloading, not failed) until it completes or fails again. With
            // its server signed out it waits: tried then, it would fail for
            // good (`handOver`) and lose its entry.
            let due = retryStore.due(at: now).filter {
                !retriesInFlight.contains(downloadKey(itemId: $0.itemId, serverID: $0.serverID))
                    && mainRecord(itemId: $0.itemId, serverID: $0.serverID)?.status == .failed
                    && serverContext(for: $0.serverID) != nil
            }
            due.forEach { retriesInFlight.insert(downloadKey(itemId: $0.itemId, serverID: $0.serverID)) }
            if !due.isEmpty {
                Task {
                    for entry in due {
                        await retryDownload(itemId: entry.itemId, serverID: entry.serverID, userInitiated: false)
                        retriesInFlight.remove(downloadKey(itemId: entry.itemId, serverID: entry.serverID))
                    }
                }
            }
        }

        if let next = retryStore.nextRetryDate(after: now) {
            let wait = next.timeIntervalSince(now) + 1
            retryTimer = Task { [weak self] in
                try? await Task.sleep(for: .seconds(wait))
                guard !Task.isCancelled else { return }
                self?.evaluateRetries()
            }
        }
    }

    // MARK: - Network setting

    /// "Download over Cellular" was toggled.
    func downloadNetworkSettingChanged() {
        downloadConditionsChanged()
        KeepNextEpisodesService.shared.scheduleSync()
    }

    private func downloadConditionsChanged() {
        stateVersion += 1
        fillRebuiltMetadata()
        guard hasReconciled else { return }
        evaluateRetries()
        // Original checks that waited for the network, and downloads
        // requeued by an outage.
        handOffPending()
        Task { await backfillAssets() }
        Task { await reconcileTaskNetworkAccess() }
    }

    /// A task keeps the network access it was created with; recreate any
    /// whose access no longer matches the setting on the current network
    /// (see DownloadNetworkPolicy.shouldRestartTask).
    private func reconcileTaskNetworkAccess() async {
        let allowCellular = DownloadNetworkPolicy.allowsCellular
        let network = DownloadNetworkStatus.current
        var restarted = false
        for task in await backgroundSession.allTasks.sorted(by: { $0.taskIdentifier < $1.taskIdentifier }) {
            guard task.state == .running || task.state == .suspended,
                  let entry = DownloadTaskMap.entry(task.taskIdentifier),
                  DownloadNetworkPolicy.shouldRestartTask(
                      taskAllowsCellular: task.originalRequest?.allowsCellularAccess ?? true,
                      allowCellular: allowCellular,
                      network: network
                  ) else { continue }
            restartTask(task, entry: entry)
            restarted = true
        }
        guard restarted else { return }
        recomputeSchedule()
        handOffPending()
    }

    /// Cancels a task and queues its download to be handed over again,
    /// keeping its record, so the new task picks up the current setting.
    /// Rebuilt from the record: no network needed.
    private func restartTask(_ task: URLSessionTask, entry: DownloadTaskMap.Entry) {
        // Its file may be in already.
        landIncoming()
        guard isCurrent(task.taskIdentifier, entry) else { return }
        let (itemId, serverID) = (entry.itemId, entry.serverID)
        forgetTask(task.taskIdentifier)
        task.cancel()

        let recordKey = downloadKey(itemId: itemId, serverID: serverID)
        clearProgress(for: recordKey)
        appliedSlots.removeValue(forKey: recordKey)
        if let record = mainRecord(itemId: itemId, serverID: serverID) {
            setStatus(record, .queued)
            var job = DownloadJob(record: record)
            job.originalVerified = true
            addPending(job)
        }
    }

    func downloadStatus(for itemId: String, serverID: String? = nil) -> DownloadedItem? {
        mainRecord(itemId: itemId, serverID: serverID ?? SessionManager.shared.activeServerId)
    }

    func isDownloaded(itemId: String, serverID: String? = nil) -> Bool {
        downloadStatus(for: itemId, serverID: serverID)?.isComplete ?? false
    }

    func localVideoURL(for itemId: String, serverID: String? = nil) -> URL? {
        guard let record = downloadStatus(for: itemId, serverID: serverID), record.isComplete else { return nil }
        return record.videoFileURL
    }

    /// The downloaded subtitle tracks for an item, in a form the shared player
    /// can consume. Without this the .vtt files written at download time were
    /// never read by anything.
    func offlineSubtitles(for itemId: String, serverID: String? = nil) -> [OfflineSubtitle] {
        guard let record = downloadStatus(for: itemId, serverID: serverID) else { return [] }
        return offlineSubtitles(of: record)
    }

    private func offlineSubtitles(of record: DownloadedItem) -> [OfflineSubtitle] {
        // Earlier builds could store a track twice; the menus show it once.
        var seen = Set<Int>()
        return record.subtitles.compactMap { subtitle in
            guard !seen.contains(subtitle.subtitleIndex),
                  let url = DownloadFileManager.storedSubtitleURL(
                fileName: subtitle.fileName, itemId: record.itemId, serverID: record.serverID),
                  FileManager.default.fileExists(atPath: url.path) else { return nil }
            seen.insert(subtitle.subtitleIndex)
            return OfflineSubtitle(
                index: subtitle.subtitleIndex,
                language: subtitle.language,
                displayTitle: subtitle.displayTitle,
                fileURL: url
            )
        }
    }

    /// `item` with the chapters its download brought along, and where that
    /// one's scrubbing pictures are, if all of them are there.
    func offlineTimeline(for item: BaseItemDto, serverID: String?) -> (item: BaseItemDto, pictures: OfflinePictures?) {
        guard let record = downloadStatus(for: item.id, serverID: serverID) else { return (item, nil) }
        let folder = DownloadFileManager.itemDirectory(for: record.itemId, serverID: record.serverID)
        guard let timeline = DownloadTimeline.read(in: folder) else { return (item, nil) }
        var item = item
        if !timeline.chapters.isEmpty { item.chapters = timeline.chapters }
        let pictures = timeline.hasAllPictures ? timeline.pictures : nil
        return (item, pictures.map { OfflinePictures(info: $0, folder: DownloadTimeline.picturesFolder(in: folder)) })
    }

    func offlinePlaybackPosition(for itemId: String, serverID: String? = nil) -> Int64? {
        guard let record = downloadStatus(for: itemId, serverID: serverID) else { return nil }
        return record.lastPlaybackPositionTicks > 0 ? record.lastPlaybackPositionTicks : nil
    }

    // MARK: - Offline Progress Tracking

    /// Saves where a download was left, to go on from there, and queues it for
    /// the server. `userID`: who is watching, if the player knows. `playID`:
    /// this play of it; saved again, it replaces what was queued. `finished`:
    /// it played to its end, so it was watched whatever its runtime says.
    func savePlaybackPosition(
        itemId: String, serverID: String? = nil, userID: String? = nil, playID: String,
        positionTicks: Int64, finished: Bool
    ) {
        // The persistence context matches the server exactly, so resolve a
        // screen's nil (the active server) to the record's own server first:
        // the active server's record, else a legacy one. Never a rebind,
        // which would move the file being played.
        guard let context = mainContext,
              let record = DownloadPersistence.record(
                  itemId: itemId, serverID: serverID ?? SessionManager.shared.activeServerId, in: context
              ) ?? DownloadPersistence.record(itemId: itemId, serverID: nil, in: context) else { return }
        // Older than this one.
        queueNotedPositions()
        let current = currentUserID(of: record.serverID)
        let queueServerID = record.serverID ?? SessionManager.shared.activeServerId
        // Its server is gone for good: there is no one to tell.
        if let queueServerID, !isRemoved(queueServerID) {
            PlaybackReportStore.shared.enqueue(PendingPlaybackReport(
                serverID: queueServerID,
                userID: userID ?? current,
                itemID: itemId,
                playSessionID: nil,
                playID: playID,
                kind: finished ? .completion : .stopped,
                positionTicks: positionTicks
            ))
        }
        // The server was signed in as someone else under a running player.
        if let userID, let current, userID != current { return }
        // Replaces what a previous user's edit could not clear. Kept, the note
        // would take an equal new position for theirs.
        if handedOver[record.recordID] != nil {
            UserDefaults.standard.set(handedOver.filter { $0.key != record.recordID }, forKey: Self.handedOverKey)
        }
        persistence.savePlaybackPosition(
            itemId: itemId,
            serverID: record.serverID,
            positionTicks: positionTicks,
            isUnsent: queueServerID == nil,
            finished: finished,
            didSave: Self.noteOfflineProgressChanged
        )
    }

    /// Whether the server is still to be told where this download was left.
    func hasUnsentPosition(_ record: DownloadedItem) -> Bool {
        if record.needsProgressSync { return true }
        guard let serverID = record.serverID ?? SessionManager.shared.activeServerId else { return false }
        let users = PlaybackReportStore.shared.usersOfUnsentDownload(itemID: record.itemId, serverID: serverID)
        // Asked for every row of a list, and the user takes a look-up.
        return !users.isEmpty && users.contains(currentUserID(of: serverID))
    }

    /// Whether the server is still to be told that this download was watched:
    /// it may have been opened again since, and be left somewhere else now.
    func isWatchedUnsent(_ record: DownloadedItem) -> Bool {
        guard let serverID = record.serverID ?? SessionManager.shared.activeServerId else { return false }
        let reports = PlaybackReportStore.shared.unsentDownloadReports(itemID: record.itemId, serverID: serverID)
            .filter { PlaybackReportDelivery.isWatched($0, runTimeTicks: record.runTimeTicks) }
        return !reports.isEmpty && reports.map(\.userID).contains(currentUserID(of: serverID))
    }

    /// Sends what is queued, the downloads' positions with it.
    func syncPendingProgress() async {
        queueNotedPositions()
        await PlaybackReportDelivery.shared.flush()
        persistence.flush()
    }

    /// The same, but returns after `limit` at the latest; a slow server then
    /// gets the rest of the reports in the background.
    func syncPendingProgress(waitingAtMost limit: Duration) async {
        await waitAtMost(limit) { await self.syncPendingProgress() }
    }

    func queueNotedPositions() { queueNotedPositions(handingOver: nil) }

    /// An earlier version noted an unsent position on its download; so does
    /// this one while there is no server. The queue first, the note second:
    /// killed in between, it is queued once more, as the same report.
    /// `server`: about to be signed in as someone else, and still its user's.
    private func queueNotedPositions(handingOver server: ServerConfig?) {
        forgetHandedOver()
        let previous = handedOver
        var queued = Set<String>()
        for item in persistence.notedPositions() {
            // A previous user's that could not be cleared: queued for them.
            if previous[downloadKey(itemId: item.itemID, serverID: item.serverID)] == item.positionTicks { continue }
            // Its server is gone for good: there is no one to tell.
            if !isRemoved(item.serverID) {
                guard let serverID = item.serverID ?? SessionManager.shared.activeServerId,
                      let userID = serverID == server?.id ? server?.userId : currentUserID(of: serverID) else { continue }
                PlaybackReportStore.shared.enqueue(PendingPlaybackReport(
                    serverID: serverID, userID: userID, itemID: item.itemID, playSessionID: nil, playID: "noted",
                    kind: .stopped, positionTicks: item.positionTicks))
            }
            queued.insert(item.recordID)
        }
        // Refusals are counted on the reports now.
        UserDefaults.standard.removeObject(forKey: "offlineProgressRefusals")
        guard !queued.isEmpty else { return }
        persistence.forgetNotes(of: queued)
        Self.noteOfflineProgressChanged()
    }

    func handOverPositions(of server: ServerConfig) {
        let isActive = SessionManager.shared.activeServerId == server.id
        /// One without a server belongs to the active one.
        func isTheirs(_ serverID: String?) -> Bool { serverID.map { $0 == server.id } ?? isActive }

        queueNotedPositions(handingOver: server)
        // They would be the new user's resume points, and Keep Next would
        // take the episodes for watched.
        let positions = persistence.positions { isTheirs($0.serverID) }
        UserDefaults.standard.set(handedOver.merging(positions) { $1 }, forKey: Self.handedOverKey)
        forgetHandedOver()
        DownloadWatchStateStore.shared.forget(serverID: server.id, isActive: isActive)
    }

    func unsentPositionsChanged() { Self.noteOfflineProgressChanged() }

    /// The server will never know that this episode was watched, so Keep Next
    /// must not download it again after deleting it.
    func gaveUp(on report: PendingPlaybackReport) {
        guard let record = mainRecord(itemId: report.itemID, serverID: report.serverID) else { return }
        let isWatched = report.kind == .completion
            || OfflinePlaybackRules.isPlayed(positionTicks: report.positionTicks, runTimeTicks: record.runTimeTicks)
        guard isWatched else { return }
        noteDeliberateRemoval(itemId: report.itemID, serverID: record.serverID)
    }

    /// Positions handed over but maybe still on their downloads, by record ID:
    /// if they can't be cleared now, they are before the next send.
    private var handedOver: [String: Int64] {
        UserDefaults.standard.dictionary(forKey: Self.handedOverKey) as? [String: Int64] ?? [:]
    }

    private func forgetHandedOver() {
        let positions = handedOver
        guard !positions.isEmpty else { return }
        guard persistence.forgetPositions(positions) else {
            return logger.error("Could not clear the positions of a server's previous user")
        }
        UserDefaults.standard.removeObject(forKey: Self.handedOverKey)
        Self.noteOfflineProgressChanged()
    }

    /// A saved or synced offline position changes what the offline screens
    /// show (progress, watched, the sync badge); bump the state they observe.
    nonisolated private static func noteOfflineProgressChanged() {
        Task { @MainActor in
            DownloadManager.shared.stateVersion += 1
        }
    }

    // MARK: - Season Downloads

    func downloadSeason(episodes: [BaseItemDto], quality: DownloadQuality, serverID: String? = nil) {
        let serverID = serverID ?? SessionManager.shared.activeServerId
        guard canDownload(from: serverID) else { return }
        let inserted = episodes.filter { insertQueuedRecord(item: $0, quality: quality, serverID: serverID) }
        for episode in inserted {
            addPending(DownloadJob(item: episode, quality: quality, serverID: serverID))
        }
        // Also those that were here already.
        noteDownloadedByHand(episodes.map(\.id), serverID: serverID)
        let insertedCount = inserted.count
        guard insertedCount > 0 else { return }
        inserted.forEach { retryStore.clear(itemId: $0.id, serverID: serverID) }
        if let serverID {
            inserted.forEach { KeepNextEpisodesStore.shared.clearRemoved(itemId: $0.id, serverID: serverID) }
        }

        stateVersion += 1
        toastMessage = insertedCount == 1 ? String(localized: "Downloading 1 episode...")
            : String(localized: "Downloading \(insertedCount) episodes...")
        announceIfWaitingForNetwork(count: insertedCount)
        handOffPending()
    }

    // MARK: - Delete All

    func deleteAllDownloads() async {
        // No `await` from here to the end: what is queued later is not part of "all".
        scheduledTasks.values.forEach { $0.task.cancel() }
        DownloadTaskMap.removeAll()
        cancelForgottenTasks()
        activeDownloads = [:]
        progressDetails = [:]
        speedTrackers.removeAll()
        estimateInputs.removeAll()
        DownloadEstimateStore.clearAll()

        // Everything kept per download outside SwiftData goes with them, so
        // nothing stale reaches a later download of the same item.
        DownloadEncodingAudit.clearAll()
        DownloadSubtitleCompletion.clearAll()
        DownloadSubtitlesOnServer.clearAll()
        DownloadArtworkCompletion.clearAll()
        DownloadTimelineCompletion.clearAll()
        timelineTasks.values.forEach { $0.cancel() }
        timelineTasks.removeAll()
        timelinesAskedThisLaunch.removeAll()
        assetClaims.removeAll()
        goneThisLaunch.removeAll()
        posterlessThisLaunch.removeAll()
        requeuedForToken.removeAll()
        preparedAgain.removeAll()
        allowedAt.removeAll()
        PlexDownloadEntries.finishAll()
        Task { await clearPreparedVideos() }
        DownloadOwner.clearAll()
        UserDefaults.standard.removeObject(forKey: Self.recoveredKey)
        retriesInFlight.removeAll()
        // "Delete All" means all: Keep Next would otherwise queue the next
        // episodes of every opted-in show again at its next sync.
        KeepNextEpisodesStore.shared.removeAll()
        DownloadFoldStore.shared.removeAll()

        pendingJobs.removeAll()
        noteSignIns([:])
        pendingOrder.removeAll()
        askingServer.removeAll()
        scheduledTasks.removeAll()
        appliedSlots.removeAll()
        pendingAssetTasks.values.flatMap { $0 }.forEach { $0.cancel() }
        pendingAssetTasks.removeAll()
        retryStore.clearAll()
        pendingProgress.removeAll()
        byteCounts.removeAll()
        preparingItems.removeAll()
        lastProgressSave.removeAll()
        stopProgressTimer()

        // Delete all files
        do {
            try DownloadFileManager.deleteAllDownloads()
        } catch {
            logger.error("Could not delete all download files: \((error as NSError).code, privacy: .public)")
        }

        // Delete all records, on the main context so the list and the
        // manager's own reads see it at once.
        if let context = mainContext, let records = try? context.fetch(FetchDescriptor<DownloadedItem>()) {
            for record in records {
                if deleteFiles(itemId: record.itemId, serverID: record.serverID, record: record) {
                    context.delete(record)
                } else {
                    // Whose it was is forgotten above: never Keep Next's to delete.
                    KeepNextEpisodesStore.shared.noteQueued(recordID: record.recordID, byKeepNext: false)
                }
            }
            try? context.save()
        }
        stateVersion += 1
    }

    // MARK: - Private Helpers

    private func serverContext(for serverID: String?) -> ServerDownloadContext? {
        #if DEBUG
        if let signInForTesting {
            return signInForTesting(serverID).map { ServerDownloadContext(server: $0.server, token: $0.token) }
        }
        #endif
        let resolvedServerID = serverID ?? SessionManager.shared.activeServerId
        guard let resolvedServerID,
              let server = SessionManager.shared.servers.first(where: { $0.id == resolvedServerID }),
              Self.mayHold(serverID, server.kind),
              let token = SessionManager.shared.token(for: server) else {
            return nil
        }
        return ServerDownloadContext(server: server, token: token)
    }

    /// A download saved without a server is from before there were any but
    /// Jellyfin's, so another kind can't have it.
    static func mayHold(_ serverID: String?, _ kind: ServerKind) -> Bool {
        serverID != nil || kind == .jellyfin
    }

    private enum ServerSession {
        case signedIn(ServerDownloadContext)
        /// Saved, without a token it accepts: its downloads wait for the user
        /// to sign in.
        case signedOut
        /// No longer saved: nothing will sign in to it.
        case removed
    }

    private func serverSession(for serverID: String?) -> ServerSession {
        if let context = serverContext(for: serverID) {
            return refusedTokens[context.server.id] == context.token ? .signedOut : .signedIn(context)
        }
        #if DEBUG
        if signInForTesting != nil { return .signedOut }
        #endif
        guard let resolved = serverID ?? SessionManager.shared.activeServerId else { return .signedOut }
        // The saved entries: at launch the session may not be restored yet.
        // Unreadable, they don't say that it was removed.
        guard let saved = SessionManager.shared.savedServers else { return .signedOut }
        return saved.contains { $0.id == resolved && Self.mayHold(serverID, $0.kind) } ? .signedOut : .removed
    }

    /// Whether a server is known to be no longer saved.
    private func isRemoved(_ serverID: String?) -> Bool {
        #if DEBUG
        if signInForTesting != nil { return false }
        #endif
        guard let serverID, let saved = SessionManager.shared.savedServers else { return false }
        return !saved.contains { $0.id == serverID }
    }

    /// The user a saved server is, or was last, signed in as.
    private func currentUserID(of serverID: String?) -> String? {
        if let context = serverContext(for: serverID) { return context.server.userId }
        let resolved = serverID ?? SessionManager.shared.activeServerId
        return SessionManager.shared.savedServers?.first { $0.id == resolved }?.userId
    }

    /// Once, on the first launch that keeps owners: downloads already under
    /// way belong to the user their server is saved with, so that an update
    /// stops nobody's queue. Done as the store opens, before anything is
    /// handed over or Edit Server can be opened, and from the saved entries:
    /// the session may not be restored yet, or not at all in the background.
    /// If the entries or the store can't be read, the next launch does it.
    private func noteOwnersOnce() {
        let defaults = UserDefaults.standard
        guard storeRecovery != .inMemory, !defaults.bool(forKey: DownloadOwner.notedKey),
              let servers = SessionManager.shared.savedServers,
              let records = try? mainContext?.fetch(FetchDescriptor<DownloadedItem>()) else { return }
        for record in records where !record.isComplete && DownloadOwner.userID(recordID: record.recordID) == nil {
            guard let server = servers.first(where: { $0.id == record.serverID }) else { continue }
            DownloadOwner.set(server.userId, recordID: record.recordID)
        }
        defaults.set(true, forKey: DownloadOwner.notedKey)
    }

    /// A download's task got a 401. The task carries the token it was created
    /// with, and Jellyfin revokes that one when the user signs in again
    /// (#1112): the download goes back in the queue, and on with the current
    /// token, or waits for the user to sign in. Neither counts as a failed
    /// try. Only a token the server still accepts makes the 401 the
    /// download's own failure. (`handOffPending` stops one that belongs to
    /// another user.)
    ///
    /// Each saved token puts a download back once, so that none goes round
    /// and round: refused again, the server is asked. It is also asked about a
    /// task without its header, where the refused token is unknown.
    private func downloadRefused(taskId: Int, entry: DownloadTaskMap.Entry, sent: URLRequest?) async {
        guard isCurrent(taskId, entry) else { return }
        let (itemId, serverID, key) = (entry.itemId, entry.serverID, entry.recordID)
        var failure: DownloadFailureKind?
        switch serverSession(for: serverID) {
        case .signedOut: break
        case .removed: failure = .permanent
        case .signedIn(let context):
            let mayGoBack = requeuedForToken[key] != context.token
            let sentToken = context.source.token(sentIn: sent)
            if sentToken == .replaced, mayGoBack {
                requeuedForToken[key] = context.token
                break
            }
            let check = await withBackgroundTime("check-token") {
                await JellyfinClient.$allowsMeteredNetwork.withValue(DownloadNetworkPolicy.allowsCellular) {
                    await context.source.checkToken()
                }
            }
            switch check {
            case .accepted where sentToken == .unknown && mayGoBack: requeuedForToken[key] = context.token
            case .accepted: failure = .permanent
            case .unknown: failure = .transient
            case .refused: refusedTokens[context.server.id] = context.token
            }
        }
        // Cancelled or deleted meanwhile.
        guard isCurrent(taskId, entry) else { return }
        if let failure {
            failTask(taskId, entry: entry, message: Self.message(forHTTPStatus: 401), kind: failure)
            return
        }
        forgetTask(taskId)
        requeueInterrupted(itemId: itemId, serverID: serverID)
        recomputeSchedule()
        // In the background too, where the queue is what keeps the app going.
        handOffPending()
    }

    private static func message(forHTTPStatus status: Int) -> String {
        String(localized: "Server returned HTTP \(status)")
    }

    /// The server answered a download's task with an error, or its file can't
    /// be used. Nothing to do with a task that was cancelled meanwhile.
    private func failTask(_ taskId: Int, entry: DownloadTaskMap.Entry, message: String, kind: DownloadFailureKind) {
        guard isCurrent(taskId, entry) else { return }
        markFailed(itemId: entry.itemId, serverID: entry.serverID, message: message, kind: kind)
        clearProgress(for: entry.recordID)
        appliedSlots.removeValue(forKey: entry.recordID)
        forgetTask(taskId)
        recomputeSchedule()
        // Another one's turn, if a Plex server was preparing this one.
        if !pendingJobs.isEmpty { handOffPending() }
    }

    /// With the server's token as it is now, not as it was when a download
    /// was handed over.
    private func source(for serverID: String?) throws -> any DownloadSource {
        guard let context = serverContext(for: serverID) else { throw JellyfinError.notConfigured }
        return context.source
    }

    /// After a launch: adopts the tasks the session still holds, cancels any
    /// that belong to nothing (or duplicate another), and hands every
    /// unfinished download without a task to the session again -- with no
    /// retry attempt used and no server call needed.
    func reconnectTasks() {
        backgroundSession.getAllTasks { [weak self] tasks in
            Task { @MainActor in
                self?.reconcile(with: tasks)
            }
        }
    }

    private func reconcile(with tasks: [URLSessionTask]) {
        settleAtLaunch(tasks: tasks)
        guard let context = mainContext,
              let records = try? context.fetch(FetchDescriptor<DownloadedItem>()) else {
            // No store yet (setModelContainer runs at app start): try again
            // shortly rather than lose the reconciliation.
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(200))
                self?.reconnectTasks()
            }
            return
        }
        let plan = DownloadRelaunchReconciler.plan(
            records: records.map {
                DownloadRelaunchReconciler.Record(
                    recordID: $0.recordID,
                    status: $0.status,
                    errorMessage: $0.errorMessage,
                    hasRetryEntry: retryStore.entry(itemId: $0.itemId, serverID: $0.serverID) != nil
                )
            },
            tasks: tasks.map {
                DownloadRelaunchReconciler.SessionTask(
                    taskIdentifier: $0.taskIdentifier,
                    recordID: DownloadTaskMap.entry($0.taskIdentifier)?.recordID,
                    isLive: $0.state == .running || $0.state == .suspended,
                    bytesReceived: $0.countOfBytesReceived
                )
            },
            alreadyRecovered: []
        )

        for task in tasks where plan.cancel.contains(task.taskIdentifier) {
            forgetTask(task.taskIdentifier)
            task.cancel()
        }
        let recordsByID = Dictionary(records.map { ($0.recordID, $0) }, uniquingKeysWith: { first, _ in first })
        for task in tasks {
            guard let recordID = DownloadTaskMap.entry(task.taskIdentifier)?.recordID,
                  plan.adopt[recordID] == task.taskIdentifier else { continue }
            adopt(task, recordID: recordID, isQueued: recordsByID[recordID]?.status == .queued)
        }
        // Queue order: oldest first.
        let requeue = plan.requeue.compactMap { recordsByID[$0] }.sorted { $0.dateAdded < $1.dateAdded }
        for record in requeue {
            // Read before the reset: a record past Queued was handed over,
            // so its Original check already passed. (Read after, it was
            // always Queued, and an Original in flight at relaunch asked the
            // server again and stalled offline.)
            let originalVerified = DownloadHandOff.originalVerifiedAfterRelaunch(storedStatus: record.status)
            if record.status != .queued { setStatus(record, .queued) }
            var job = DownloadJob(record: record)
            job.originalVerified = originalVerified
            addPending(job)
        }

        hasReconciled = true
        recomputeSchedule()
        publishProgress()
        // Already active: appBecameActive came too early and left it to this.
        resumeFailedDownloads(inForeground: UIApplication.shared.applicationState == .active)
        handOffPending()
        finishBackgroundEvents()
    }

    /// The task kept going while the app was gone: pick its byte counts up
    /// rather than starting the row from "Preparing...".
    private func adopt(_ task: URLSessionTask, recordID: String, isQueued: Bool) {
        scheduledTasks[task.taskIdentifier] = ScheduledTask(
            recordID: recordID,
            host: Self.hostKey(for: task.originalRequest?.url),
            task: task
        )
        if task.countOfBytesReceived > 0 {
            byteCounts[recordID] = (task.countOfBytesReceived, task.countOfBytesExpectedToReceive)
        }
        if !isQueued {
            appliedSlots[recordID] = .downloading
        }
    }

    /// Failed downloads that only failed because the device slept, the app
    /// was suspended or the network dropped -- under builds that counted
    /// that as a failure ("Could not fetch item info") -- are queued again
    /// by themselves, once each.
    private func recoverInterruptedFailures() {
        guard let context = mainContext,
              let records = try? context.fetch(FetchDescriptor<DownloadedItem>()) else { return }
        let defaults = UserDefaults.standard
        let recovered = Set(defaults.stringArray(forKey: Self.recoveredKey) ?? [])
        let plan = DownloadRelaunchReconciler.plan(
            records: records.map {
                DownloadRelaunchReconciler.Record(
                    recordID: $0.recordID,
                    status: $0.status,
                    errorMessage: $0.errorMessage,
                    hasRetryEntry: retryStore.entry(itemId: $0.itemId, serverID: $0.serverID) != nil
                )
            },
            tasks: [],
            alreadyRecovered: recovered
        )
        let byID = Dictionary(records.map { ($0.recordID, $0) }, uniquingKeysWith: { first, _ in first })
        // Signed out of its server: its one recovery waits for the sign-in.
        let recover = plan.recover.compactMap { byID[$0] }.filter { serverContext(for: $0.serverID) != nil }
        // Remember only records that still exist, so the list can't grow forever.
        defaults.set(Array(recovered.intersection(byID.keys).union(recover.map(\.recordID))), forKey: Self.recoveredKey)
        for record in recover {
            requeueFromScratch(record)
        }
    }

    func restartAllFailed() async {
        guard let context = mainContext else { return }
        let descriptor = FetchDescriptor<DownloadedItem>()
        guard let items = try? context.fetch(descriptor) else { return }

        let failedItems = items.filter { $0.status == .failed }
        for item in failedItems {
            await retryDownload(itemId: item.itemId, serverID: item.serverID)
        }
    }

    /// Whether artwork and subtitles may be fetched now: the same rule as the
    /// video's, so Wi-Fi only means all of a download.
    private var mayFetchAssets: Bool {
        DownloadNetworkPolicy.canDownloadNow(allowCellular: DownloadNetworkPolicy.allowsCellular, network: .current)
    }

    /// An artwork or subtitle request under the video's rule, in case the
    /// network changes after `mayFetchAssets` was read.
    private func assetRequest(_ request: URLRequest) -> URLRequest {
        var request = request
        DownloadNetworkPolicy.apply(to: &request, allowCellular: DownloadNetworkPolicy.allowsCellular)
        return request
    }

    /// Artwork and subtitles for a download just handed over. Queued one
    /// download after another (a season queued at once would otherwise
    /// fire every request together), on the foreground API session --
    /// backfillAssets fetches later what the network rules held back or the
    /// app's suspension cut off. The video never waits for any of it.
    private func fetchAssets(for job: DownloadJob, context: ServerDownloadContext) {
        let previous = assetChain
        let serverID = context.server.id
        let key = downloadKey(itemId: job.itemId, serverID: serverID)
        assetChain = claimAssets(key) { [weak self] in
            await previous?.value
            guard let self, !Task.isCancelled, self.mayFetchAssets else { return }
            await self.fetchMissingAssets(for: job, context: context)
        } finished: { [weak self] in
            // The video finished first: its own backfill found this under way.
            guard let self, self.mainRecord(itemId: job.itemId, serverID: serverID)?.isComplete == true else { return }
            Task { await self.backfillAssets() }
        }
    }

    /// Whether chapters and scrubbing pictures may be fetched now: they leave
    /// the connection to a video that is downloading or playing.
    private var mayFetchTimelines: Bool {
        guard mayFetchAssets, !KeepNextEpisodesService.isPlaybackActive, let context = mainContext else { return false }
        let downloading = DownloadStatus.downloading.rawValue
        let descriptor = FetchDescriptor<DownloadedItem>(predicate: #Predicate { $0.statusRaw == downloading })
        return (try? context.fetchCount(descriptor)) == 0
    }

    /// Chapters and scrubbing pictures of a finished download, one download at
    /// a time (`backfillAssets`): an unfinished one may yet be refused. A task
    /// of its own, which the player doesn't wait for. Cancelled with the
    /// download.
    private func fetchTimeline(itemId: String, serverID: String?) async {
        guard mayFetchTimelines, let record = downloadStatus(for: itemId, serverID: serverID), let owner = record.serverID,
              lacksTimeline(record, settled: DownloadTimelineCompletion.completed()), !outOfReachThisPass.contains(owner),
              let context = serverContext(for: owner) else { return }
        let key = record.recordID
        let mayGetPictures = Date().timeIntervalSince(record.dateAdded) < DownloadTimelineCompletion.patience
        let task = Task { await saveTimeline(itemId: itemId, key: key, context: context, mayGetPictures: mayGetPictures) }
        timelineTasks[key] = task
        await task.value
        if timelineTasks[key] == task { timelineTasks.removeValue(forKey: key) }
    }

    private func lacksTimeline(_ record: DownloadedItem, settled: Set<String>) -> Bool {
        let key = record.recordID
        return record.isComplete && !settled.contains(key) && !timelinesAskedThisLaunch.contains(key) && !goneThisLaunch.contains(key)
    }

    /// `mayGetPictures`: the server may still make some, so none now isn't
    /// its last word.
    private func saveTimeline(itemId: String, key: String, context: ServerDownloadContext, mayGetPictures: Bool) async {
        do {
            let source = context.source
            let offer = try await JellyfinClient.$allowsMeteredNetwork.withValue(DownloadNetworkPolicy.allowsCellular) {
                try await source.timeline(itemID: itemId)
            }
            let saver = DownloadTimelineSaver(
                fetcher: await DownloadAssetFetcher.live(),
                folder: DownloadFileManager.itemDirectory(for: itemId, serverID: context.server.id),
                mayFetch: { self.mayFetchTimelines }, prepared: { self.assetRequest($0) })
            guard !Task.isCancelled else { return }
            let outcome = try await saver.save(offer)
            guard !Task.isCancelled else { return }
            switch outcome {
            case .later: break
            case .refused: timelinesAskedThisLaunch.insert(key)
            case .noPictures where mayGetPictures: timelinesAskedThisLaunch.insert(key)
            case .complete, .noPictures: DownloadTimelineCompletion.set(true, recordID: key)
            }
        } catch {
            guard !Task.isCancelled else { return }
            logger.error("Chapters and pictures failed for item \(itemId, privacy: .public): \(DownloadAssetFetcher.logDescription(of: error), privacy: .public)")
            switch error {
            case JellyfinError.networkError, PlexError.network, is URLError:
                outOfReachThisPass.insert(context.server.id)
            default: timelinesAskedThisLaunch.insert(key)
            }
        }
    }

    /// Runs `work` for one download as a task that is cancelled with the
    /// download, and marks its assets as being fetched until it ends.
    @discardableResult
    private func claimAssets(
        _ key: String, _ work: @escaping () async -> Void, finished: @escaping () -> Void = {}
    ) -> Task<Void, Never> {
        let claim = UUID()
        assetClaims[key] = claim
        let task = Task {
            await work()
            if assetClaims[key] == claim { assetClaims.removeValue(forKey: key) }
            if !Task.isCancelled { finished() }
        }
        pendingAssetTasks[key, default: []].append(task)
        return task
    }

    /// Runs `work` with extra time if the app leaves the foreground. It uses
    /// the API session, not the background one, so it stops when iOS suspends
    /// the app; backfillAssets repairs what was cut off.
    private func withBackgroundTime<Result>(_ name: String, _ work: () async -> Result) async -> Result {
        let time = BackgroundTime(name)
        defer { time.end() }
        return await work()
    }

    @MainActor
    private final class BackgroundTime {
        private var identifier = UIBackgroundTaskIdentifier.invalid

        init(_ name: String) {
            // Not ending it when the time is up gets the app killed.
            identifier = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in self?.end() }
        }

        func end() {
            guard identifier != .invalid else { return }
            UIApplication.shared.endBackgroundTask(identifier)
            identifier = .invalid
        }
    }

    /// Fetches the artwork and subtitle files a download is missing. Each is
    /// checked until it has everything the server can give, then never again,
    /// but for a missing poster: the server may have one by the next launch.
    /// The caller holds the download's claim (`claimAssets`).
    private func fetchMissingAssets(for job: DownloadJob, context: ServerDownloadContext) async {
        let server = context.server
        let key = downloadKey(itemId: job.itemId, serverID: server.id)
        var images = missingArtwork(for: job, context: context)
        if images.isEmpty { DownloadArtworkCompletion.markComplete(recordID: key) }
        if DownloadArtworkCompletion.isComplete(recordID: key) {
            images = posterlessThisLaunch.contains(key) ? [] : images.filter(\.isPoster)
        }
        if outOfReachThisPass.contains(server.id) { images = [] }
        let needsSubtitles = !DownloadSubtitleCompletion.isComplete(recordID: key)
        guard needsSubtitles || !images.isEmpty, !goneThisLaunch.contains(key) else { return }
        // Wi-Fi may have gone while this ran.
        defer { refreshSubtitlesWaiting() }

        await withBackgroundTime("download-assets") {
            let source = await mediaSource(itemId: job.itemId, itemType: job.itemType, server: server)
            guard !Task.isCancelled else { return }
            if case .gone = source {
                goneThisLaunch.insert(key)
                // Saved, unlike that: no note about them after a relaunch
                // until the server lists them again.
                DownloadSubtitlesOnServer.set(false, recordID: key)
                return
            }
            if case .found(let mediaSource) = source { noteSubtitles(in: mediaSource.subtitleStreams, for: key) }
            async let artwork: Void = fetchArtwork(images, key: key, source: source)
            if needsSubtitles, case .found(let mediaSource) = source {
                await fetchMissingSubtitles(for: job, source: mediaSource, context: context)
            }
            await artwork
        }
    }

    /// The poster, the backdrop and, for episodes, the series poster (for
    /// offline browsing): those not on disk yet.
    private func missingArtwork(for job: DownloadJob, context: ServerDownloadContext) -> [ImageDownload] {
        let itemId = job.itemId
        let (server, source) = (context.server, context.source)
        func image(_ request: URLRequest?, to destination: URL, keyPath: String = "", fileName: String = "") -> ImageDownload {
            ImageDownload(request: request, destination: destination, itemID: itemId, serverID: server.id,
                          keyPath: keyPath, fileName: fileName)
        }
        var images = [
            image(source.artworkRequest(.poster, itemID: itemId),
                  to: DownloadFileManager.posterPath(for: itemId, serverID: server.id),
                  keyPath: "posterFileName", fileName: "poster.jpg"),
            image(source.artworkRequest(.backdrop, itemID: itemId),
                  to: DownloadFileManager.backdropPath(for: itemId, serverID: server.id),
                  keyPath: "backdropFileName", fileName: "backdrop.jpg")
        ]
        if job.itemType == .episode, let seriesId = job.seriesId {
            images.append(image(
                source.artworkRequest(.poster, itemID: seriesId),
                to: DownloadFileManager.itemDirectory(for: itemId, serverID: server.id).appendingPathComponent("series_poster.jpg")
            ))
        }
        return images.filter { !DownloadFileManager.fileExists(at: $0.destination) }
    }

    /// `source`: "no such image" is believed only when the server just
    /// answered for the title itself (see `goneThisLaunch`).
    private func fetchArtwork(_ images: [ImageDownload], key: String, source: SourceLookup) async {
        guard !images.isEmpty else { return }
        var serverAnswers = false
        if case .found = source { serverAnswers = true }
        let results = await withTaskGroup(of: ImageResult.self) { group in
            for asset in images { group.addTask { await self.downloadImage(asset) } }
            return await group.reduce(into: [ImageResult]()) { $0.append($1) }
        }
        let settled = results.allSatisfy { $0 == .saved || ($0 == .missing && serverAnswers) }
        guard settled, !Task.isCancelled else { return }
        DownloadArtworkCompletion.markComplete(recordID: key)
        if images.contains(where: { $0.isPoster && !DownloadFileManager.fileExists(at: $0.destination) }) {
            posterlessThisLaunch.insert(key)
        }
    }

    /// Whether a poster is still to be asked for: the title's own or, for an
    /// episode, its show's.
    private func lacksPoster(_ record: DownloadedItem) -> Bool {
        guard !posterlessThisLaunch.contains(record.recordID) else { return false }
        let folder = DownloadFileManager.itemDirectory(for: record.itemId, serverID: record.serverID)
        let names = record.itemType == .episode && record.seriesId != nil ? ["poster.jpg", "series_poster.jpg"] : ["poster.jpg"]
        return names.contains { !DownloadFileManager.fileExists(at: folder.appendingPathComponent($0)) }
    }

    private enum ImageResult { case saved, missing, failed }

    private func downloadImage(_ asset: ImageDownload) async -> ImageResult {
        guard !outOfReachThisPass.contains(asset.serverID), let request = asset.request.map(assetRequest) else { return .failed }
        do {
            try await DownloadAssetFetcher.live().fetch(request, to: asset.destination)
            // With its server: an unscoped write could land on another
            // server's record of the same item id.
            if asset.keyPath == "posterFileName" {
                persistence.updatePosterFileName(itemId: asset.itemID, serverID: asset.serverID, fileName: asset.fileName)
            } else if asset.keyPath == "backdropFileName" {
                persistence.updateBackdropFileName(itemId: asset.itemID, serverID: asset.serverID, fileName: asset.fileName)
            }
            return .saved
        } catch {
            // Best-effort (images are not critical), but never silent: a trust
            // or proxy failure here used to leave every download posterless
            // with nothing in the log.
            logger.error(
                "Download artwork \(asset.keyPath, privacy: .public) failed for item \(asset.itemID, privacy: .public): \(DownloadAssetFetcher.logDescription(of: error), privacy: .public)"
            )
            if case DownloadAssetFetcher.FetchError.badStatus(let status) = error {
                return DownloadArtworkCompletion.isMissing(httpStatus: status) ? .missing : .failed
            }
            if isBackfillingAssets, let error = error as? URLError, error.code != .cancelled {
                outOfReachThisPass.insert(asset.serverID)
            }
            return .failed
        }
    }

    private enum SourceLookup {
        case found(MediaSourceInfo)
        /// 404: the title was deleted, or a proxy answered for the server.
        case gone
        case failed
    }

    /// The item's media source from playback info. For a download in flight
    /// its bitrates also feed the size estimate (see noteSource).
    private func mediaSource(itemId: String, itemType: ItemType?, server: ServerConfig) async -> SourceLookup {
        do {
            let source = try source(for: server.id)
            let info = try await JellyfinClient.$allowsMeteredNetwork.withValue(DownloadNetworkPolicy.allowsCellular) {
                try await source.playbackInfo(itemID: itemId, itemType: itemType)
            }
            guard let mediaSource = info.mediaSources?.first else { return .failed }
            let key = downloadKey(itemId: itemId, serverID: server.id)
            if pendingProgress[key] != nil {
                noteSource(mediaSource, for: key)
            }
            return .found(mediaSource)
        } catch JellyfinError.httpError(statusCode: 404), PlexError.httpStatus(404) {
            return .gone
        } catch JellyfinError.networkError, PlexError.network {
            if isBackfillingAssets, !Task.isCancelled { outOfReachThisPass.insert(server.id) }
            return .failed
        } catch {
            return .failed
        }
    }

    /// The subtitle tracks to fetch as VTT: text tracks with an index and a
    /// name, minus `skipping` (already on disk). Image-based tracks (PGS,
    /// VobSub, DVB) have no VTT form -- the server answers 500 -- so asking
    /// for them only re-failed on every launch's backfill (#824).
    nonisolated static func subtitleStreamsToFetch(_ streams: [MediaStream], skipping: Set<Int>) -> [MediaStream] {
        streams.filter { stream in
            guard !PlaybackSelection.isImageSubtitle(stream),
                  let index = stream.index, !skipping.contains(index),
                  stream.language ?? stream.displayTitle != nil else { return false }
            return true
        }
    }

    /// Downloads the item's subtitle tracks, except `skipping` (stream indexes
    /// already on disk). False if any track failed, so a caller can try again
    /// later.
    private func fetchSubtitles(
        itemId: String,
        source: MediaSourceInfo,
        context: ServerDownloadContext,
        skipping: Set<Int>
    ) async -> Bool {
        var complete = true
        let server = context.server
        let requests = context.source
        let fetcher = await DownloadAssetFetcher.live()
        for stream in Self.subtitleStreamsToFetch(source.subtitleStreams, skipping: skipping) {
            guard let index = stream.index,
                  let language = stream.language ?? stream.displayTitle else { continue }
            // A Plex server is asked where the track is.
            let found: URLRequest?
            do {
                found = try await JellyfinClient.$allowsMeteredNetwork.withValue(DownloadNetworkPolicy.allowsCellular) {
                    try await requests.subtitleRequest(itemID: itemId, streamIndex: index)
                }
            } catch {
                complete = false
                continue
            }
            guard let request = found.map(assetRequest) else { continue }
            // Wi-Fi may have gone since the last track, or the download.
            guard mayFetchAssets, !Task.isCancelled else {
                complete = false
                break
            }

            let fileName = DownloadFileManager.subtitleFileName(index: index, language: language)
            let destination = DownloadFileManager.subtitlePath(
                for: itemId,
                index: index,
                language: language,
                serverID: server.id
            )
            let displayTitle = stream.displayTitle ?? language

            do {
                try await fetcher.fetch(request, to: destination)
                persistence.addSubtitle(
                    itemId: itemId,
                    serverID: server.id,
                    language: language,
                    displayTitle: displayTitle,
                    subtitleIndex: index,
                    fileName: fileName
                )
            } catch DownloadAssetFetcher.FetchError.badStatus(let status) {
                // Normally the server could not produce VTT for this track
                // (image-based tracks are filtered out above). Retrying will
                // not change that, so it does not mark the set incomplete.
                if DownloadSubtitleCompletion.mayPass(httpStatus: status) { complete = false }
                logger.info(
                    "Subtitle \(index, privacy: .public) for item \(itemId, privacy: .public) unavailable as VTT (HTTP \(status, privacy: .public))"
                )
            } catch {
                logger.error(
                    "Subtitle \(index, privacy: .public) download failed for item \(itemId, privacy: .public): \(DownloadAssetFetcher.logDescription(of: error), privacy: .public)"
                )
                complete = false
            }
        }
        return complete
    }

    /// The player's own check as a finished download opens: fetches the
    /// subtitle files it is missing, or waits for the fetch already under way,
    /// and returns the full list when anything new arrived, else nil.
    func backfillSubtitles(itemId: String, serverID: String?) async -> [OfflineSubtitle]? {
        guard let record = downloadStatus(for: itemId, serverID: serverID), record.isComplete, let owner = record.serverID,
              !DownloadSubtitleCompletion.isComplete(recordID: record.recordID) || assetClaims[record.recordID] != nil
        else { return nil }
        let key = record.recordID
        let job = DownloadJob(record: record)
        let known = offlineSubtitles(for: itemId, serverID: owner).count
        if assetClaims[key] != nil {
            for task in pendingAssetTasks[key] ?? [] { await task.value }
        }
        // Deleted (or started over) meanwhile: fetching now would leave files
        // behind and mark it settled.
        guard !Task.isCancelled, downloadStatus(for: itemId, serverID: owner)?.isComplete == true else { return nil }
        if mayFetchAssets, assetClaims[key] == nil, let context = serverContext(for: owner) {
            await claimAssets(key) { [weak self] in
                await self?.fetchMissingAssets(for: job, context: context)
            }.value
        }
        // Read afresh: the rows were written on another context, and the main
        // one may not have them yet.
        persistence.flush()
        guard let modelContainer else { return nil }
        let context = ModelContext(modelContainer)
        guard let stored = DownloadPersistence.record(itemId: itemId, serverID: owner, in: context) else { return nil }
        let subtitles = withExtendedLifetime(context) { offlineSubtitles(of: stored) }
        return subtitles.count > known ? subtitles.sorted { $0.index < $1.index } : nil
    }

    /// The caller has the title's media source (`fetchMissingAssets`).
    private func fetchMissingSubtitles(for job: DownloadJob, source: MediaSourceInfo, context: ServerDownloadContext) async {
        let server = context.server
        let existing = offlineSubtitles(for: job.itemId, serverID: server.id)
        let isDone = await fetchSubtitles(
            itemId: job.itemId,
            source: source,
            context: context,
            skipping: Set(existing.map(\.index))
        )
        if isDone, !Task.isCancelled {
            DownloadSubtitleCompletion.markComplete(recordID: downloadKey(itemId: job.itemId, serverID: server.id))
        }
    }

    /// Fetches the artwork, subtitles, chapters and scrubbing pictures
    /// downloads still miss, one download at a time, for all but the failed
    /// ones: one still downloading may finish where there is no network.
    /// Nothing at all while the network rules hold downloads back. Runs at
    /// launch, on return to the foreground, when the network or the cellular
    /// setting changes, when a download finishes and after playing something.
    func backfillAssets() async {
        guard !isBackfillingAssets else {
            backfillAssetsAgain = true
            return
        }
        isBackfillingAssets = true
        defer {
            isBackfillingAssets = false
            outOfReachThisPass = []
        }
        await withBackgroundTime("download-assets") {
            repeat {
                backfillAssetsAgain = false
                outOfReachThisPass = []
                guard mayFetchAssets, let context = mainContext,
                      let records = try? context.fetch(FetchDescriptor<DownloadedItem>()) else { return }
                let settled = DownloadSubtitleCompletion.completed().intersection(DownloadArtworkCompletion.completed())
                let targets = records
                    .filter { $0.status != .failed && !goneThisLaunch.contains($0.recordID) }
                    .filter { !settled.contains($0.recordID) || lacksPoster($0) }
                    .map { (itemId: $0.itemId, serverID: $0.serverID) }
                for target in targets {
                    guard mayFetchAssets else { return }
                    await backfillAssets(itemId: target.itemId, serverID: target.serverID)
                }
                // Only then these, the largest: another download's subtitles
                // don't wait for them.
                let timelines = DownloadTimelineCompletion.completed()
                // Read again: some may have been deleted meanwhile.
                let finished = ((try? context.fetch(FetchDescriptor<DownloadedItem>())) ?? [])
                    .filter { lacksTimeline($0, settled: timelines) }
                    .map { (itemId: $0.itemId, serverID: $0.serverID) }
                for target in finished where !backfillAssetsAgain {
                    await fetchTimeline(itemId: target.itemId, serverID: target.serverID)
                }
            } while backfillAssetsAgain
        }
    }

    /// Skips a download whose own fetch is under way (`fetchAssets`), and is
    /// cancelled with the download like that one.
    private func backfillAssets(itemId: String, serverID: String?) async {
        // Binds a record from before servers were stored to the active one:
        // its files belong in that server's folder.
        guard let record = downloadStatus(for: itemId, serverID: serverID), record.serverID != nil,
              assetClaims[record.recordID] == nil,
              let context = serverContext(for: record.serverID) else { return }
        let job = DownloadJob(record: record)
        await claimAssets(record.recordID) { [weak self] in
            await self?.fetchMissingAssets(for: job, context: context)
        }.value
    }
}

// MARK: - URLSessionDownloadDelegate

extension DownloadManager: URLSessionDownloadDelegate {
    /// The status of a non-2xx HTTP response, else nil.
    nonisolated static func failedHTTPStatus(of response: URLResponse?) -> Int? {
        guard let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) else { return nil }
        return http.statusCode
    }

    /// The server names the file: only a plain extension is taken from it.
    nonisolated static func fileExtension(of response: URLResponse?) -> String {
        DownloadFileManager.safeExtension(
            (response?.suggestedFilename).map { ($0 as NSString).pathExtension })
    }

    /// Whether the body can be a video at all. A proxy's sign-in page comes
    /// with a 200, and used to be saved as a finished download.
    nonisolated static func canBeVideo(_ file: URL, response: URLResponse?) -> Bool {
        let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0
        return size > 0 && response?.mimeType?.lowercased() != "text/html"
    }

    // iOS deletes its temporary file once this returns, so the move happens
    // here, on the session's thread. Everything else is the main thread's
    // (`landIncoming`).
    nonisolated func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        let taskId = downloadTask.taskIdentifier
        guard let entry = DownloadTaskMap.entry(taskId) else { return }

        // A background download task reports HTTP 4xx/5xx here (not as a
        // transport error), with the error page as the "downloaded" body.
        // From somewhere else, it isn't the server's answer at all.
        if let asked = downloadTask.originalRequest?.url, PlexClient.isDownload(asked), let answered = downloadTask.response?.url,
           !CredentialRedirectPolicy.keepsCredential(from: asked, to: answered) {
            Task { @MainActor in
                self.failForGood(taskId, entry: entry, message: PlexDownloadRefusal.sentElsewhere.localizedDescription)
            }
            return
        }
        if let status = Self.failedHTTPStatus(of: downloadTask.response) {
            let sent = downloadTask.originalRequest
            Task { @MainActor in
                if status == 401 {
                    await self.downloadRefused(taskId: taskId, entry: entry, sent: sent)
                } else if [404, 503].contains(status), let sent, PlexClient.isPreparedVideo(sent.url) {
                    await self.preparedVideoIsMissing(status: status, taskId: taskId, entry: entry, sent: sent)
                } else {
                    self.failTask(taskId, entry: entry, message: Self.message(forHTTPStatus: status),
                                  kind: DownloadRetryPolicy.classify(httpStatusCode: status))
                }
            }
            return
        }
        guard Self.canBeVideo(location, response: downloadTask.response) else {
            Task { @MainActor in
                self.failTask(taskId, entry: entry, message: String(localized: "The server didn't send a video."), kind: .transient)
            }
            return
        }

        do {
            let fileExtension = Self.fileExtension(of: downloadTask.response)
            try DownloadIncoming.receive(location, attempt: entry.attempt, fileExtension: fileExtension) {
                Self.retagForAVFoundation($0, itemId: entry.itemId)
            }
        } catch {
            Task { @MainActor in
                self.failTask(taskId, entry: entry, message: String(localized: "File move failed: \(error.localizedDescription)"),
                              kind: DownloadRetryPolicy.classify(error: error))
            }
            return
        }
        Task { @MainActor in self.landIncoming() }
    }

    /// The server's stream-copy remux labels HEVC `hev1`, which AVFoundation
    /// plays as audio over a black screen (#817). This only throws when the
    /// file can't be opened or written; the player retags again before every
    /// local play (PlayerViewModel+Loading), so the download stands, but the
    /// failure is logged rather than swallowed.
    nonisolated private static func retagForAVFoundation(_ file: URL, itemId: String) {
        do {
            _ = try MP4HEVCSampleEntry.makePlayable(fileAt: file)
        } catch {
            Logger(subsystem: "com.mondominator.sashimi", category: "DownloadManager").error(
                "HEVC retag failed for item \(itemId, privacy: .public): \(error.localizedDescription, privacy: .public)"
            )
        }
    }

    nonisolated func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        // An error page is not the video.
        guard Self.failedHTTPStatus(of: downloadTask.response) == nil else { return }
        let taskId = downloadTask.taskIdentifier
        // totalBytesExpectedToWrite is -1 for transcoded content (unknown size)
        let progress = totalBytesExpectedToWrite > 0
            ? Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
            : -1 // negative signals unknown total

        Task { @MainActor in
            guard let entry = DownloadTaskMap.entry(taskId) else { return }
            let (itemId, serverID, key) = (entry.itemId, entry.serverID, entry.recordID)

            // Update in-memory progress (published on timer)
            let firstBytes = (self.byteCounts[key]?.written ?? 0) <= 0 && totalBytesWritten > 0
            self.pendingProgress[key] = progress
            self.byteCounts[key] = (totalBytesWritten, totalBytesExpectedToWrite)

            // The session started it: Queued/Preparing becomes Downloading.
            if firstBytes {
                self.recomputeSchedule()
            }

            // Throttle SwiftData writes to every 5s per item. The saved
            // fraction is the shown one (estimated when there is no length).
            let now = Date()
            let lastSave = self.lastProgressSave[key] ?? .distantPast
            if now.timeIntervalSince(lastSave) >= 5 {
                self.lastProgressSave[key] = now
                self.persistence.updateProgress(
                    itemId: itemId,
                    serverID: serverID,
                    progress: self.progressDetail(for: key).display.fraction ?? progress,
                    downloadedBytes: totalBytesWritten,
                    totalBytes: totalBytesExpectedToWrite
                )
            }
        }
    }

    nonisolated func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        guard let error else { return }
        let taskId = task.taskIdentifier

        Task { @MainActor in
            guard let entry = DownloadTaskMap.entry(taskId) else { return }
            let (itemId, serverID) = (entry.itemId, entry.serverID)
            let end = DownloadTaskEnd.resolve(
                error: error,
                appIsActive: UIApplication.shared.applicationState == .active,
                networkAllowsDownloads: DownloadNetworkPolicy.canDownloadNow(
                    allowCellular: DownloadNetworkPolicy.allowsCellular,
                    network: .current
                )
            )
            switch end {
            case .ignore, .requeue:
                // The app forgets a task before it cancels one, so a
                // cancellation still mapped here wasn't the app's: requeue it.
                self.logger.info(
                    "Download \(itemId, privacy: .public) interrupted (\((error as NSError).code, privacy: .public)); queued again"
                )
                self.forgetTask(taskId)
                self.requeueInterrupted(itemId: itemId, serverID: serverID)
            case .fail(let kind):
                self.failTask(taskId, entry: entry, message: error.localizedDescription, kind: kind)
            }
            self.recomputeSchedule()
        }
    }

    nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        // Nothing to start: every queued download already has its task.
        Task { @MainActor in
            backgroundEventsDelivered = true
            finishBackgroundEvents()
        }
    }
}
