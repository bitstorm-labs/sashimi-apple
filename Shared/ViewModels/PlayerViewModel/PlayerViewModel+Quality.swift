import Foundation
import AVFoundation

/// Why the stream is being renegotiated mid-playback. Every case goes through
/// the same rebuild (`PlayerViewModel.rebuildStream`): tear the player down,
/// ask the server again, resume where the viewer was.
enum StreamChange: Equatable {
    case quality(QualityOption)
    /// A different audio stream. A transcode or remux carries one audio
    /// track, mapped server-side, so switching it means a new stream (#590).
    case audio(name: String)
    /// An image subtitle (PGS, VobSub) to burn into the picture (#595).
    case burnInSubtitle(name: String)
    /// A text subtitle the stream carries as its own rendition (Plex's
    /// segmented WebVTT). Nothing is burned in.
    case streamSubtitle(name: String)
    /// Back to a stream with no burned-in subtitle.
    case removeBurnedInSubtitle
    /// Back to a stream with no subtitle rendition (Plex text).
    case removeStreamSubtitle
    /// Auto started on an unmeasured default and a measurement has since
    /// landed that carries a better stream (#631).
    case bandwidthMeasured
    /// The device moved to cellular (or another metered network) under an
    /// Auto stream (#1089).
    case meteredNetwork
    /// The smaller stream asked for on a metered network didn't work.
    case earlierStream(EarlierStream)
    /// mpv failed and the item is rebuilt on mpv again or on AVPlayer
    /// (`EngineFallbackPolicy`). Nothing is shown: the viewer only sees the
    /// picture come back.
    case engineFallback(reason: String)
    /// An AirPlay receiver has taken the video and needs its own stream.
    case airPlay(ReceiverStream, afterFailure: Bool)
    /// It didn't play that one either: the video goes on here.
    case airPlayRefused
    /// AirPlay was turned off.
    case airPlayEnded

    /// Shown while the rebuild is in flight. Nil shows nothing.
    func startNotice(quality: QualityOption) -> String? {
        switch self {
        case .quality: return String(localized: "Switching to \(quality.menuTitle)…")
        case .audio(let name): return String(localized: "Switching audio to \(name)…")
        case .burnInSubtitle(let name), .streamSubtitle(let name): return String(localized: "Loading subtitles: \(name)…")
        case .removeBurnedInSubtitle, .removeStreamSubtitle: return String(localized: "Switching subtitles…")
        case .bandwidthMeasured: return String(localized: "Improving quality for your connection…")
        case .meteredNetwork: return String(localized: "Lowering quality for your connection")
        case .earlierStream, .engineFallback, .airPlay, .airPlayRefused, .airPlayEnded: return nil
        }
    }

    /// Takes the in-stream subtitle out (so a server that stores track
    /// picks, Plex, is told "none").
    var removesSubtitle: Bool {
        self == .removeBurnedInSubtitle || self == .removeStreamSubtitle
    }

    var diagnosticName: String {
        switch self {
        case .quality: return "quality"
        case .audio: return "audio"
        case .burnInSubtitle: return "subtitle-burn-in"
        case .streamSubtitle: return "subtitle-in-stream"
        case .removeBurnedInSubtitle: return "subtitle-burn-in-removed"
        case .removeStreamSubtitle: return "subtitle-in-stream-removed"
        case .bandwidthMeasured: return "bandwidth-upgrade"
        case .meteredNetwork: return "metered-network"
        case .earlierStream: return "earlier-stream"
        case .engineFallback: return "engine-fallback"
        case .airPlay(let stream, let afterFailure): return "airplay-\(stream.rawValue)\(afterFailure ? "-after-failure" : "")"
        case .airPlayRefused: return "airplay-refused"
        case .airPlayEnded: return "airplay-ended"
        }
    }
}

extension PlayerViewModel {
    /// Whether a stream rebuild asks the server for a transcode: a capped
    /// tier, so the pick takes effect. Never for Auto or Original, nor for an
    /// engine fallback (which plays the way AVPlayer would have from the start).
    nonisolated static func rebuildForcesTranscode(quality: QualityOption, change: StreamChange) -> Bool {
        quality != .auto && quality != .original && !change.isEngineFallback
    }

    func changeQuality(_ quality: QualityOption) async {
        // A rebuild refuses while another transition holds the player. The
        // menu has already closed on the pick, so say it did not take rather
        // than leave the viewer waiting for a switch that never comes.
        if await !rebuildStream(for: .quality(quality)) {
            showPlaybackNotice(String(localized: "Still switching. Try again in a moment."))
        }
    }

    /// Renegotiates the current item's stream and resumes at the same
    /// position. Returns false when a transition was already in flight and
    /// nothing was done.
    @discardableResult
    func rebuildStream(for change: StreamChange) async -> Bool {
        guard !transitionState.isTransitioning, let item = currentItem else { return false }
        // Stream rebuilds replace the same mutable player as episode
        // transitions. Claim the shared lock before the first await so two
        // rapid menu selections cannot tear down and recreate the player out
        // of order.
        transitionState.isTransitioning = true
        isChangingQuality = true
        defer {
            isChangingQuality = false
            finishTransition()
        }
        if change == .meteredNetwork { beginLowering() } else { automaticSwitch.earlier = nil }
        await replaceStream(for: change, item: item)
        return true
    }

    /// `rebuildStream` for a caller that already holds the transition.
    func replaceStream(for change: StreamChange, item: BaseItemDto) async { // swiftlint:disable:this function_body_length
        let earlier = change.earlierStream
        if let earlier {
            // One try per title: whatever was wrong would only interrupt it
            // again ten seconds from now.
            automaticSwitch.loweringFailed = true
            automaticSwitch.earlier = nil
            selectedQuality = earlier.quality
            autoSteppedDown = earlier.autoSteppedDown
        } else {
            automaticSwitch.isPaused = (change.keepsPause || automaticSwitch.isRunning) && playbackIsPaused() == true
        }
        automaticSwitch.isRunning = change.isAutomatic
        defer { automaticSwitch.isRunning = false }

        // Where the viewer is. Not the item's clock alone: a second change
        // made while the first rebuild is still loading reads zero there, and
        // the real position is the pending resume point (#593).
        let positionTicks = change.followsReceiverFailure ? receiver.placeTicks : livePositionTicks() ?? 0

        advancePlaybackAttemptForSameItem(itemID: item.id)
        diag(.qualityChange, [
            PlayerDiagnostics.field("change", change.diagnosticName),
            PlayerDiagnostics.field("from", selectedQuality.rawValue),
            PlayerDiagnostics.field("item", item.id),
            PlayerDiagnostics.field("positionSeconds", Double(positionTicks) / 10_000_000)
        ] + (change.newQuality.map { [PlayerDiagnostics.field("to", $0.rawValue)] } ?? []))

        if let quality = change.newQuality {
            selectedQuality = quality
        }
        let quality = selectedQuality
        let attempt = playbackAttempt
        // Visible confirmation: the rebuild takes seconds and, without this,
        // nothing on screen said the pick had registered.
        if let notice = conversionNotice(for: change) ?? change.startNotice(quality: quality) {
            showPlaybackNotice(notice, duration: nil)
        }

        // Stop current playback
        diag(.teardown, [
            PlayerDiagnostics.field("reason", PlayerDiagnostics.TeardownReason.qualityChange.rawValue),
            PlayerDiagnostics.field("change", change.diagnosticName),
            PlayerDiagnostics.field("item", item.id)
        ])
        silencePlayer()
        progressReportTask?.cancel()
        subtitleLoadTask?.cancel()
        // Episode ordering belongs to the item, not the stream. Leave its
        // in-flight lookup alive when replacing the player for this same item.
        cleanupSegmentTracking()
        subtitleManager.clear()
        // Reset the menu selection alongside the overlay — the re-apply
        // below sets it back when it finds a match in the new source, and
        // without this a failed match would leave the menu showing a track
        // that isn't rendering.
        selectedSubtitleTrackId = "off"

        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }

        invalidatePlayerObservers()
        retirePlayer(forReload: true)
        isLoading = true

        // Armed now, before anything awaits, and applied by the status
        // observer once the new item is ready. A pre-ready seek is silently
        // dropped on HLS/transcode streams, and until the seek lands this is
        // the only record of where the viewer is: leaving mid-rebuild used to
        // report position 0 and wipe the server's resume point (#593).
        if positionTicks > 0 {
            pendingResumeTicks = positionTicks
            diag(.seek, [
                PlayerDiagnostics.field("phase", "stream-change-armed"),
                PlayerDiagnostics.field("targetSeconds", Double(positionTicks) / 10_000_000)
            ])
        }

        endOutgoingSessionForRebuild(itemID: item.id, positionTicks: positionTicks)

        // Kill the old transcode session before requesting a new one, so the
        // server isn't left encoding a stream nobody is watching.
        await stopActiveEncodingIfNeeded(reason: .qualityChange)
        guard playbackAttempt == attempt, !Task.isCancelled else {
            retireRebuildIfStillOwned(attempt: attempt)
            return
        }
        // Done during the rebuild bumps the attempt; without the generation
        // setupPlayer would go on to build a player (and a server transcode)
        // for a screen that has already closed.
        let generation = PlaybackGeneration(itemID: item.id, attempt: attempt)

        do {
            // An explicit non-Auto pick forces a transcode so the selection
            // visibly takes effect: the tiers are caps, and a direct-played
            // source under the cap would otherwise make the pick a no-op.
            // Original is no cap: it plays the file directly (setupPlayer).
            // The audio and subtitle streams to ask for are resolved inside
            // setupPlayer, from the session's picks.
            clearsStoredSubtitle = change.removesSubtitle
            defer { clearsStoredSubtitle = false }
            try await withLoadDeadline {
                try await self.setupPlayer(
                    for: item,
                    maxBitrate: earlier?.bitrateCap ?? quality.maxBitrate,
                    maxWidth: earlier?.shape.maxWidth ?? quality.maxWidth,
                    // An engine fallback plays the item the way AVPlayer
                    // would have from the start: the normal profile.
                    forceTranscode: earlier?.shape.forceTranscode
                        ?? Self.rebuildForcesTranscode(quality: quality, change: change),
                    allowVideoStreamCopy: earlier?.shape.allowVideoStreamCopy ?? true,
                    expectedPlaybackGeneration: generation
                )
            }
            guard playbackAttempt == attempt, !Task.isCancelled else {
                retireRebuildIfStillOwned(attempt: attempt)
                return
            }
            if let earlier { activeCapIsUnmeasuredDefault = earlier.capIsUnmeasuredDefault }
            isLoading = false
            if let notice = conversionNotice(for: change) ?? finishNotice(for: change) {
                showPlaybackNotice(notice, duration: change == .airPlayRefused ? .seconds(8) : .seconds(4))
            } else {
                clearPlaybackNotice()
            }
            updateNowPlayingInfo(item: item)

            // Re-apply the session's subtitle selection on the rebuilt
            // player — the overlay was cleared along with the old player.
            // Match by content, not raw index: the new media source's stream
            // indexes may differ from the old one's. When there was no manual
            // pick this session, fall back to the Settings preference (which
            // is what selected the subtitles that were just cleared).
            if !applySessionSubtitlePreference() {
                applyPreferredSubtitles()
            }
            // Audio needs the same treatment: the rebuilt player starts on the
            // asset's default track, so without this a manual pick silently
            // reverted while the menu still showed it selected.
            if await !applySessionAudioPreference() {
                await applyPreferredAudioLanguage()
            }

            // Resume playback and tracking. Segments belong to the ITEM, but
            // cleanupSegmentTracking() cleared them with the player, and
            // fetchSegments is otherwise only called from loadMedia -- so
            // without this the observer runs against an empty array and skip
            // intro/credits stays dead for the rest of the episode.
            await fetchSegments(itemId: item.id, expectedGeneration: generation)
            // Done while the tracks and segments were fetched: no progress
            // timer or play() for a player that has already been retired.
            guard playbackAttempt == attempt, !Task.isCancelled else {
                retireRebuildIfStillOwned(attempt: attempt)
                return
            }
            startProgressReporting()
            setupSegmentTracking()
            logAndPlay(positionTicks: positionTicks, startsPaused: change.isAutomatic && automaticSwitch.isPaused)
            scheduleStreamInfoRefresh(for: PlaybackGeneration(itemID: item.id, attempt: attempt))
        } catch {
            // Overtaken (Done, a newer load): not this rebuild's error to show.
            guard playbackAttempt == attempt, !Task.isCancelled else {
                retireRebuildIfStillOwned(attempt: attempt)
                return
            }
            if await replaceFailedStream(of: item, after: change, error: error) { return }
            clearPlaybackNotice()
            diagFailure(.loadFailed, [
                PlayerDiagnostics.field("phase", "stream-change"),
                PlayerDiagnostics.field("change", change.diagnosticName),
                PlayerDiagnostics.field("item", item.id)
            ] + PlayerDiagnostics.fields(for: error))
            self.error = error
            self.errorMessage = error.localizedDescription
            isLoading = false
        }
    }

    /// The stale exit of a rebuild. Still this rebuild's attempt means only
    /// its task was cancelled, so the player it built has no other owner and
    /// is retired rather than left buffering with its transcode running.
    /// When the attempt has moved on, whoever moved it (Done, a newer load)
    /// already retired this player and may own the current one.
    private func retireRebuildIfStillOwned(attempt: Int) {
        guard playbackAttempt == attempt else { return }
        invalidatePlayerObservers()
        retirePlayer()
        clearPlaybackNotice()
        isLoading = false
    }

    /// Before a rebuild (stream change or recovery) replaces the play
    /// session: Plex keys sessions by identifier, so the outgoing one needs
    /// its own stopped timeline, or the server lists it as a paused session
    /// that never ends (seen on a real Apple TV after subtitle picks).
    /// Jellyfin keys sessions by device and the new session's reports carry
    /// on from this one, so it gets nothing extra.
    ///
    /// Sent without waiting: a slow server would otherwise hold the rebuild
    /// (or a recovery) for the request's whole timeout before the new stream
    /// is even asked for. The report is persisted when the task starts, ahead
    /// of its network attempt, and a failure is retried by the delivery
    /// layer, as for any report.
    func endOutgoingSessionForRebuild(itemID: String, positionTicks: Int64) {
        guard client.kind == .plex, let outgoingSession = playSessionId else { return }
        let reporter = playbackReporter
        outgoingSessionEndTask = Task { @MainActor in
            await reporter.endSession(itemID: itemID, positionTicks: positionTicks, playSessionID: outgoingSession)
        }
    }

    /// The viewer asked for "Always Play Original", and the subtitle just
    /// picked can only be shown by converting the video. Says so for the whole
    /// switch and a moment after, in place of the subtitle's name. Plex's text
    /// subtitles travel beside the video, so they don't count.
    private func conversionNotice(for change: StreamChange) -> String? {
        guard playbackSettings.forceDirectPlay, case .burnInSubtitle = change else { return nil }
        return String(localized: "Converting this video to show these subtitles.")
    }

    private func finishNotice(for change: StreamChange) -> String? {
        switch change {
        case .quality, .bandwidthMeasured, .meteredNetwork: return String(localized: "Quality: \(qualityStatusLabel)")
        case .audio(let name): return String(localized: "Audio: \(name)")
        case .burnInSubtitle(let name), .streamSubtitle(let name): return String(localized: "Subtitles: \(name)")
        case .airPlayRefused: return String(localized: "The AirPlay device couldn't play this video. Playing it here instead.")
        case .removeBurnedInSubtitle, .removeStreamSubtitle, .earlierStream, .engineFallback, .airPlay, .airPlayEnded: return nil
        }
    }
}

extension PlayerViewModel {
    /// How long a stream started on an unmeasured default keeps waiting for
    /// the probe. The probe's whole retry schedule fits inside it.
    static let bandwidthUpgradeWaitLimit: Duration = .seconds(90)

    /// Watches for a bandwidth measurement under a stream Auto had to start
    /// on an unmeasured default, and rebuilds it once at the current position
    /// if the measurement carries a meaningfully better stream (#631). Audio
    /// and subtitle picks carry over through the normal rebuild path.
    func watchForMeasuredBandwidth(generation: PlaybackGeneration) {
        bandwidthUpgradeTask?.cancel()
        // Only where Auto adapts (Jellyfin and Plex both measure their link).
        guard client.capabilities.adaptiveQuality, !bandwidthUpgradeDone else { return }
        let client = self.client
        let hasStalled = recoveryAttempts > 0 || qualityStepDowns > 0
        bandwidthUpgradeTask = Task { [weak self] in
            // A player on a server the session never probed (another saved
            // server) still gets one measurement, and a round that failed some
            // minutes ago gets another go (#1090). Not under a stream that
            // stalled: the sample would take what the link has left.
            if !hasStalled { await client.startBandwidthMeasurementIfDue() }
            await client.waitForAnyBandwidthMeasurement(upTo: Self.bandwidthUpgradeWaitLimit)
            while !Task.isCancelled {
                guard let self, self.isCurrentPlaybackGeneration(generation) else { return }
                let status = await client.bandwidthStatus
                guard !Task.isCancelled, self.isCurrentPlaybackGeneration(generation) else { return }
                let decision = self.upwardRenegotiation(measuredCap: status.isMeasured ? status.cap : nil)
                switch decision {
                case .none:
                    return
                case .after(let seconds):
                    try? await Task.sleep(for: .seconds(seconds))
                case .now:
                    self.bandwidthUpgradeDone = true
                    self.bandwidthUpgradeTask = nil
                    self.diag(.qualityChange, [
                        PlayerDiagnostics.field("change", StreamChange.bandwidthMeasured.diagnosticName),
                        PlayerDiagnostics.field("fromCap", self.activeBitrateCap),
                        PlayerDiagnostics.field("measuredCap", status.cap)
                    ])
                    // Unstructured, like the stall watchdog's recovery: the
                    // rebuild's teardown cancels this watcher, and that
                    // cancellation must not reach the rebuild's own awaits.
                    Task { await self.rebuildStream(for: .bandwidthMeasured) }
                    return
                }
            }
        }
    }

    /// The viewer chose Auto: Auto itself, or a tier a stall step-down put in
    /// place of it. A quality the viewer picked is never overridden.
    var isViewerOnAuto: Bool {
        playbackSettings.maxBitrate == 0 && (selectedQuality == .auto || autoSteppedDown)
    }

    /// One access-log reading. It always counts for this item; it is
    /// remembered as the link's rate only when the stream copies the file's
    /// video (#717), comes from the server, not a download, and has not been on
    /// a metered network (the log adds up what both links carried). Readings over
    /// too little video are dropped either way.
    func noteSustainedReading(bitsPerSecond: Double, bytesTransferred: Int64) async {
        itemSustainedReadings = BandwidthMeasurementStore.addingSustainedSample(
            to: itemSustainedReadings, bitsPerSecond: bitsPerSecond, bytesTransferred: bytesTransferred
        )
        guard readingsMeasureLink, !isOfflinePlayback,
              !NetworkConnectionMonitor.shared.wasMetered(since: streamStartedAt) else { return }
        await client.recordSustainedThroughput(bitsPerSecond: bitsPerSecond, bytesTransferred: bytesTransferred)
    }

    /// The sustained rate an upgrade decision trusts: the remembered one
    /// while the stream copies its video, this item's own readings during a
    /// re-encode (they are only floors, but the remembered rate says nothing
    /// about what the encoder can keep up with).
    func sustainedBitrateForUpgrade(remembered: Int?) -> Int? {
        readingsMeasureLink ? remembered : itemSustainedReadings.min()
    }

    /// After a fresh speed reading: when the link now carries much more than
    /// the stream Auto (or its step-down) is playing, go back to Auto at the
    /// current position; the rebuild's PlaybackInfo pass then picks the best
    /// stream the link carries -- the untouched source if it fits. Runs for
    /// the whole session, behind the adaptive cool-down. "Not yet" waits for
    /// the next reading.
    func considerSustainedUpgrade(now: Date = Date()) {
        guard client.capabilities.adaptiveQuality, !adaptiveUpgradeInFlight,
              let generation = currentItem.map({ PlaybackGeneration(itemID: $0.id, attempt: playbackAttempt) })
        else { return }
        adaptiveUpgradeInFlight = true
        let client = self.client
        Task { [weak self] in
            let status = await client.bandwidthStatus
            guard let self else { return }
            guard self.isCurrentPlaybackGeneration(generation) else {
                self.adaptiveUpgradeInFlight = false
                return
            }
            let sustained = self.sustainedBitrateForUpgrade(remembered: status.sustainedBitrate)
            let decision = PlaybackSelection.sustainedUpgrade(PlaybackSelection.SustainedUpgradeContext(
                isAuto: self.isViewerOnAuto,
                isWired: status.isWired,
                autoCap: status.cap,
                activeCap: self.activeBitrateCap,
                sourceBitrate: self.currentMediaSource?.bitrate,
                sustainedBitrate: sustained,
                isTranscoding: self.currentMediaSource?.transcodingUrl?.isEmpty == false,
                isBusy: self.automaticRebuildMustWait,
                secondsSinceRecovery: self.lastRecoveryAt.map { now.timeIntervalSince($0) },
                secondsSinceQualityChange: self.lastAdaptiveChangeAt.map { now.timeIntervalSince($0) },
                failedUpgrades: self.failedAdaptiveUpgrades
            ))
            guard decision == .now else {
                self.adaptiveUpgradeInFlight = false
                return
            }
            self.diag(.qualityChange, [
                PlayerDiagnostics.field("change", StreamChange.bandwidthMeasured.diagnosticName),
                PlayerDiagnostics.field("trigger", "sustained-throughput"),
                PlayerDiagnostics.field("fromCap", self.activeBitrateCap),
                PlayerDiagnostics.field("fromQuality", self.selectedQuality.rawValue),
                PlayerDiagnostics.field("sustainedBitrate", sustained),
                PlayerDiagnostics.field("readingsMeasureLink", self.readingsMeasureLink),
                PlayerDiagnostics.field("failedUpgrades", self.failedAdaptiveUpgrades)
            ])
            self.selectedQuality = .auto
            self.autoSteppedDown = false
            self.lastAdaptiveChangeAt = now
            self.lastAdaptiveUpgradeAt = now
            Task {
                await self.rebuildStream(for: .bandwidthMeasured)
                self.adaptiveUpgradeInFlight = false
            }
        }
    }

    /// The upward-rebuild decision for the stream that is playing now.
    func upwardRenegotiation(measuredCap: Int?, now: Date = Date()) -> PlaybackSelection.UpwardRenegotiation {
        PlaybackSelection.upwardRenegotiation(PlaybackSelection.UpwardRenegotiationContext(
            isAuto: selectedQuality == .auto && playbackSettings.maxBitrate == 0,
            startedOnUnmeasuredDefault: activeCapIsUnmeasuredDefault,
            activeCap: activeBitrateCap,
            measuredCap: measuredCap,
            hasSteppedDown: qualityStepDowns > 0,
            alreadyRenegotiated: bandwidthUpgradeDone,
            isTranscoding: currentMediaSource?.transcodingUrl?.isEmpty == false,
            sourceBitrate: currentMediaSource?.bitrate,
            isBusy: automaticRebuildMustWait,
            secondsSinceRecovery: lastRecoveryAt.map { now.timeIntervalSince($0) }
        ))
    }
}

private extension StreamChange {
    var newQuality: QualityOption? {
        if case .quality(let quality) = self { return quality }
        return nil
    }

    var earlierStream: EarlierStream? {
        if case .earlierStream(let earlier) = self { return earlier }
        return nil
    }

    /// The viewer didn't ask for it, so what they press meanwhile counts.
    var isAutomatic: Bool {
        self == .bandwidthMeasured || self == .meteredNetwork || earlierStream != nil || isAirPlay
    }

    private var isAirPlay: Bool {
        if case .airPlay = self { return true }
        return self == .airPlayRefused || self == .airPlayEnded
    }

    var followsReceiverFailure: Bool {
        if case .airPlay(_, let afterFailure) = self { return afterFailure }
        return self == .airPlayRefused
    }

    /// Paused before the change, the new stream waits too. After a failure
    /// the player always says paused, whatever the viewer did.
    var keepsPause: Bool {
        if case .airPlay(_, let afterFailure) = self { return !afterFailure }
        return self == .airPlayEnded
    }

    var isEngineFallback: Bool {
        if case .engineFallback = self { return true }
        return false
    }
}

extension PlayerViewModel {
    /// The quality actually in force, for the player's Quality control and
    /// stream chip: "720p · 2 Mbps", or "Auto · 4 Mbps" when Auto is running
    /// under a cap below the unlimited ceiling (plain "Auto" otherwise).
    var qualityStatusLabel: String {
        if selectedQuality != .auto { return selectedQuality.menuTitle }
        guard let activeBitrateCap,
              activeBitrateCap < PlaybackSelection.maximumMeasuredBitrateCap else { return String(localized: "Auto") }
        return String(localized: "Auto · \(PlaybackSelection.bitrateLabel(activeBitrateCap))")
    }

    /// Shows a brief player message. `duration: nil` keeps it up until it is
    /// replaced or cleared (used while a rebuild is in flight).
    func showPlaybackNotice(_ text: String, duration: Duration? = .seconds(4)) {
        playbackNoticeTask?.cancel()
        // Once each time it comes up, not again while it is still there.
        if playbackNotice != text { Announcement.post(text) }
        playbackNotice = text
        guard let duration else { return }
        playbackNoticeTask = Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled, let self, self.playbackNotice == text else { return }
            self.playbackNotice = nil
        }
    }

    func clearPlaybackNotice() {
        playbackNoticeTask?.cancel()
        playbackNoticeTask = nil
        playbackNotice = nil
    }

    /// Refreshes the stream chip once the rebuilt session has registered with
    /// the server. Otherwise the chip kept describing the stream that was
    /// just replaced, which read as "the quality change did nothing".
    func scheduleStreamInfoRefresh(for generation: PlaybackGeneration) {
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard let self, self.isCurrentPlaybackGeneration(generation) else { return }
            await self.refreshStreamInfo()
        }
    }
}

extension PlayerViewModel {
    /// Original quality is mpv direct play; where that can't hold (AVPlayer,
    /// a recovery rebuild) the session goes back to Auto's normal path, so
    /// nothing ever asks for an uncapped transcode.
    func leaveOriginalQuality(reason: String) {
        guard selectedQuality == .original else { return }
        diag(.qualityChange, [
            PlayerDiagnostics.field("from", QualityOption.original.rawValue),
            PlayerDiagnostics.field("to", QualityOption.auto.rawValue),
            PlayerDiagnostics.field("reason", reason)
        ])
        selectedQuality = .auto
    }

    /// The width cap a request carries. An explicit width wins; a request
    /// under an explicit bitrate or a session tier carries that tier's width;
    /// otherwise (Auto) the Settings cap's label is the cap, so "1080p - 8 Mbps"
    /// in Settings really means 1920 wide. 4K options and Auto carry none.
    func requestWidth(maxBitrate: Int?, maxWidth: Int?) -> Int? {
        if let maxWidth { return maxWidth }
        if maxBitrate != nil || selectedQuality != .auto { return selectedQuality.maxWidth }
        return BitrateLadder.maxWidth(forBitrate: playbackSettings.maxBitrate)
    }

    /// The bitrate cap a request carries, and whether it plays Original
    /// (no cap at all). Otherwise: the explicit override, the session tier,
    /// then the Settings cap.
    func requestCaps(maxBitrate: Int?, maxWidth: Int?) -> (playsOriginal: Bool, bitrate: Int?) {
        if maxBitrate == nil, maxWidth == nil, selectedQuality == .original { return (true, nil) }
        return (false, PlaybackSelection.effectiveMaxBitrate(
            sessionOverride: maxBitrate ?? selectedQuality.maxBitrate,
            settingsMaxBitrate: playbackSettings.maxBitrate
        ))
    }
}
