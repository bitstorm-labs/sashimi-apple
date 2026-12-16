import Foundation

/// What the playing stream is, as the Info panel shows it: the engine, the
/// source's container and codecs, the picture's size and range, how it is
/// decoded and whether a fallback happened. Codec and format names only: no
/// titles, file names or URLs.
struct StreamDetails: Equatable {
    let engine: String          // "mpv" / "Apple"
    let container: String?; let videoCodec: String?; let audioCodec: String?
    let resolution: String?     // "3840×2160"
    let dynamicRange: String?   // "Dolby Vision (HDR10 base)", "HDR10", "HLG", "SDR"
    let decodePath: String?     // "Hardware (VideoToolbox)" / "Software"
    let droppedFrames: Int?
    let fallbackReason: String?
}

extension PlayerViewModel {
    /// One progress-diagnostic line every 60 report ticks (5 s each): every
    /// five minutes of an open player.
    static let progressDiagnosticTicks = 60

    static func logsProgressDiagnostic(onTick tick: Int) -> Bool {
        tick > 0 && tick % progressDiagnosticTicks == 0
    }

    /// The stages whose lines carry `engineDiagnosticFields()`.
    static let engineDiagnosticStages: Set<PlayerDiagnostics.Stage> = [.loadReady, .teardown, .progress]

    var streamDetails: StreamDetails {
        let state = engine?.state
        let source = currentMediaSource
        let video = source?.mediaStreams?.first { $0.type == "Video" }
        return StreamDetails(
            engine: Self.engineName(activeEngineKind),
            container: source?.container,
            videoCodec: video?.codec,
            audioCodec: playingAudioCodec,
            resolution: Self.resolution(engine: state?.videoInfo, source: video),
            dynamicRange: Self.dynamicRange(
                rangeType: video?.videoRangeType,
                transfer: state?.videoInfo?.transfer,
                outputsSDR: source?.videoTranscodeOutputsSDR == true
            ),
            decodePath: state?.decodePath.map(Self.decodePathLabel),
            droppedFrames: state?.droppedFrames,
            fallbackReason: lastEngineFallbackReason
        )
    }

    /// engine=, hwdec=, droppedFrames=, fallbackReason=: stamped on
    /// load.ready, teardown and the five-minute progress line.
    func engineDiagnosticFields() -> [String] {
        let state = engine?.state
        return [
            PlayerDiagnostics.field("engine", activeEngineKind.rawValue),
            PlayerDiagnostics.field("hwdec", state?.decodePath),
            PlayerDiagnostics.field("droppedFrames", state?.droppedFrames),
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

    /// The audio being played: mpv's selected track when it names a codec,
    /// else the stream the request asked for, the server's default, or the
    /// source's first audio stream.
    private var playingAudioCodec: String? {
        if let state = engine?.state, let id = state.selectedAudioTrackID,
           let codec = state.audioTracks.first(where: { $0.id == id })?.codec, !codec.isEmpty {
            return codec
        }
        guard let source = currentMediaSource else { return nil }
        let audio = source.audioStreams
        let wanted = activeTrackRequest?.audioStreamIndex ?? source.defaultAudioStreamIndex
        return (audio.first { $0.index == wanted } ?? audio.first)?.codec
    }

    static func engineName(_ kind: PlaybackEngineKind) -> String {
        switch kind {
        case .avFoundation: return "Apple"
        case .mpv: return "mpv"
        case .vlc: return "VLC"
        }
    }

    /// What the engine decodes, else what the source says.
    static func resolution(engine: EngineVideoInfo?, source: MediaStream?) -> String? {
        if let engine, engine.width > 0, engine.height > 0 { return "\(engine.width)×\(engine.height)" }
        guard let width = source?.width, let height = source?.height else { return nil }
        return "\(width)×\(height)"
    }

    /// The server's `VideoRangeType` in words; a transcode to SDR is SDR;
    /// with no range from the server, mpv's transfer (`pq`, `hlg`) decides.
    static func dynamicRange(rangeType: String?, transfer: String?, outputsSDR: Bool) -> String? {
        if outputsSDR { return "SDR" }
        if let rangeType, let label = rangeLabel(rangeType) { return label }
        switch transfer?.lowercased() {
        case "pq": return "HDR10"
        case "hlg": return "HLG"
        case nil, "": return nil
        default: return "SDR"
        }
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
