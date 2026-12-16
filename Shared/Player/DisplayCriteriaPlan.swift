import CoreMedia
import Foundation

/// What the TV is asked to switch to before mpv plays a title: its dynamic
/// range and frame rate (Settings → Match Content). AVPlayer asks for this
/// itself; mpv draws into a Metal layer and doesn't, so the app does.
struct DisplayCriteriaPlan: Equatable {
    enum Transfer: Equatable { case sdr, pq, hlg }

    let transfer: Transfer
    let refreshRate: Float
    let width: Int
    let height: Int

    /// The rates TVs switch to. A measured rate (23.976025) snaps to the
    /// nearest one.
    static let tvRates: [Float] = [23.976, 24, 25, 29.97, 30, 47.952, 48, 50, 59.94, 60, 100, 119.88, 120]
    /// The server didn't measure a rate: films are the common case.
    static let defaultRate: Float = 23.976

    /// Nil without a video stream (nothing to match). `transcodeIsSDR`: the
    /// server re-encodes the picture to SDR, whatever the source's range.
    static func make(for video: MediaStream?, transcodeIsSDR: Bool = false) -> DisplayCriteriaPlan? {
        guard let video, video.type == "Video" else { return nil }
        let measured = video.realFrameRate ?? video.averageFrameRate ?? defaultRate
        return DisplayCriteriaPlan(
            transfer: transcodeIsSDR ? .sdr : transfer(forRange: video.videoRangeType),
            refreshRate: snapped(measured),
            width: video.width ?? 1920,
            height: video.height ?? 1080
        )
    }

    /// Jellyfin's `VideoRangeType` (Plex's is translated to it). Dolby Vision
    /// plays as its base layer on mpv, so a profile with a PQ base asks for
    /// HDR10's mode; `DOVIWithSDR` has an SDR base.
    static func transfer(forRange range: String?) -> Transfer {
        switch range {
        case "HLG", "DOVIWithHLG": return .hlg
        case "DOVIWithSDR": return .sdr
        case "HDR10", "HDR10Plus": return .pq
        case let range? where range.hasPrefix("DOVI"): return .pq
        default: return .sdr
        }
    }

    /// The plan for what `source` streams: its video, SDR when the
    /// server's transcode outputs SDR.
    static func make(for source: MediaSourceInfo) -> DisplayCriteriaPlan? {
        make(for: source.mediaStreams?.first { $0.type == "Video" }, transcodeIsSDR: source.transcodeOutputsSDR)
    }

    static func snapped(_ rate: Float) -> Float {
        guard rate.isFinite, rate > 0 else { return defaultRate }
        return tvRates.min { abs($0 - rate) < abs($1 - rate) } ?? defaultRate
    }

    /// HEVC, never Dolby Vision (mpv outputs the base layer): BT.2020 with PQ
    /// or HLG for HDR, BT.709 for SDR.
    func formatDescription() -> CMFormatDescription? {
        let extensions: [CFString: Any]
        switch transfer {
        case .sdr:
            extensions = [
                kCMFormatDescriptionExtension_TransferFunction: kCMFormatDescriptionTransferFunction_ITU_R_709_2,
                kCMFormatDescriptionExtension_ColorPrimaries: kCMFormatDescriptionColorPrimaries_ITU_R_709_2,
                kCMFormatDescriptionExtension_YCbCrMatrix: kCMFormatDescriptionYCbCrMatrix_ITU_R_709_2
            ]
        case .pq, .hlg:
            extensions = [
                kCMFormatDescriptionExtension_TransferFunction: transfer == .hlg
                    ? kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG
                    : kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ,
                kCMFormatDescriptionExtension_ColorPrimaries: kCMFormatDescriptionColorPrimaries_ITU_R_2020,
                kCMFormatDescriptionExtension_YCbCrMatrix: kCMFormatDescriptionYCbCrMatrix_ITU_R_2020
            ]
        }
        var format: CMFormatDescription?
        let status = CMVideoFormatDescriptionCreate(
            allocator: nil,
            codecType: kCMVideoCodecType_HEVC,
            width: Int32(clamping: width),
            height: Int32(clamping: height),
            extensions: extensions as CFDictionary,
            formatDescriptionOut: &format
        )
        return status == noErr ? format : nil
    }
}

extension MediaSourceInfo {
    /// The server re-encodes this source's video to SDR, so the TV must not
    /// be asked for HDR. Jellyfin: a tone-map (`VideoRangeTypeNotSupported`)
    /// or an H.264 output (`VideoCodec=` lists the output codec first).
    /// Plex: its decision (`videoTranscodeOutputsSDR`). Never on direct play.
    var transcodeOutputsSDR: Bool {
        guard let transcodingUrl, !transcodingUrl.isEmpty else { return false }
        if videoTranscodeOutputsSDR { return true }
        if transcodeReasons?.contains(ServerDashboardLogic.toneMapReason) == true { return true }
        let outputCodec = URLComponents(string: transcodingUrl)?.queryItems?
            .first { $0.name.caseInsensitiveCompare("VideoCodec") == .orderedSame }?
            .value?.split(separator: ",").first?.lowercased()
        return outputCodec == "h264" || outputCodec == "avc"
    }
}

/// Asks the display for a plan and lets it go. The tvOS app's
/// `DisplayCriteriaController` talks to `AVDisplayManager`; tests record.
@MainActor
protocol DisplayCriteriaApplying: AnyObject {
    /// Nil: the title has no video stream; the TV goes back to its default.
    func apply(_ plan: DisplayCriteriaPlan?)
    func clear()
}
