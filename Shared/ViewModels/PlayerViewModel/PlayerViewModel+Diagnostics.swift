import Foundation

extension PlayerViewModel {
    /// Fields stamped on every diagnostic line from this instance.
    private var diagContext: [String] {
        [
            PlayerDiagnostics.field("vm", sessionTag),
            PlayerDiagnostics.field("attempt", playbackAttempt)
        ]
    }

    func diag(_ stage: PlayerDiagnostics.Stage, _ fields: [String] = []) {
        let fields = withEngineDiagnostics(stage, fields)
        diagObserver?(stage, fields)
        PlayerDiagnostics.event(stage, diagContext + fields)
    }

    func diagFailure(_ stage: PlayerDiagnostics.Stage, _ fields: [String] = []) {
        PlayerDiagnostics.failure(stage, diagContext + fields)
    }

    func diagDetail(_ stage: PlayerDiagnostics.Stage, _ fields: [String] = []) {
        PlayerDiagnostics.detail(stage, diagContext + fields)
    }

    /// Refreshes the stream-info chip from the server's own session view.
    /// Called when the player overlay becomes visible; cheap single GET.
    func refreshStreamInfo() async {
        await readPlayingStream()
        guard !isOfflinePlayback else {
            streamInfo = StreamInfo(method: .directPlay, detail: nil, reason: nil)
            return
        }
        let attempt = playbackAttempt
        // An answer about the title before this one, or one that lands after
        // the next has started, says nothing about what is playing.
        guard let session = try? await client.getOwnSession(),
              let playingID = session.nowPlayingItemId?.id, attempt == playbackAttempt,
              currentItem == nil || playingID == currentItem?.id else { return }

        let method = session.playState?.playMethod
        let info = session.transcodingInfo
        if let info { playingStream.serverOutput = info }

        if method == "Transcode", info == nil {
            // Transcode session whose ffmpeg already finished (or hasn't
            // registered yet): Jellyfin drops TranscodingInfo but PlayMethod
            // stays "Transcode". Keep the last known chip if we have one —
            // never fall through to "Direct Play" for a transcode session.
            if streamInfo == nil {
                streamInfo = StreamInfo(method: .transcode, detail: nil, reason: nil)
            }
        } else if method == "Transcode", let info {
            if info.isVideoDirect == true {
                // Container remux / audio conversion — video untouched, so the
                // source video bitrate IS the delivered speed. Show it.
                streamInfo = StreamInfo(method: .directStream, detail: sourceBitrateDetail, reason: nil)
            } else {
                var parts: [String] = []
                if let codec = info.videoCodec { parts.append(codec.uppercased()) }
                if let bitrate = info.bitrate, bitrate > 0 {
                    parts.append(PlaybackSelection.bitrateLabel(bitrate))
                } else if let source = sourceBitrateDetail {
                    // TranscodingInfo omitted the target bitrate — show source
                    parts.append(source)
                }
                let reason = info.transcodeReasons?.first.map(Self.humanTranscodeReason)
                streamInfo = StreamInfo(
                    method: .transcode,
                    detail: parts.isEmpty ? nil : parts.joined(separator: " "),
                    reason: reason
                )
            }
        } else if method == "DirectStream" {
            streamInfo = StreamInfo(method: .directStream, detail: sourceBitrateDetail, reason: nil)
        } else if method != nil {
            streamInfo = StreamInfo(method: .directPlay, detail: sourceBitrateDetail, reason: nil)
        }
    }

    /// Source file's overall bitrate ("4 Mbps") for direct play/stream chips —
    /// transcode sessions report the target bitrate via TranscodingInfo instead.
    private var sourceBitrateDetail: String? {
        // Prefer the container bitrate; fall back to the video stream's own
        // bitrate when the MediaSource omits it (some remuxed/direct files),
        // so the OSD speed chip is never blank.
        let bps = (currentMediaSource?.bitrate).flatMap { $0 > 0 ? $0 : nil }
            ?? currentMediaSource?.mediaStreams?.first(where: { $0.type == "Video" })?.bitRate
        guard let bps, bps > 0 else { return nil }
        return PlaybackSelection.bitrateLabel(bps)
    }

    private static func humanTranscodeReason(_ reason: String) -> String {
        switch reason {
        case "ContainerNotSupported": return String(localized: "container", comment: "why the server is transcoding")
        case "ContainerBitrateExceedsLimit": return String(localized: "bitrate limit", comment: "why the server is transcoding")
        case "VideoCodecNotSupported": return String(localized: "video codec", comment: "why the server is transcoding")
        case "AudioCodecNotSupported": return String(localized: "audio codec", comment: "why the server is transcoding")
        case "SubtitleCodecNotSupported": return String(localized: "subtitles", comment: "why the server is transcoding")
        case "VideoResolutionNotSupported": return String(localized: "resolution", comment: "why the server is transcoding")
        case "AudioChannelsNotSupported": return String(localized: "audio channels", comment: "why the server is transcoding")
        case "UnknownVideoStreamInfo", "UnknownAudioStreamInfo": return String(localized: "stream info", comment: "why the server is transcoding")
        default: return reason
        }
    }
}
