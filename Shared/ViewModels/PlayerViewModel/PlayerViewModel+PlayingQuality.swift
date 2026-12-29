import AVFoundation
import Foundation

/// What was last heard about the stream being played.
struct PlayingStream {
    /// What the server converts it to, from its session; nil on direct play
    /// and until it says.
    var serverOutput: SessionTranscodingInfo?
    /// AVPlayer's own tracks.
    var tracks = PlayerReading()
    /// The ranges the screen shows.
    var display: Set<PictureRange> = []
    /// Injectable for tests: asks the device and its screen.
    var readDisplay: @MainActor () -> Set<PictureRange> = DisplayRanges.current
}

/// The line under the clock (`PlayingBadges`): gathers what the player, the
/// server and the screen say. Read when the controls come up, when a stream
/// starts playing and when its audio track changes; never on a timer.
extension PlayerViewModel {
    /// Empty between two streams, so nothing of the last one lingers.
    var playingBadges: PlayingBadges {
        hasActivePlayback ? PlayingBadges.make(for: playingFacts) : PlayingBadges()
    }

    var playingFacts: PlayingFacts {
        var facts = PlayingFacts()
        facts.engine = activeEngineKind
        facts.player = engine.map { Self.reading(of: $0.state) } ?? avPlayerReading
        // Over AirPlay the picture is on a screen nothing is known about.
        facts.display = airPlay.isShowing(player) ? [] : playingStream.display
        facts.speed = playbackSpeed
        guard !isOfflinePlayback, let source = currentMediaSource else { return facts }
        facts.sourceVideo = source.mediaStreams?.first { $0.type == "Video" }
        facts.sourceAudio = playingSourceAudio
        facts.video = delivery(isDirect: playingStream.serverOutput?.isVideoDirect)
        facts.audio = delivery(isDirect: playingStream.serverOutput?.isAudioDirect)
        facts.outputWidth = playingStream.serverOutput?.width
        facts.outputHeight = playingStream.serverOutput?.height
        facts.outputChannels = playingStream.serverOutput?.audioChannels
        return facts
    }

    /// Reads AVPlayer's tracks and the screen again.
    func readPlayingStream() async {
        let display = playingStream.readDisplay()
        if playingStream.display != display { playingStream.display = display }
        guard engine == nil, let item = player?.currentItem else { return }
        let reading = await PlayerReading(item: item)
        guard player?.currentItem === item, playingStream.tracks != reading else { return }
        playingStream.tracks = reading
    }

    /// Forgets the stream that was playing.
    func clearPlayingStream() {
        streamInfo = nil
        playingStream.serverOutput = nil
        playingStream.tracks = PlayerReading()
    }

    /// The tracks' reading with the size shown right now, which changes
    /// under an adaptive stream.
    private var avPlayerReading: PlayerReading {
        var reading = playingStream.tracks
        if let size = player?.currentItem?.presentationSize, size.width > 0, size.height > 0 {
            reading.width = Int(size.width.rounded())
            reading.height = Int(size.height.rounded())
        }
        return reading
    }

    static func reading(of state: PlaybackEngineState) -> PlayerReading {
        var reading = PlayerReading()
        reading.width = state.videoInfo?.width
        reading.height = state.videoInfo?.height
        reading.channels = state.audioOutput?.channels
        reading.ranges = state.outputTransfer.map { transfer in
            switch transfer {
            case "pq": return [.hdr10]
            case "hlg": return [.hlg]
            default: return []
            }
        }
        return reading
    }

    // swiftlint:disable:next discouraged_optional_boolean
    private func delivery(isDirect: Bool?) -> PlayingFacts.Delivery {
        guard isServerTranscode else { return .untouched }
        switch isDirect {
        case true?: return .untouched
        case false?: return .converted
        case nil: return .unknown
        }
    }

    /// The file's audio track being played; nil when it can't be told which.
    private var playingSourceAudio: MediaStream? {
        let streams = currentMediaSource?.audioStreams ?? []
        if isServerTranscode { return streams.first { $0.index == activeAudioStreamIndex } }
        if streams.count == 1 { return streams[0] }
        guard let option = knownAudioOption, audioTracks.count == streams.count, streams.indices.contains(option) else { return nil }
        return streams[option]
    }
}
