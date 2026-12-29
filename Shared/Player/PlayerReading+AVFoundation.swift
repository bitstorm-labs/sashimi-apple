import AVFoundation
import AVKit
import UIKit

/// Reads the stream AVPlayer is playing off its own tracks: for HLS too,
/// where the asset lists none.
extension PlayerReading {
    @MainActor
    init(item: AVPlayerItem) async {
        self.init()
        for track in item.tracks where track.isEnabled {
            guard let assetTrack = track.assetTrack,
                  let format = try? await assetTrack.load(.formatDescriptions).first else { continue }
            switch assetTrack.mediaType {
            case .video: readVideo(format)
            case .audio: readAudio(format)
            default: continue
            }
        }
    }

    mutating func readVideo(_ format: CMFormatDescription) {
        let size = CMVideoFormatDescriptionGetDimensions(format)
        width = Int(size.width)
        height = Int(size.height)
        ranges = Self.ranges(of: format)
    }

    mutating func readAudio(_ format: CMFormatDescription) {
        audioCodec = Self.code(CMFormatDescriptionGetMediaSubType(format))
        if let count = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee.mChannelsPerFrame, count > 0 {
            channels = Int(count)
        }
        var size = 0
        if let cookie = CMAudioFormatDescriptionGetMagicCookie(format, sizeOut: &size) {
            isAtmos = Self.carriesAtmos(cookie: Data(bytes: cookie, count: size))
        }
    }

    /// Nil when the stream names no transfer function: it may still be HDR.
    private static func ranges(of format: CMFormatDescription) -> [PictureRange]? {
        func value(_ key: CFString) -> Any? { CMFormatDescriptionGetExtension(format, extensionKey: key) }
        let atoms = value(kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms) as? [String: Any] ?? [:]
        let isDolbyVision = ["dvh1", "dvhe", "dva1", "dvav"].contains(code(CMFormatDescriptionGetMediaSubType(format)))
            || ["dvcC", "dvvC", "dvwC"].contains { atoms[$0] != nil }
        let transfer = value(kCMFormatDescriptionExtension_TransferFunction) as? String
        if transfer == nil, !isDolbyVision { return nil }
        var base: [PictureRange] = []
        if transfer == kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ as String { base = [.hdr10] }
        if transfer == kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG as String { base = [.hlg] }
        return isDolbyVision ? [.dolbyVision] + base : base
    }

    /// Whether an E-AC-3 track's `dec3` box (ETSI TS 102 366, F.6) flags
    /// object audio, which is how a file says its track is Atmos.
    static func carriesAtmos(cookie: Data) -> Bool {
        guard let name = cookie.range(of: Data("dec3".utf8)) else { return false }
        let bytes = [UInt8](cookie[name.upperBound...])
        guard bytes.count > 2 else { return false }
        var position = 2
        for _ in 0...(bytes[1] & 0b111) {
            // Three bytes a substream, four with dependent substreams.
            guard position + 2 < bytes.count else { return false }
            position += (bytes[position + 2] >> 1) & 0b1111 > 0 ? 4 : 3
        }
        return position < bytes.count && bytes[position] & 1 == 1
    }

    private static func code(_ value: FourCharCode) -> String {
        String(bytes: [24, 16, 8, 0].map { UInt8((value >> $0) & 0xFF) }, encoding: .ascii) ?? ""
    }
}

/// Which ranges the screen in use shows.
enum DisplayRanges {
    /// HDR10+ is never listed: Apple doesn't say whether its extra data is
    /// used, and HDR10 is true either way.
    @MainActor
    static func current() -> Set<PictureRange> {
        guard showsHDR else { return [] }
        let modes = AVPlayer.availableHDRModes
        var ranges: Set<PictureRange> = []
        if modes.contains(.dolbyVision) { ranges.insert(.dolbyVision) }
        if modes.contains(.hdr10) { ranges.insert(.hdr10) }
        if modes.contains(.hlg) { ranges.insert(.hlg) }
        return ranges
    }

    /// `availableHDRModes` says what the device and screen could do. A TV
    /// also has to be in an HDR mode, or be switched to one (Match Content);
    /// a phone's screen has to be brighter than SDR white.
    @MainActor
    private static var showsHDR: Bool {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first else { return false }
        #if os(tvOS)
        let matches = scene.windows.first?.avDisplayManager.isDisplayCriteriaMatchingEnabled == true
        return matches || scene.screen.currentEDRHeadroom > 1
        #else
        return scene.screen.potentialEDRHeadroom > 1
        #endif
    }
}
