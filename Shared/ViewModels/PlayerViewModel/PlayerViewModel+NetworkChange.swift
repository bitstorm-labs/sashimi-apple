import AVFoundation
import Foundation

/// Auto's quality is decided when a stream starts, so a stream that outlives
/// the network it started on has to be asked for again (#1089).
extension PlayerViewModel {
    /// Watches the network under the stream that was just set up. Moved to
    /// cellular, a hotspot or Low Data Mode for `networkSettleTime`, an Auto
    /// stream above the metered cap is rebuilt at it; back on Wi-Fi, one that
    /// a metered default held down is raised once a measurement allows. A
    /// brief drop off Wi-Fi changes nothing.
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
                    // The usual upgrade, with its own limits: once a session,
                    // and only for a clearly better stream.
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
        guard canLowerForMeteredNetwork(cap: cap, generation: generation), let itemID = currentItem?.id else { return }
        // An address that only works at home doesn't answer here. The stream
        // still has its buffer, and the device may be back on Wi-Fi before
        // that runs out: only trade it for one the server can send.
        guard (try? await client.getItem(itemId: itemID)) != nil,
              NetworkConnectionMonitor.shared.isMetered,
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
            selectedQuality = .auto
            autoSteppedDown = false
            lastAdaptiveChangeAt = Date()
            await rebuildStream(for: .meteredNetwork)
        }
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
        guard isViewerOnAuto, !isOfflinePlayback, let activeBitrateCap, activeBitrateCap > cap,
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
