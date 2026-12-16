import Foundation

/// Which engine plays a title: the Player setting, then (under Automatic)
/// the title's video range against the display. Pure, so every rule is
/// pinned by `PlaybackEngineSelectionTests`.
enum PlaybackEngineSelection {
    /// Whether mpv renders Dolby Vision profile 5 (range `DOVI`, no HDR10
    /// base layer) correctly on a non-DV display. Flipped only by a passing
    /// device check (plan 3); until then profile 5 stays on AVPlayer.
    static let mpvRendersDolbyVisionProfile5 = false

    static func engine( // swiftlint:disable:this function_parameter_count
        setting: PlayerEngineSetting,
        videoRangeType: String?,
        displaySupportsDolbyVision: Bool,
        mpvAvailable: Bool,
        mpvRefusedThisPlay: Bool,
        isOffline: Bool
    ) -> PlaybackEngineKind {
        guard mpvAvailable, !isOffline, !mpvRefusedThisPlay else { return .avFoundation }
        switch setting {
        case .apple:
            return .avFoundation
        case .mpv:
            return .mpv
        case .automatic:
            let range = videoRangeType ?? ""
            // A DV display plays every DV flavour best through AVPlayer.
            if range.hasPrefix("DOVI"), displaySupportsDolbyVision { return .avFoundation }
            // Profile 5 has no fallback layer: on a non-DV display it needs a
            // tone-map mpv has not yet been checked to get right.
            if range == "DOVI", !mpvRendersDolbyVisionProfile5 { return .avFoundation }
            return .mpv
        }
    }

    /// The first video stream's `VideoRangeType`.
    static func videoRangeType(in streams: [MediaStream]?) -> String? {
        streams?.first { $0.type == "Video" }?.videoRangeType
    }

    /// Whether `streams` describe the video at all. Items handed over by
    /// Continue Watching, Top Shelf and Plex often carry none.
    static func hasVideoStream(in streams: [MediaStream]?) -> Bool {
        streams?.contains { $0.type == "Video" } ?? false
    }
}
