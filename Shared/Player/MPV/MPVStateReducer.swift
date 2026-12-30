import Foundation

/// What the mpv event loop reports, already decoded from libmpv property and
/// event structs so the reduction below stays pure.
enum MPVEvent: Equatable {
    case timePos(Double?), duration(Double?), pause(Bool), pausedForCache(Bool), seeking(Bool), eofReached(Bool)
    case trackList(String), chapterList(String), aid(Int?), sid(Int?)
    case videoParams(width: Int, height: Int, gamma: String?, primaries: String?), fps(Double?)
    case hwdecCurrent(String?), frameDropCount(Int)
    case videoOutput(transfer: String?)
    case audioInput(EngineAudioLayout?), audioOutput(EngineAudioLayout?)
    case fileLoaded, playbackRestart, endFile(error: String?)
}

enum MPVStateReducer {
    static func reduce(_ state: PlaybackEngineState, _ event: MPVEvent) -> PlaybackEngineState {
        var next = state
        reduceTransport(&next, event)
        reduceMedia(&next, event)
        return next
    }

    private static func reduceTransport(_ next: inout PlaybackEngineState, _ event: MPVEvent) {
        let state = next
        switch event {
        case .timePos(let seconds):
            // No position until the first frame, and none while a seek is in
            // flight: the value mpv reports then is stale or the old position.
            next.time = (state.hasRenderedFirstFrame && !state.isSeeking) ? seconds : nil
        case .duration(let seconds):
            next.duration = seconds
        case .pause(let paused):
            next.isPlaying = !paused
        case .pausedForCache(let buffering):
            next.isBuffering = buffering
        case .seeking(let seeking):
            next.isSeeking = seeking
            if seeking { next.time = nil }
        case .eofReached(let reached):
            next.didEnd = reached
        case .playbackRestart:
            next.hasRenderedFirstFrame = true
            next.playbackRestarts += 1
        case .endFile(let error):
            if let error {
                next.failure = state.hasRenderedFirstFrame ? .playbackError(error) : .loadFailed(error)
            }
        default:
            break
        }
    }

    private static func reduceMedia(_ next: inout PlaybackEngineState, _ event: MPVEvent) {
        let state = next
        switch event {
        case .trackList(let json):
            let tracks = MPVTrackList.tracks(fromJSON: json)
            let selected = MPVTrackList.selectedIDs(fromJSON: json)
            next.audioTracks = tracks.filter { $0.kind == .audio }
            next.subtitleTracks = tracks.filter { $0.kind == .subtitle }
            next.selectedAudioTrackID = selected[.audio]
            next.selectedSubtitleTrackID = selected[.subtitle]
        case .chapterList(let json):
            next.chapters = MPVTrackList.chapters(fromJSON: json)
        case .aid(let id):
            next.selectedAudioTrackID = id
        case .sid(let id):
            next.selectedSubtitleTrackID = id
        case .videoParams(let width, let height, let gamma, let primaries):
            next.videoInfo = EngineVideoInfo(width: width, height: height, transfer: gamma,
                                             primaries: primaries, fps: state.reportedFPS)
        case .fps(let fps):
            // Kept in `reportedFPS` so a frame rate that arrives before the
            // first video params is not lost.
            next.reportedFPS = fps
            if let info = state.videoInfo {
                next.videoInfo = EngineVideoInfo(width: info.width, height: info.height,
                                                 transfer: info.transfer, primaries: info.primaries, fps: fps)
            }
        case .hwdecCurrent(let name):
            next.decodePath = (name == "no") ? nil : name
        case .frameDropCount(let count):
            next.droppedFrames = count
        case .videoOutput(let transfer):
            next.outputTransfer = transfer
        case .audioInput(let layout):
            next.audioInput = layout
        case .audioOutput(let layout):
            next.audioOutput = layout
        default:
            break
        }
    }
}
