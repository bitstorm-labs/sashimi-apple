import Foundation

/// What the playing stream is, as the Info panel shows it: the engine, the
/// container and codecs being played, the picture's size and range, how it
/// is decoded and whether a fallback happened. On a server transcode these
/// are the transcode's output; a value only the source could give is listed
/// in `fromSource`. Codec and format names only: no titles, file names or URLs.
struct StreamDetails: Equatable {
    enum Field: Hashable { case container, videoCodec, audioCodec }

    let engine: String          // "mpv" / "Apple"
    let container: String?; let videoCodec: String?; let audioCodec: String?
    let resolution: String?     // "3840×2160"
    let dynamicRange: String?   // "Dolby Vision (HDR10 base)", "HDR10", "HLG", "SDR"
    let decodePath: String?     // "Hardware (VideoToolbox)" / "Software"
    let droppedFrames: Int?
    let fallbackReason: String?
    /// A transcode whose output did not name these: they are the source's.
    var fromSource: Set<Field> = []
}

extension PlayerViewModel {
    /// One progress-diagnostic line every 60 report ticks (5 s each): every
    /// five minutes of an open player.
    static let progressDiagnosticTicks = 60

    static func logsProgressDiagnostic(onTick tick: Int) -> Bool {
        tick > 0 && tick % progressDiagnosticTicks == 0
    }

    /// The stages whose lines carry `engineDiagnosticFields()`. load.ready
    /// is logged before mpv's first frame, so its `hwdec=` is usually nil;
    /// teardown and progress carry the decode path in use.
    static let engineDiagnosticStages: Set<PlayerDiagnostics.Stage> = [.loadReady, .teardown, .progress]

    /// The server is transcoding this stream (the test `currentPlayMethod`
    /// uses): Direct play otherwise.
    var isServerTranscode: Bool {
        currentMediaSource?.transcodingUrl?.isEmpty == false
    }

    var streamDetails: StreamDetails {
        let state = engine?.state
        let source = currentMediaSource
        let video = source?.mediaStreams?.first { $0.type == "Video" }
        let transcode = isServerTranscode
        var fromSource: Set<StreamDetails.Field> = []
        func output(_ field: StreamDetails.Field, _ param: [String], source sourceValue: String?) -> String? {
            guard transcode else { return sourceValue }
            if let value = param.lazy.compactMap({ source?.transcodingQueryList($0)?.first }).first {
                return value
            }
            if sourceValue != nil { fromSource.insert(field) }
            return sourceValue
        }
        let container = output(.container, ["SegmentContainer", "Container"], source: source?.container)
        let videoCodec = output(.videoCodec, ["VideoCodec"], source: video?.codec)
        let audioCodec = playingAudioCodec(transcode: transcode, fromSource: &fromSource)
        let range = transcode
            ? Self.transcodeRange(transfer: state?.videoInfo?.transfer, outputsSDR: source?.transcodeOutputsSDR == true)
            : Self.dynamicRange(rangeType: video?.videoRangeType, transfer: state?.videoInfo?.transfer)
        return StreamDetails(
            engine: Self.engineName(activeEngineKind),
            container: container,
            videoCodec: videoCodec,
            audioCodec: audioCodec,
            resolution: Self.resolution(engine: state?.videoInfo, source: video),
            dynamicRange: range,
            decodePath: state?.decodePath.map(Self.decodePathLabel),
            droppedFrames: state?.droppedFrames,
            fallbackReason: lastEngineFallbackReason.map(PlayerDiagnostics.scrub),
            fromSource: fromSource
        )
    }

    /// engine=, hwdec=, droppedFrames=, audioIn=, audioOut= (the channel
    /// layouts before and after mpv's downmix), fallbackReason=: stamped on
    /// load.ready, teardown and the five-minute progress line.
    func engineDiagnosticFields() -> [String] {
        let state = engine?.state
        return [
            PlayerDiagnostics.field("engine", activeEngineKind.rawValue),
            PlayerDiagnostics.field("hwdec", state?.decodePath),
            PlayerDiagnostics.field("droppedFrames", state?.droppedFrames),
            PlayerDiagnostics.field("audioIn", state?.audioInput?.name),
            PlayerDiagnostics.field("audioOut", state?.audioOutput?.name),
            PlayerDiagnostics.field("fallbackReason", lastEngineFallbackReason)
        ]
    }

    /// `fields` plus the engine's, for the stages that carry them.
    func withEngineDiagnostics(_ stage: PlayerDiagnostics.Stage, _ fields: [String]) -> [String] {
        Self.engineDiagnosticStages.contains(stage) ? fields + engineDiagnosticFields() : fields
    }

    /// The five-minute progress line: where the play is, plus the engine
    /// fields (dropped frames climbing is what it is for).
    func logProgressDiagnostic() {
        guard hasActivePlayback else { return }
        diag(.progress, [
            PlayerDiagnostics.field("item", currentItem?.id),
            PlayerDiagnostics.field("positionSeconds", currentPlaybackSeconds()),
            PlayerDiagnostics.field("paused", playbackIsPaused())
        ])
    }

    /// The audio being played: mpv's selected track when it names a codec.
    /// Else, on a transcode, the output's `AudioCodec` ("copy" means the
    /// source's); then the stream the request asked for, the server's
    /// default, or the source's first audio stream.
    private func playingAudioCodec(transcode: Bool, fromSource: inout Set<StreamDetails.Field>) -> String? {
        if let state = engine?.state, let id = state.selectedAudioTrackID,
           let codec = state.audioTracks.first(where: { $0.id == id })?.codec, !codec.isEmpty {
            return codec
        }
        guard let source = currentMediaSource else { return nil }
        let output = transcode ? source.transcodingQueryList("AudioCodec")?.first : nil
        if let output, output.lowercased() != "copy" { return output }
        let audio = source.audioStreams
        let wanted = activeTrackRequest?.audioStreamIndex ?? source.defaultAudioStreamIndex
        let codec = (audio.first { $0.index == wanted } ?? audio.first)?.codec
        if transcode, output == nil, codec != nil { fromSource.insert(.audioCodec) }
        return codec
    }

    static func engineName(_ kind: PlaybackEngineKind) -> String {
        switch kind {
        case .avFoundation: return "Apple"
        case .mpv: return "mpv"
        }
    }

    /// What the engine decodes, else what the source says.
    static func resolution(engine: EngineVideoInfo?, source: MediaStream?) -> String? {
        if let engine, engine.width > 0, engine.height > 0 { return "\(engine.width)×\(engine.height)" }
        guard let width = source?.width, let height = source?.height else { return nil }
        return "\(width)×\(height)"
    }

    /// A transcode's range is what mpv sees arrive (the server may tone-map
    /// or strip Dolby Vision, which never survives a transcode): pq is HDR10,
    /// hlg HLG, anything else SDR. Before mpv reports, the server's own
    /// SDR decision, else unknown.
    static func transcodeRange(transfer: String?, outputsSDR: Bool) -> String? {
        switch transfer?.lowercased() {
        case "pq": return "HDR10"
        case "hlg": return "HLG"
        case nil, "": return outputsSDR ? "SDR" : nil
        default: return "SDR"
        }
    }

    /// Direct play: the server's `VideoRangeType` in words; with no range
    /// from the server, mpv's transfer decides as for a transcode.
    static func dynamicRange(rangeType: String?, transfer: String?) -> String? {
        if let rangeType, let label = rangeLabel(rangeType) { return label }
        return transcodeRange(transfer: transfer, outputsSDR: false)
    }

    private static func rangeLabel(_ rangeType: String) -> String? {
        let doviBases = ["DOVIWithHDR10": "HDR10", "DOVIWithHDR10Plus": "HDR10+", "DOVIWithHLG": "HLG",
                         "DOVIWithSDR": "SDR", "DOVIWithEL": "HDR10", "DOVIWithELHDR10Plus": "HDR10+"]
        if let base = doviBases[rangeType] {
            return String(localized: "Dolby Vision (\(base) base)",
                          comment: "Info panel: video range, a Dolby Vision stream and its fallback layer, e.g. HDR10")
        }
        switch rangeType {
        case "DOVI", "DOVIInvalid": return "Dolby Vision"
        case "HDR10": return "HDR10"
        case "HDR10Plus": return "HDR10+"
        case "HLG": return "HLG"
        case "SDR": return "SDR"
        default: return nil
        }
    }

    /// mpv `hwdec-current`: "no" (or empty) is software; VideoToolbox (and
    /// its copy-back mode) is named; anything else is hardware by its name.
    static func decodePathLabel(_ hwdec: String) -> String {
        switch hwdec.lowercased() {
        case "", "no": return String(localized: "Software", comment: "Info panel: video decoded on the CPU")
        case "videotoolbox", "videotoolbox-copy":
            return String(localized: "Hardware (VideoToolbox)", comment: "Info panel: video decoded by the hardware decoder")
        default:
            return String(localized: "Hardware (\(hwdec))", comment: "Info panel: video decoded by a named hardware decoder")
        }
    }
}
