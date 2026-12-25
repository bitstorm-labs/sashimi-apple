import Foundation
import AVFoundation
import MediaPlayer

extension PlayerViewModel {
    // MARK: - Remote Control Commands (Bluetooth headsets; tvOS: the mpv engine)

    func setupRemoteCommands() {
        let commandCenter = MPRemoteCommandCenter.shared()

        // Remove handlers registered by a previous loadMedia call first —
        // auto-play-next reuses this ViewModel across episodes, and addTarget
        // stacks a new handler each time (removal otherwise only happens in
        // deinit). Only this view model's own: the command center is shared,
        // and `removeTarget(nil)` also took off the handlers of whichever
        // player had installed them since (#998).
        remoteCommandRegistration.removeAll()
        let registration = remoteCommandRegistration

        // Play command
        commandCenter.playCommand.isEnabled = true
        registration.add(to: commandCenter.playCommand) { [weak self] _ in
            self?.resumePlayback()
            return .success
        }

        // Pause command
        commandCenter.pauseCommand.isEnabled = true
        registration.add(to: commandCenter.pauseCommand) { [weak self] _ in
            self?.pausePlayback()
            return .success
        }

        // Toggle play/pause (what most Bluetooth headsets use)
        commandCenter.togglePlayPauseCommand.isEnabled = true
        registration.add(to: commandCenter.togglePlayPauseCommand) { [weak self] _ in
            guard let self else { return .commandFailed }
            if self.engine != nil || self.automaticSwitch.isRunning {
                self.togglePlayback()
                return .success
            }
            guard let player = self.player else { return .commandFailed }
            if player.timeControlStatus == .playing {
                player.pause()
            } else {
                player.play()
            }
            return .success
        }

        // Skip forward/backward
        commandCenter.skipForwardCommand.isEnabled = true
        commandCenter.skipForwardCommand.preferredIntervals = [15]
        registration.add(to: commandCenter.skipForwardCommand) { [weak self] _ in
            if self?.skipDuringSwitch(by: 15) == true { return .success }
            if let engine = self?.engine { return self?.skipEngine(engine, by: 15) ?? .commandFailed }
            guard let self = self, let player = self.player else { return .commandFailed }
            let currentTime = player.currentTime().seconds
            let newTime = currentTime + 15
            player.seek(to: CMTime(seconds: newTime, preferredTimescale: 600))
            return .success
        }

        commandCenter.skipBackwardCommand.isEnabled = true
        commandCenter.skipBackwardCommand.preferredIntervals = [15]
        registration.add(to: commandCenter.skipBackwardCommand) { [weak self] _ in
            if self?.skipDuringSwitch(by: -15) == true { return .success }
            if let engine = self?.engine { return self?.skipEngine(engine, by: -15) ?? .commandFailed }
            guard let self = self, let player = self.player else { return .commandFailed }
            let currentTime = player.currentTime().seconds
            let newTime = max(0, currentTime - 15)
            player.seek(to: CMTime(seconds: newTime, preferredTimescale: 600))
            return .success
        }
    }

    func updateNowPlayingInfo(item: BaseItemDto) {
        var nowPlayingInfo = [String: Any]()

        nowPlayingInfo[MPMediaItemPropertyTitle] = item.name

        if let seriesName = item.seriesName {
            nowPlayingInfo[MPMediaItemPropertyArtist] = seriesName
        }

        if let runTimeTicks = item.runTimeTicks {
            nowPlayingInfo[MPMediaItemPropertyPlaybackDuration] = Double(runTimeTicks) / 10_000_000.0
        }

        if let elapsed = nowPlayingElapsedSeconds(item: item) {
            nowPlayingInfo[MPNowPlayingInfoPropertyElapsedPlaybackTime] = elapsed
        }

        // Hard-coding 1.0 made the lock-screen clock keep advancing while
        // paused, because the system extrapolates elapsed time from the rate.
        nowPlayingInfo[MPNowPlayingInfoPropertyPlaybackRate] = if let engine {
            engine.state.isPlaying ? Double(engine.rate) : 0
        } else {
            Double(player?.rate ?? 0)
        }

        MPNowPlayingInfoCenter.default().nowPlayingInfo = nowPlayingInfo
        remoteCommandRegistration.claimNowPlaying()
    }

    /// Elapsed must come from the PLAYER, not the server's saved position.
    /// Using userData meant "Start from Beginning" showed the lock screen
    /// scrubber at the old resume point and counting up from there. An
    /// engine has no clock before its first frame: the pending resume point
    /// is where it starts (0 on "Start from Beginning"), so userData is
    /// never consulted on that path.
    func nowPlayingElapsedSeconds(item: BaseItemDto) -> Double? {
        if engine != nil {
            if pendingResumeTicks > 0 { return Double(pendingResumeTicks) / 10_000_000 }
            return currentPlaybackSeconds() ?? 0
        }
        if let current = player?.currentTime().seconds, current.isFinite { return current }
        return item.userData?.playbackPositionTicks.map { Double($0) / 10_000_000.0 }
    }

    /// Refreshes the Now Playing elapsed time and rate for the current item.
    ///
    /// updateNowPlayingInfo was only called from loadMedia and changeQuality, so
    /// after the first paint the lock screen never heard about seeks, pauses or
    /// ordinary progress.
    func refreshNowPlayingProgress() {
        guard let item = currentItem else { return }
        updateNowPlayingInfo(item: item)
    }

    /// Takes off this view model's handlers, and its Now Playing card if no
    /// other player has published one since. Runs from `deinit`, which can
    /// come after the next player's view model has installed its own: the
    /// shared command center and info center must keep those.
    nonisolated func cleanupRemoteCommands() {
        removeRemoteCommandTargets()
        if remoteCommandRegistration.releaseNowPlaying() {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        }
    }

    nonisolated func removeRemoteCommandTargets() {
        remoteCommandRegistration.removeAll()
    }
}

/// The handlers one player put on the shared `MPRemoteCommandCenter`, so it
/// removes exactly those, and whether it is the player whose Now Playing
/// card is up. Reached from a nonisolated `deinit`, hence the lock. Nothing
/// calls into MediaPlayer while it is held.
final class RemoteCommandRegistration: @unchecked Sendable {
    private let lock = NSLock()
    private var targets: [(command: MPRemoteCommand, token: Any)] = []

    /// The registration that last published Now Playing info.
    nonisolated(unsafe) private static var nowPlayingOwner: ObjectIdentifier?
    private static let ownerLock = NSLock()

    var count: Int { lock.withLock { targets.count } }

    func add(to command: MPRemoteCommand, handler: @escaping (MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus) {
        let token = command.addTarget(handler: handler)
        lock.withLock { targets.append((command, token)) }
    }

    func removeAll() {
        let taken = lock.withLock {
            let taken = targets
            targets = []
            return taken
        }
        for (command, token) in taken {
            command.removeTarget(token)
        }
    }

    func claimNowPlaying() {
        Self.ownerLock.withLock { Self.nowPlayingOwner = ObjectIdentifier(self) }
    }

    /// True (and the claim given up) when this registration's card is the
    /// one showing.
    func releaseNowPlaying() -> Bool {
        Self.ownerLock.withLock {
            guard Self.nowPlayingOwner == ObjectIdentifier(self) else { return false }
            Self.nowPlayingOwner = nil
            return true
        }
    }
}
