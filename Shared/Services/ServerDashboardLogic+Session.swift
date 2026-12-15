import Foundation

extension PlayMode {
    /// The mode in words, as Details shows it.
    var title: String {
        switch self {
        case .directPlay: return String(localized: "Direct play")
        case .convertingAudio: return String(localized: "Converting audio")
        case .convertingVideo: return String(localized: "Converting video")
        }
    }
}

struct DashboardDetailRow: Identifiable, Equatable {
    let label: String
    let value: String

    var id: String { label }
}

// How one stream reads on a card and in its Details.
extension ServerDashboardLogic {
    /// "mom · Living Room Roku"
    static func viewerLine(_ session: DashboardSession) -> String {
        [session.userName, session.deviceName].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// Everything Details shows. No addresses, paths or ids by construction.
    static func detailRows(for session: DashboardSession) -> [DashboardDetailRow] {
        let info = session.transcodingInfo
        let item = session.nowPlayingItem
        let video = item?.mediaStreams.first { $0.type == "Video" }
        var rows: [(String, String?)] = [
            (String(localized: "Viewer", comment: "stream details label"), session.userName),
            (String(localized: "Device", comment: "stream details label"), session.deviceName),
            (String(localized: "App", comment: "stream details label"), [session.client, session.applicationVersion].compactMap { $0 }.joined(separator: " ")),
            (String(localized: "Playing", comment: "stream details label"), item?.displayTitle),
            (String(localized: "Progress", comment: "stream details label"), progressText(positionTicks: session.playState?.positionTicks, runTimeTicks: item?.runTimeTicks)),
            (String(localized: "Play mode", comment: "stream details label"), playMode(info).title),
            (String(localized: "Why", comment: "stream details label"), plainReasons(info?.transcodeReasons ?? []).joined(separator: ", ")),
            (String(localized: "Source video", comment: "stream details label"), video?.displayTitle ?? resolutionLabel(width: video?.width, height: video?.height)),
            (String(localized: "Source audio", comment: "stream details label"), selectedAudioTitle(session))
        ]
        if let info {
            let sent = [info.container, info.videoCodec, info.audioCodec].compactMap { $0?.uppercased() }
            rows.append((String(localized: "Sent as", comment: "stream details label"), sent.joined(separator: " · ")))
            if playMode(info) == .convertingVideo, let type = info.hardwareAccelerationType, !type.isEmpty, type != "none" {
                rows.append((String(localized: "Hardware", comment: "stream details label"), accelerationName(type)))
            }
        }
        rows.append((String(localized: "Bitrate", comment: "stream details label"), bitrate(of: session).map(formatBitrate)))
        return rows.compactMap { label, value in
            guard let value, !value.isEmpty else { return nil }
            return DashboardDetailRow(label: label, value: redactIPs(value))
        }
    }

    // MARK: - Session presentation

    private static func selectedAudioTitle(_ session: DashboardSession) -> String? {
        guard let audio = selectedAudio(in: session) else { return nil }
        return audio.displayTitle ?? audio.codec?.uppercased()
    }

    /// "58:10 / 1:34:00"
    static func progressText(positionTicks: Int64?, runTimeTicks: Int64?) -> String? {
        guard let runTimeTicks, runTimeTicks > 0 else { return nil }
        return "\(clock(positionTicks ?? 0)) / \(clock(runTimeTicks))"
    }

    static func progressFraction(positionTicks: Int64?, runTimeTicks: Int64?) -> Double {
        guard let runTimeTicks, runTimeTicks > 0 else { return 0 }
        return min(max(Double(positionTicks ?? 0) / Double(runTimeTicks), 0), 1)
    }

    private static func clock(_ ticks: Int64) -> String {
        let total = Int(ticks / 10_000_000)
        let hours = total / 3_600
        let minutes = (total % 3_600) / 60
        let seconds = total % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, seconds)
            : String(format: "%d:%02d", minutes, seconds)
    }
}
