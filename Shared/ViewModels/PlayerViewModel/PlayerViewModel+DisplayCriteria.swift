import Foundation

/// The TV's mode while mpv plays: asked for before every mpv load
/// (`loadEngineIfActive`), let go of when the engine is retired. AVPlayer
/// asks for its own and never comes through here.
extension PlayerViewModel {
    /// The video stream of what is about to play: the PlaybackInfo
    /// response's source, else the item's own streams.
    var playingVideoStream: MediaStream? {
        let isVideo: (MediaStream) -> Bool = { $0.type == "Video" }
        return currentMediaSource?.mediaStreams?.first(where: isVideo)
            ?? currentItem?.mediaStreams?.first(where: isVideo)
    }

    /// Asks the TV for this load's range and rate. A new plan replaces the
    /// last one directly (the next episode, mpv's retry, a quality change).
    func applyDisplayCriteria() {
        let plan = DisplayCriteriaPlan.make(
            for: playingVideoStream, transcodeIsSDR: currentMediaSource?.transcodeOutputsSDR ?? false
        )
        displayCriteriaPlan = plan
        displayCriteriaRequested = true
        displayCriteriaClearDeferred = false
        diag(.play, [
            PlayerDiagnostics.field("phase", "display-criteria"),
            PlayerDiagnostics.field("transfer", plan.map { "\($0.transfer)" }),
            PlayerDiagnostics.field("refreshRate", plan.map { Double($0.refreshRate) }),
            PlayerDiagnostics.field("transcodeSDR", currentMediaSource?.transcodeOutputsSDR),
            PlayerDiagnostics.field("applier", displayCriteria != nil)
        ])
        displayCriteria?.apply(plan)
    }

    /// Lets the TV go back to its default mode. `forReload`: the player is
    /// being rebuilt, so the clear waits for the next load, which replaces
    /// the plan (mpv) or settles it (`settleDeferredDisplayCriteria`, on
    /// AVPlayer). Asking for the default and then the same mode again would
    /// switch the TV twice. A no-op when nothing was asked for.
    func releaseDisplayCriteria(forReload: Bool = false) {
        guard displayCriteriaRequested else { return }
        if forReload {
            displayCriteriaClearDeferred = true
            return
        }
        displayCriteriaRequested = false
        displayCriteriaClearDeferred = false
        displayCriteriaPlan = nil
        diag(.play, [PlayerDiagnostics.field("phase", "display-criteria-cleared")])
        displayCriteria?.clear()
    }

    /// A rebuild that lands on AVPlayer (mpv's fallback, a next title the
    /// engine choice sends to Apple) lets go of mpv's mode: AVPlayer asks
    /// for its own.
    func settleDeferredDisplayCriteria() {
        guard displayCriteriaClearDeferred else { return }
        releaseDisplayCriteria()
    }
}
