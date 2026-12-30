import Combine
import UIKit

/// The surface a non-AVPlayer playback engine (mpv) implements.
/// `PlayerViewModel` keeps owning reporting, segments, Up Next and recovery and
/// reads everything an engine knows through one `PlaybackEngineState` value.
@MainActor protocol PlaybackEngine: AnyObject {
    var kind: PlaybackEngineKind { get }
    var state: PlaybackEngineState { get }
    /// Emits the current value on subscribe.
    var statePublisher: AnyPublisher<PlaybackEngineState, Never> { get }
    var rate: Float { get set }
    /// Unused on tvOS, kept for iOS.
    var volume: Float { get set }
    func attach(to container: UIView)
    /// `subtitlesOff`: this play's subtitle choice is off, so the engine
    /// must not pick one itself (a default- or forced-flagged track).
    func load(url: URL, startPosition: Double, headers: [String: String], subtitlesOff: Bool)
    func play()
    func pause()
    func seek(to seconds: Double)
    func select(audioTrackID: Int?)
    /// `nil` turns subtitles off.
    func select(subtitleTrackID: Int?)
    /// Adds a sideloaded subtitle from a local file the app fetched
    /// (`EngineSubtitleFiles`): the engine is never given a credential.
    func addExternalSubtitle(file: URL, title: String?, language: String?, select: Bool)
    /// How the picture fills the screen (the Zoom menu, `VideoViewModeStore`).
    func apply(viewMode: VideoViewMode)
    /// Raises subtitles the engine draws above the player's controls while
    /// they show, as Apple's player does; back down when they hide.
    func liftSubtitles(_ lifted: Bool)
    /// Idempotent; releases the decoder off the main thread.
    func stop()
}

struct PlaybackEngineState: Equatable {
    /// `nil` before the first frame and while seeking.
    var time: Double?
    var duration: Double?
    /// Wants to play and is not paused.
    var isPlaying = false
    /// mpv paused-for-cache.
    var isBuffering = false
    var isSeeking = false
    var hasRenderedFirstFrame = false
    /// How many times playback has started: after the load and after each seek.
    var playbackRestarts = 0
    var didEnd = false
    var failure: PlaybackEngineFailure?
    var audioTracks: [EngineTrack] = []
    var subtitleTracks: [EngineTrack] = []
    var selectedAudioTrackID: Int?
    var selectedSubtitleTrackID: Int?
    var videoInfo: EngineVideoInfo?
    /// mpv's frame rate, held apart from `videoInfo` because it can be
    /// reported before the video params exist.
    var reportedFPS: Double?
    var chapters: [EngineChapter] = []
    /// mpv `hwdec-current`.
    var decodePath: String?
    var droppedFrames = 0
    /// The transfer function of the picture mpv puts out, after any tone
    /// mapping: "pq", "hlg", or an SDR one.
    var outputTransfer: String?
    /// The audio as decoded, and as sent to the device after any downmix.
    var audioInput: EngineAudioLayout?
    var audioOutput: EngineAudioLayout?

    var isPaused: Bool { !isPlaying }
}

struct EngineTrack: Equatable, Identifiable {
    enum Kind: String { case video, audio, subtitle }
    let id: Int
    let kind: Kind
    let language: String?
    let title: String?
    let codec: String?
    let channels: Int?
    let isDefault: Bool
    let isForced: Bool
    let isExternal: Bool
    /// mpv `ff-index`.
    let containerIndex: Int?
    /// mpv `external-filename`: for an added track, the URL it was added
    /// with, so it maps to its stream even if an earlier add failed.
    var externalFilename: String?
}

struct EngineAudioLayout: Equatable {
    let channels: Int
    /// mpv's name for it: "stereo", "5.1(side)", "7.1".
    let name: String
}

struct EngineVideoInfo: Equatable {
    let width: Int
    let height: Int
    let transfer: String?
    let primaries: String?
    let fps: Double?
}

struct EngineChapter: Equatable {
    let title: String?
    let startSeconds: Double
}

enum PlaybackEngineFailure: Equatable {
    case loadFailed(String)
    case playbackError(String)
}
