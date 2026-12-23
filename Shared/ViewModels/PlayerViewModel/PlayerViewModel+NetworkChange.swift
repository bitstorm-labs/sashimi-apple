import AVFoundation
import Foundation

/// The rest of a stream request, besides its bitrate cap.
struct StreamShape: Equatable {
    var maxWidth: Int?
    var forceTranscode = false
    var allowVideoStreamCopy = true
}

/// Enough about a stream to ask the server for the same one again. The cap is
/// spelled out: Auto itself would answer with the metered one.
struct EarlierStream: Equatable {
    let bitrateCap: Int
    let capIsUnmeasuredDefault: Bool
    let shape: StreamShape
    let quality: QualityOption
    let autoSteppedDown: Bool
}

/// A stream change the viewer didn't ask for.
struct AutomaticSwitch {
    /// It is between two players. Pause, play and skip pressed meanwhile are
    /// kept for the new one.
    var isRunning = false
    /// The viewer paused during it, or since on a stream that hasn't played
    /// yet.
    var isPaused = false
    /// The stream a lowering replaced, until the smaller one has played. If
    /// that one doesn't work, this one comes back.
    var earlier: EarlierStream?
    /// The smaller stream didn't work: this title keeps the one it has.
    var loweringFailed = false
}

/// Auto's quality is decided when a stream starts, so a stream that outlives
/// the network it started on has to be asked for again (#1089).
///
/// Everything that streams follows, live channels and local trailers
/// included: they use the same data.
extension PlayerViewModel {
    /// Watches the network under the stream that was just set up. Moved to
    /// cellular, a hotspot or Low Data Mode for `networkSettleTime`, an Auto
    /// stream above the metered cap is rebuilt at it; back on Wi-Fi, one that
    /// a metered default held down is raised once a measurement allows. A
    /// brief drop off Wi-Fi changes nothing, and time without any network
    /// doesn't count: there is nothing to measure or to ask.
    ///
    /// Polled, because most of the time is spent waiting for a good moment
    /// (`automaticRebuildMustWait`) and not for the network. Ends with the
    /// stream (`invalidatePlayerObservers`); the next one starts its own.
    func followNetworkChanges(generation: PlaybackGeneration) {
        networkFollowTask?.cancel()
        guard client.capabilities.adaptiveQuality else { return }
        networkFollowTask = Task { [weak self] in
            let monitor = NetworkConnectionMonitor.shared
            var isMetered = monitor.isMetered
            var changedAt = ContinuousClock.now
            var leftMetered = false
            while let interval = self?.networkPollInterval {
                guard (try? await Task.sleep(for: interval)) != nil else { return }
                guard let self, self.isCurrentPlaybackGeneration(generation) else { return }
                guard NetworkMonitor.shared.isConnected else {
                    changedAt = .now
                    continue
                }
                let nowMetered = monitor.isMetered
                if nowMetered != isMetered {
                    leftMetered = isMetered
                    isMetered = nowMetered
                    changedAt = .now
                }
                guard changedAt.duration(to: .now) >= self.networkSettleTime else { continue }
                if isMetered {
                    await self.lowerForMeteredNetwork(generation: generation)
                } else if leftMetered {
                    leftMetered = false
                    // The usual upgrade, with its own limits: only for a
                    // clearly better stream, and once a session, so a player
                    // that already had its upgrade stays where it is.
                    if self.activeCapIsUnmeasuredDefault { self.watchForMeasuredBandwidth(generation: generation) }
                }
            }
        }
    }

    /// Rebuilds an Auto stream at the metered cap, where the viewer is and
    /// with their tracks, as any stream change does. Does nothing when there
    /// is no need or the moment is wrong; the caller asks again.
    private func lowerForMeteredNetwork(generation: PlaybackGeneration) async {
        let cap = await client.bandwidthStatus.cap
        guard canLowerForMeteredNetwork(cap: cap, generation: generation), let item = currentItem else { return }
        // An address that only works at home doesn't answer here. The stream
        // still has its buffer, and the device may be back on Wi-Fi before
        // that runs out: only trade it for one the server can send.
        let answer = await askForLowerStream(of: item)
        guard isCurrentPlaybackGeneration(generation) else { return }
        if answer == .refused { automaticSwitch.loweringFailed = true }
        guard answer == .offered, NetworkConnectionMonitor.shared.isMetered,
              canLowerForMeteredNetwork(cap: cap, generation: generation) else { return }
        // Unstructured: the rebuild's teardown cancels the watcher, and that
        // must not reach the rebuild's own awaits.
        Task {
            guard canLowerForMeteredNetwork(cap: cap, generation: generation) else { return }
            diag(.qualityChange, [
                PlayerDiagnostics.field("change", StreamChange.meteredNetwork.diagnosticName),
                PlayerDiagnostics.field("fromCap", activeBitrateCap),
                PlayerDiagnostics.field("fromQuality", selectedQuality.rawValue),
                PlayerDiagnostics.field("meteredCap", cap)
            ])
            await rebuildStream(for: .meteredNetwork)
        }
    }

    private enum LowerStreamAnswer { case offered, refused, unreachable }

    /// Asks while the current stream plays on, so a "no" interrupts nothing.
    /// Plex is only asked whether it is there: a decision starts a new play
    /// session on it, and may store the tracks.
    private func askForLowerStream(of item: BaseItemDto) async -> LowerStreamAnswer {
        guard (try? await client.getItem(itemId: item.id)) != nil else { return .unreachable }
        guard client.kind == .jellyfin else { return .offered }
        do {
            let info = try await client.getPlaybackInfo(
                itemId: item.id, itemType: item.type, engine: activeEngineKind, maxBitrate: nil, maxWidth: nil,
                forceDirectPlay: false, forceTranscode: false, allowVideoStreamCopy: true,
                allowAudioStreamCopy: audioStreamCopyAllowed, tracks: activeTrackRequest
            )
            if info.mediaSources?.isEmpty == false { return .offered }
        } catch JellyfinError.networkError {
            return .unreachable
        } catch {
            if Task.isCancelled || error is URLError || error is CancellationError { return .unreachable }
            diagFailure(.playbackInfoResponse, loweringFields(outcome: "refused") + PlayerDiagnostics.fields(for: error))
            return .refused
        }
        diagFailure(.playbackInfoResponse, loweringFields(outcome: "refused"))
        return .refused
    }

    private func loweringFields(outcome: String) -> [String] {
        [
            PlayerDiagnostics.field("change", StreamChange.meteredNetwork.diagnosticName),
            PlayerDiagnostics.field("outcome", outcome)
        ]
    }

    private func canLowerForMeteredNetwork(cap: Int, generation: PlaybackGeneration) -> Bool {
        isCurrentPlaybackGeneration(generation) && !Task.isCancelled
            && isPlayerReady && !automaticRebuildMustWait && exceedsMeteredCap(cap)
    }

    /// Whether Auto would ask for less than the current stream on a metered
    /// network. Not for a quality the viewer picked, a download, or a stream
    /// that would come back the same: a file under the cap, Force Direct Play,
    /// a server that won't convert.
    private func exceedsMeteredCap(_ cap: Int) -> Bool {
        guard !automaticSwitch.loweringFailed, isViewerOnAuto, !isOfflinePlayback, let activeBitrateCap, activeBitrateCap > cap,
              let source = currentMediaSource, source.supportsTranscoding != false else { return false }
        if playbackSettings.forceDirectPlay, activeTrackRequest?.carriesSubtitleInStream != true { return false }
        if let bitrate = source.bitrate, bitrate > 0, bitrate <= cap { return false }
        return true
    }

    /// Not now for a rebuild the viewer didn't ask for: one is running or a
    /// stall is being watched; the video is paused or over (a rebuild starts
    /// it playing); it is in Picture in Picture (a rebuild takes the video
    /// layer down, which closes it) or on an AirPlay receiver.
    var automaticRebuildMustWait: Bool {
        isRecovering || transitionState.isTransitioning || stallWatchdogTask != nil
            || playbackIsPaused() == true || playbackEnded || isHandlingEnd || episodeUpNext != nil
            || isPictureInPictureActive || player?.isExternalPlaybackActive == true
    }
}

// MARK: - Back to the earlier stream

extension PlayerViewModel {
    /// Called as the lowering starts: keeps what is playing, and goes to Auto.
    func beginLowering() {
        automaticSwitch.earlier = activeBitrateCap.map {
            EarlierStream(
                bitrateCap: $0, capIsUnmeasuredDefault: activeCapIsUnmeasuredDefault, shape: activeStreamShape,
                quality: selectedQuality, autoSteppedDown: autoSteppedDown
            )
        }
        selectedQuality = .auto
        autoSteppedDown = false
        lastAdaptiveChangeAt = Date()
    }

    /// The smaller stream plays: from here on it fails like any other.
    func noteStreamPlays() {
        guard pendingResumeTicks == 0 else { return }
        automaticSwitch.earlier = nil
    }

    /// The smaller stream could not be set up, and the caller holds the
    /// transition: brings the earlier one back. False when there is none, and
    /// the error is the caller's to show.
    func replaceFailedLowering(of item: BaseItemDto, error: Error) async -> Bool {
        guard let earlier = automaticSwitch.earlier else { return false }
        diagFailure(.loadFailed, loweringFields(outcome: "back-to-earlier") + PlayerDiagnostics.fields(for: error))
        // The outgoing session was ended on the way in, and no new one began.
        playSessionId = nil
        await replaceStream(for: .earlierStream(earlier), item: item)
        return true
    }

    /// The smaller stream was set up and then failed before it played: brings
    /// the earlier one back in place of the usual retry of the same stream.
    /// False when that isn't what failed.
    func returnToEarlierStream(generation: PlaybackGeneration) async -> Bool {
        guard automaticSwitch.earlier != nil, isCurrentPlaybackGeneration(generation) else { return false }
        // It can fail while the change is still fetching segments.
        let deadline = ContinuousClock.now + .seconds(10)
        while transitionState.isTransitioning, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
        // Something newer has replaced it, or the viewer has left.
        guard let earlier = automaticSwitch.earlier, isCurrentPlaybackGeneration(generation) else { return true }
        diagFailure(.loadFailed, loweringFields(outcome: "back-to-earlier"))
        return await rebuildStream(for: .earlierStream(earlier))
    }
}

// MARK: - Pressed during the change

extension PlayerViewModel {
    /// The viewer paused or resumed. Remembered while a change they didn't ask
    /// for is running, and until its stream has played.
    func notePause(_ isPaused: Bool) {
        if automaticSwitch.isRunning || automaticSwitch.earlier != nil { automaticSwitch.isPaused = isPaused }
    }

    /// A skip while there is no player that can seek moves the point the new
    /// stream starts at. False when the player can do it itself.
    func skipDuringSwitch(by seconds: Double) -> Bool {
        seekDuringSwitch(to: Double(pendingResumeTicks) / 10_000_000 + seconds)
    }

    func seekDuringSwitch(to seconds: Double) -> Bool {
        guard automaticSwitch.isRunning, !resumeSeekIssued, seconds.isFinite else { return false }
        pendingResumeTicks = Int64(max(0, seconds) * 10_000_000)
        return true
    }
}
