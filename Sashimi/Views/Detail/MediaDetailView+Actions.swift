import os
import SwiftUI

private let logger = Logger(subsystem: "com.mondominator.sashimi", category: "MediaDetailView")

extension MediaDetailView {
    func queueServerMedia(_ source: ServerMediaResult) {
        pendingServerMedia = source
        showingPersonDetail = nil
    }

    func presentPendingServerMedia() {
        guard let source = pendingServerMedia else { return }
        pendingServerMedia = nil
        selectedServerMedia = source
    }

    /// The client for the server this page shows: the active server's, or, for
    /// a scoped page of another saved server, that server's. Never
    /// `JellyfinClient.shared` by name, which is the wrong one while a Plex
    /// server is active.
    var client: any MediaServerClient {
        session.screenClient(forServerID: serverID)
    }

    /// What this page's server supports: Plex has no delete, favorites,
    /// metadata refresh, lists or person pages.
    var capabilities: ServerCapabilities {
        session.capabilities(forServerID: serverID)
    }

    /// Refresh Metadata / Delete for this viewer (administrators; `CanDelete`).
    var serverActions: ItemServerActions {
        session.itemServerActions(for: item, serverID: serverID)
    }

    func deleteItem() async {
        guard serverActions.delete else { return }
        do {
            // Jellyfin-only (`serverActions.delete` is false for Plex).
            try await JellyfinClient.shared.deleteItem(itemId: item.id)
            ToastManager.shared.show(String(localized: "Item deleted"), type: .success)
            // Small delay to let the toast appear before dismissing
            try? await Task.sleep(for: .milliseconds(500))
            await MainActor.run {
                dismiss()
            }
        } catch {
            ToastManager.shared.show(String(localized: "Failed to delete: \(error.localizedDescription)"))
        }
    }

    func refreshItemState() async {
        do {
            let refreshedItem = try await client.getItem(itemId: item.id)

            isWatched = refreshedItem.userData?.played ?? false
            hasProgress = refreshedItem.progressPercent > 0 && !(refreshedItem.userData?.played ?? false)
            isFavorite = refreshedItem.userData?.isFavorite ?? false
        } catch {
            // Non-critical: the buttons keep their last state.
            logger.error("Refreshing item state failed: \(error.localizedDescription, privacy: .public)")
        }

        // Watching an episode changes which one is next, and whether the strip
        // should show a checkmark. loadContent() is bound to .task, which does
        // NOT re-run here: the player is a fullScreenCover, so it never removed
        // this view and .task never re-fires. Without this the button still read
        // "Play S1:E1" after finishing S1:E1, and pressing it replayed it.
        if isSeries || isEpisode {
            await loadContent()
        }
    }

    /// Optimistic favorite toggle (reverts on failure), matching toggleWatched.
    func toggleFavorite() async {
        guard capabilities.favorites, !isSendingFavorite else { return }
        isSendingFavorite = true
        defer { isSendingFavorite = false }
        let newState = !isFavorite
        isFavorite = newState
        do {
            if newState {
                try await client.markFavorite(itemId: item.id)
            } else {
                try await client.removeFavorite(itemId: item.id)
            }
            ToastManager.shared.show(
                newState ? String(localized: "Added to Favorites") : String(localized: "Removed from Favorites"), type: .success
            )
        } catch {
            isFavorite = !newState
            ToastManager.shared.show(String(localized: "Failed to update favorite"))
        }
    }

    func refreshMetadata() async {
        guard serverActions.refreshMetadata else { return }
        isRefreshing = true
        do {
            // Refresh metadata on server
            try await JellyfinClient.shared.refreshMetadata(itemId: item.id)
            ToastManager.shared.show(String(localized: "Metadata refresh started"), type: .info)

            // Wait a moment for server to process
            try await Task.sleep(for: .seconds(2))

            // Reload content to pick up new metadata/images
            DetailLogo.forgetMissing()
            await loadContent()

            // Force image views to reload by changing the refresh ID
            refreshID = UUID()
        } catch {
            ToastManager.shared.show(String(localized: "Failed to refresh metadata"))
        }
        isRefreshing = false
    }

    /// Play the item's local trailer inline. The button only appears when a
    /// local trailer exists (LocalTrailerCount > 0), matching Roku.
    private func playLocalTrailer() async {
        DetailAmbience.stopForPlayback()
        do {
            if let trailer = try await client.getLocalTrailers(itemId: item.id).first {
                selectedEpisode = trailer
                startFromBeginning = true
                showingPlayer = true
            }
        } catch {
            ToastManager.shared.show(String(localized: "Couldn't play the trailer"))
        }
    }

    /// Shuffle: play a random episode of this series.
    private func shuffleEpisode() async {
        let seriesId = isSeries ? item.id : (item.seriesId ?? item.id)
        do {
            if let ep = try await client.getRandomItem(parentId: seriesId, itemTypes: [.episode]) {
                selectedEpisode = ep
                startFromBeginning = false
                DetailAmbience.stopForPlayback()
                showingPlayer = true
            }
        } catch {
            ToastManager.shared.show(String(localized: "Couldn't shuffle. Try again."))
        }
    }

    // MARK: - Action Buttons

    /// Play, Start Over, Shuffle, Trailer, Watched, Add to List, More (#760). Series and
    /// Season navigation and Add to Channel are in More.
    var actionButtonsRow: some View {
        HStack(spacing: 30) {
            ForEach(mainRowActions, id: \.self) { action in
                actionButton(action)
                    .focused($rowFocus, equals: action)
            }
            Spacer()
        }
    }

    var mainRowActions: [DetailRowAction] {
        DetailRowAction.mainRow(
            for: item.type,
            hasProgress: isSeries ? (nextEpisodeToPlay?.userData?.playbackPositionTicks ?? 0) > 0 : hasProgress,
            hasTrailer: (item.localTrailerCount ?? 0) > 0,
            supportsDownloads: false,
            // Lists live on the active server only.
            supportsLists: (serverID == nil || serverID == session.activeServerId) && capabilities.lists,
            // Stays until the focus is off it.
            offersPlay: !isSeries || nextPlay.offersPlay || rowFocus == .play
        )
    }

    @ViewBuilder
    private func actionButton(_ action: DetailRowAction) -> some View {
        switch action {
        case .play:
            playButton
        case .startOver:
            ActionButton(title: String(localized: "Start Over"), icon: "arrow.counterclockwise", isPrimary: false) {
                // A series starts its next episode over.
                selectedEpisode = isSeries ? nextEpisodeToPlay : nil
                startFromBeginning = true
                DetailAmbience.stopForPlayback()
                showingPlayer = true
            }
        case .shuffle:
            ActionButton(title: String(localized: "Shuffle"), icon: "shuffle", isPrimary: false) {
                Task { await shuffleEpisode() }
            }
        case .trailer:
            // Only when a local trailer exists (Trailarr), played inline. No
            // remote (YouTube) hand-off, matching Roku.
            ActionButton(title: String(localized: "Trailer"), icon: "film", isPrimary: false) {
                Task { await playLocalTrailer() }
            }
        case .watched:
            ActionButton(
                title: String(localized: "Watched"),
                spokenTitle: isWatched ? String(localized: "Mark as Unwatched") : String(localized: "Mark Watched"),
                icon: isWatched ? "checkmark.circle.fill" : "checkmark.circle",
                isActive: isWatched
            ) {
                Task { await toggleWatched() }
            }
        case .download:
            EmptyView()
        case .addToList:
            ActionButton(title: String(localized: "Add to List"), icon: "text.badge.plus", isPrimary: false) {
                showingAddToList = true
            }
        case .more:
            moreMenu
        }
    }

    /// A series plays its next episode; anything else plays itself.
    @ViewBuilder
    private var playButton: some View {
        if isSeries {
            ActionButton(
                title: seriesPlayTitle,
                icon: "play.fill",
                isPrimary: true,
                expectedTitle: nextPlay == .finding ? String(localized: "Play S\(String(1)):E\(String(1))") : nil
            ) {
                finishPlayPress(playPress.press(nextPlay))
            }
        } else {
            ActionButton(title: hasProgress ? String(localized: "Resume") : String(localized: "Play"), icon: "play.fill", isPrimary: true) {
                startFromBeginning = false
                DetailAmbience.stopForPlayback()
                showingPlayer = true
            }
        }
    }

    /// "Play S1:E1" or "Resume S1:E1"; "Play" until the episode is known.
    private var seriesPlayTitle: String {
        guard let episode = nextEpisodeToPlay else { return String(localized: "Play") }
        let season = String(episode.parentIndexNumber ?? 1)
        let number = String(episode.indexNumber ?? 1)
        return (episode.userData?.playbackPositionTicks ?? 0) > 0
            ? String(localized: "Resume S\(season):E\(number)")
            : String(localized: "Play S\(season):E\(number)")
    }

    func finishPlayPress(_ outcome: PlayPress.Outcome<BaseItemDto>) {
        switch outcome {
        case .wait: break
        case .tell(let message): ToastManager.shared.show(message)
        case .lookAgain:
            // By the page's own task, which Back ends.
            nextPlay = .finding
            loadAttempt += 1
        case .play(let episode):
            selectedEpisode = episode
            startFromBeginning = false
            DetailAmbience.stopForPlayback()
            showingPlayer = true
        }
    }

    private func toggleWatched() async {
        let newState = !isWatched
        let previousProgress = hasProgress
        isWatched = newState
        if newState {
            // When marking as watched, clear progress (it's complete)
            hasProgress = false
        }
        do {
            try await PlaybackReportDelivery.shared.mark(
                item.id, played: newState, hasEpisodes: item.hasEpisodes, on: serverID, through: client)
        } catch {
            isWatched = !newState
            hasProgress = previousProgress
            ToastManager.shared.show(String(localized: "Failed to update watched status"))
        }
    }
}
