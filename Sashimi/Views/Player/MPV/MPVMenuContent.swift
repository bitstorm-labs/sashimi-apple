import Foundation

/// One row of a top-row menu: what it says and whether it is the one in force (✓).
struct MPVMenuRow: Equatable, Identifiable {
    let id: String
    let title: String
    let subtitle: String?
    let isSelected: Bool

    init(id: String, title: String, subtitle: String? = nil, isSelected: Bool) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.isSelected = isSelected
    }
}

extension MPVMenuTab {
    /// The tab's label in the top row (mockup 1).
    var title: String {
        switch self {
        case .info: return String(localized: "Info")
        case .audio: return String(localized: "Audio")
        case .subtitles: return String(localized: "Subtitles")
        case .quality: return String(localized: "Quality")
        case .speed: return String(localized: "Speed")
        case .zoom: return String(localized: "Zoom")
        case .episodes: return String(localized: "Episodes")
        }
    }

    /// The button's glyph: the Apple screen's own for the menus both
    /// players have.
    var systemImage: String {
        switch self {
        case .info: return "info.circle"
        case .audio: return "waveform"
        case .subtitles: return "captions.bubble"
        case .quality: return "gearshape"
        case .speed: return "speedometer"
        case .zoom: return "aspectratio"
        case .episodes: return "list.bullet"
        }
    }
}

/// What the mpv top row's menus list and what a pick does. The options are
/// the Apple player's (`TVPlayerMenus.buildMenus`, `TVPlayerView.viewModeMenu`)
/// plus "Original" quality; picks go through `PlayerViewModel`, never an
/// engine type, except the view mode, which the engine draws.
enum MPVMenuContent {
    static let useForAllID = "use-for-all"

    private struct Speed {
        let id: String
        let title: String
        let rate: Float
    }

    /// The Apple player's Speed menu.
    private static var speeds: [Speed] {
        [
            Speed(id: "0.5", title: "0.5×", rate: 0.5), Speed(id: "0.75", title: "0.75×", rate: 0.75),
            Speed(id: "1", title: String(localized: "1× Normal"), rate: 1.0),
            Speed(id: "1.25", title: "1.25×", rate: 1.25), Speed(id: "1.5", title: "1.5×", rate: 1.5),
            Speed(id: "2", title: "2×", rate: 2.0)
        ]
    }

    /// The tabs the top row shows. Episodes only for an episode outside a
    /// station; Audio and Subtitles only when there is something to pick.
    @MainActor static func tabs(viewModel: PlayerViewModel) -> [MPVMenuTab] {
        MPVMenuTab.allCases.filter { tab in
            switch tab {
            case .audio: return !viewModel.audioTracks.isEmpty
            case .subtitles: return !viewModel.subtitleTracks.isEmpty
            case .episodes: return viewModel.currentItem?.type == .episode && !viewModel.isWatchingStation
            default: return true
            }
        }
    }

    /// A short line under the panel's tab name: what is in force when the
    /// rows alone don't say it (Auto's current cap, the saved view mode).
    @MainActor static func status(for tab: MPVMenuTab, viewModel: PlayerViewModel, viewModes: VideoViewModeStore) -> String? {
        switch tab {
        case .quality: return viewModel.qualityStatusLabel
        case .zoom: return viewModes.activeMode.displayName
        default: return nil
        }
    }

    /// Whether selecting `tab` opens a panel: Info always (its panel shows
    /// the title and stream, nothing to pick), the others when they list rows.
    @MainActor static func hasContent(_ tab: MPVMenuTab, viewModel: PlayerViewModel, viewModes: VideoViewModeStore) -> Bool {
        tab == .info || !rows(for: tab, viewModel: viewModel, viewModes: viewModes).isEmpty
    }

    /// A section break drawn above `row`: nil for none, "" for a plain gap,
    /// else the section's title ("Low bandwidth").
    static func sectionTitle(before row: MPVMenuRow, in tab: MPVMenuTab) -> String? {
        switch tab {
        case .quality where row.id == QualityOption.lowBandwidthTiers.first?.rawValue:
            return String(localized: "Low bandwidth")
        case .zoom where row.id == useForAllID:
            return ""
        default:
            return nil
        }
    }

    @MainActor static func rows(for tab: MPVMenuTab, viewModel: PlayerViewModel, viewModes: VideoViewModeStore) -> [MPVMenuRow] {
        switch tab {
        case .info:
            // Info has no rows: `MPVInfoPanel` draws `MPVInfoContent`.
            return []
        case .audio:
            return viewModel.audioTracks.map {
                MPVMenuRow(id: $0.id, title: $0.menuLabel, isSelected: $0.id == viewModel.selectedAudioTrackId)
            }
        case .subtitles:
            return viewModel.subtitleTracks.map {
                MPVMenuRow(id: $0.id, title: $0.displayName, isSelected: $0.id == viewModel.selectedSubtitleTrackId)
            }
        case .quality:
            return (QualityOption.mpvTiers + QualityOption.lowBandwidthTiers).map {
                MPVMenuRow(id: $0.rawValue, title: $0.menuTitle, isSelected: $0 == viewModel.selectedQuality)
            }
        case .speed:
            let current = viewModel.playbackSpeed
            return speeds.map { MPVMenuRow(id: $0.id, title: $0.title, isSelected: $0.rate == current) }
        case .zoom:
            return zoomRows(viewModes)
        case .episodes:
            let currentID = viewModel.currentItem?.id
            return viewModel.seasonEpisodes.map {
                MPVMenuRow(id: $0.id, title: episodeTitle($0), isSelected: $0.id == currentID)
            }
        }
    }

    @MainActor static func choose(_ row: MPVMenuRow, in tab: MPVMenuTab, viewModel: PlayerViewModel, viewModes: VideoViewModeStore) async {
        switch tab {
        case .info:
            break
        case .audio:
            if let track = viewModel.audioTracks.first(where: { $0.id == row.id }) { viewModel.selectAudioTrack(track) }
        case .subtitles:
            if let track = viewModel.subtitleTracks.first(where: { $0.id == row.id }) { viewModel.selectSubtitleTrack(track) }
        case .quality:
            if let quality = QualityOption(rawValue: row.id) { await viewModel.changeQuality(quality) }
        case .speed:
            if let speed = speeds.first(where: { $0.id == row.id }) { viewModel.setPlaybackSpeed(speed.rate) }
        case .zoom:
            if row.id == useForAllID {
                viewModes.useActiveModeForAllVideos()
            } else if let mode = VideoViewMode(rawValue: row.id) {
                viewModes.choose(mode)
                viewModel.engine?.apply(viewMode: mode)
            }
        case .episodes:
            guard row.id != viewModel.currentItem?.id,
                  let item = viewModel.seasonEpisodes.first(where: { $0.id == row.id }) else { return }
            await viewModel.transition(to: item, automatic: false)
        }
    }

    /// Normal, Zoom, Stretch, then "Use for All Videos" (✓ once the active
    /// mode already is the default), as in the Apple player's View Mode menu.
    @MainActor private static func zoomRows(_ store: VideoViewModeStore) -> [MPVMenuRow] {
        let active = store.activeMode
        let modes = VideoViewMode.allCases.map {
            MPVMenuRow(id: $0.rawValue, title: $0.displayName, isSelected: $0 == active)
        }
        let useForAll = MPVMenuRow(
            id: useForAllID,
            title: String(localized: "Use for All Videos"),
            subtitle: String(localized: "Default: \(store.defaultMode.displayName)"),
            isSelected: active == store.defaultMode
        )
        return modes + [useForAll]
    }

    private static func episodeTitle(_ item: BaseItemDto) -> String {
        guard let index = item.indexNumber else { return item.name }
        return "\(index). \(item.name)"
    }
}
