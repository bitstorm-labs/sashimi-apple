import Combine
import Foundation
import MediaPlayer
import SwiftData
import UIKit

extension Notification.Name {
    /// Posted by DownloadManager when a download finishes and is saved.
    static let downloadDidComplete = Notification.Name("downloadDidComplete")
}

/// Keeps each opted-in show's next episodes downloaded: deletes the episodes
/// watched since they were downloaded and queues the next unwatched ones
/// through DownloadManager. Runs, debounced, when the app becomes active,
/// when the network comes back (or Wi-Fi does, with "Download over
/// Cellular" off), after playback stops and after a download completes;
/// never offline and never while something is playing. On a network the
/// download setting rules out it still clears watched episodes but queues
/// nothing, and catches up once downloads may run.
@MainActor
final class KeepNextEpisodesService {
    static let shared = KeepNextEpisodesService()

    private let store = KeepNextEpisodesStore.shared
    private var observers: [NSObjectProtocol] = []
    private var cancellables: Set<AnyCancellable> = []
    private var pending: Task<Void, Never>?
    private var isRunning = false
    private var rerunRequested = false
    private var started = false

    nonisolated private static let debounce: Duration = .seconds(3)
    /// How long a sync waits for the server to take the watched positions.
    nonisolated private static let reportLimit: Duration = .seconds(15)

    private init() {}

    func start() {
        guard !started else { return }
        started = true
        let center = NotificationCenter.default
        for name in [UIApplication.didBecomeActiveNotification, .playbackDidStop, .downloadDidComplete] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.scheduleSync() }
            })
        }
        NetworkMonitor.shared.downloadStatusPublisher
            .map { DownloadNetworkPolicy.canDownloadNow(allowCellular: DownloadNetworkPolicy.allowsCellular, network: $0) }
            .removeDuplicates()
            .filter { $0 }
            .sink { [weak self] _ in self?.scheduleSync() }
            .store(in: &cancellables)
        // A sync under way stops when its server is signed in as someone else
        // (`sync`); this one goes by the new user.
        SessionManager.shared.$servers
            .map { Dictionary($0.map { ($0.id, $0.userId) }, uniquingKeysWith: { first, _ in first }) }
            .scan((previous: [String: String](), current: [String: String]())) { (previous: $0.current, current: $1) }
            .filter { change in change.previous.contains { id, user in change.current[id].map { $0 != user } ?? false } }
            .sink { [weak self] _ in self?.scheduleSync() }
            .store(in: &cancellables)
        // A server removed (or signed out of) takes its shows' settings with
        // it. Only servers seen in this list and then gone: never a guess
        // made from a list that hasn't loaded.
        SessionManager.shared.$servers
            .map { Set($0.map(\.id)) }
            .scan((previous: Set<String>(), current: Set<String>())) { (previous: $0.current, current: $1) }
            .sink { [weak self] change in
                for serverID in change.previous.subtracting(change.current) {
                    self?.store.removeAll(serverID: serverID)
                    DownloadFoldStore.shared.removeAll(serverID: serverID)
                }
            }
            .store(in: &cancellables)
    }

    /// Debounced: a burst of triggers runs one sync.
    func scheduleSync(after delay: Duration = debounce) {
        pending?.cancel()
        pending = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self?.runSync()
        }
    }

    private func runSync() async {
        guard !isRunning else {
            rerunRequested = true
            return
        }
        isRunning = true
        defer {
            isRunning = false
            if rerunRequested {
                rerunRequested = false
                scheduleSync()
            }
        }
        guard !store.activeSettings.isEmpty, NetworkMonitor.shared.isConnected, !Self.isPlaybackActive else { return }
        let settings = store.activeSettings.map { (setting: $0, userID: Self.userID(of: $0.serverID)) }
        // A watched episode stays until the server has its position, so that
        // goes first. Playing a download always leaves one to send.
        await DownloadManager.shared.syncPendingProgress(waitingAtMost: Self.reportLimit)
        for (setting, userID) in settings {
            // Re-checked per show: playback or a lost connection mid-run stops it.
            guard NetworkMonitor.shared.isConnected, !Self.isPlaybackActive else { return }
            let mayEnqueue = DownloadNetworkPolicy.canDownloadNow(
                allowCellular: DownloadNetworkPolicy.allowsCellular,
                network: .current
            )
            await sync(setting, as: userID, mayEnqueue: mayEnqueue)
        }
    }

    /// A player session is up (its Now Playing info is set from load until
    /// teardown, PiP included). The sync waits for `.playbackDidStop` rather
    /// than touching the show being watched.
    private static var isPlaybackActive: Bool {
        MPNowPlayingInfoCenter.default().nowPlayingInfo != nil
    }

    private static func userID(of serverID: String) -> String? {
        SessionManager.shared.servers.first { $0.id == serverID }?.userId
    }

    /// Goes by what `userID` has watched, so it stops once the server is signed
    /// in as someone else: asked again after everything awaited.
    private func sync(_ setting: KeepNextEpisodesSetting, as userID: String?, mayEnqueue: Bool) async {
        func isStillTheirs() -> Bool { SessionManager.shared.isSignedIn(as: userID, toServer: setting.serverID) }
        guard isStillTheirs(), let client = SessionManager.shared.makeMediaClient(for: setting.serverID),
              let serverEpisodes = try? await client.getEpisodes(seriesId: setting.seriesId),
              isStillTheirs(),
              // The setting may have changed while the episodes loaded.
              let current = store.setting(serverID: setting.serverID, seriesId: setting.seriesId) else { return }

        let records = DownloadManager.shared.seriesRecords(seriesId: setting.seriesId, serverID: setting.serverID)
        // On a Plex server only what this queued itself is deleted. Jellyfin
        // shows had the setting before that was noted: there any will do.
        let onlyQueuedHere = client.kind == .plex
        let plan = KeepNextEpisodesPlanner.plan(
            episodes: serverEpisodes.map(Self.plannerEpisode),
            downloads: records.map { record in
                var download = Self.plannerDownload(record)
                download.mayDelete = !onlyQueuedHere || store.wasQueuedHere(recordID: record.recordID)
                return download
            },
            count: current.count,
            removedByUser: store.removedEpisodes(serverID: setting.serverID, seriesId: setting.seriesId)
        )
        guard !plan.isEmpty else { return }

        let manager = DownloadManager.shared
        for itemId in plan.delete {
            guard isStillTheirs() else { return }
            // Its own clean-up of a watched episode, not the user's delete.
            await manager.deleteDownload(itemId: itemId, serverID: setting.serverID, userInitiated: false)
        }
        // Wi-Fi only and not on Wi-Fi: don't even queue; the network
        // subscription in start() runs the sync again once downloads may.
        guard mayEnqueue, isStillTheirs(),
              // The server may have been removed, or the show turned off, since.
              store.setting(serverID: setting.serverID, seriesId: setting.seriesId) != nil else { return }
        let byID = Dictionary(serverEpisodes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for itemId in plan.enqueue {
            guard let episode = byID[itemId] else { continue }
            manager.enqueueDownload(item: episode, quality: current.quality, serverID: setting.serverID, byKeepNext: true)
        }
    }

    private static func plannerEpisode(_ episode: BaseItemDto) -> KeepNextEpisodesPlanner.Episode {
        KeepNextEpisodesPlanner.Episode(
            id: episode.id,
            isSpecial: BulkDownloadPlanner.isSpecial(episode),
            isPlayed: episode.userData?.played ?? false,
            lastPlayedDate: DateFormatting.parseDate(episode.userData?.lastPlayedDate)
        )
    }

    private static func plannerDownload(_ record: DownloadedItem) -> KeepNextEpisodesPlanner.Download {
        let runTime = record.runTimeTicks ?? 0
        let watchedLocally = runTime > 0
            && Double(record.lastPlaybackPositionTicks) / Double(runTime) >= DownloadWatchPolicy.playedFraction
        return KeepNextEpisodesPlanner.Download(
            itemId: record.itemId,
            dateAdded: record.dateAdded,
            isWatchedLocally: watchedLocally || DownloadManager.shared.isWatchedUnsent(record),
            hasUnsentProgress: DownloadManager.shared.hasUnsentPosition(record)
        )
    }
}

extension DownloadManager {
    /// Every download record (any status) of a show's episodes on a server,
    /// newest first.
    func seriesRecords(seriesId: String, serverID: String) -> [DownloadedItem] {
        guard let modelContainer else { return [] }
        let descriptor = FetchDescriptor<DownloadedItem>(
            predicate: #Predicate { $0.serverID == serverID && $0.seriesId == seriesId },
            sortBy: [SortDescriptor(\.dateAdded, order: .reverse)]
        )
        return (try? ModelContext(modelContainer).fetch(descriptor)) ?? []
    }

    /// The quality the show was last downloaded at, if it ever was.
    func latestQuality(seriesId: String, serverID: String) -> DownloadQuality? {
        seriesRecords(seriesId: seriesId, serverID: serverID).first?.downloadQuality
    }
}
