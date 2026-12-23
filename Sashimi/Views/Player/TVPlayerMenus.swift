import AVKit
import SwiftUI

extension TVPlayerView {
    // MARK: - Transport Bar Menus

    /// Every action captures the view model and player weakly, never this
    /// struct: the menus live on the controllers, and nothing that outlives
    /// the screen may keep the AVPlayer alive (dismantleUIViewController).
    func buildMenus(includeAudio: Bool = false) -> [UIMenuElement] {
        var menus: [UIMenuElement] = []

        // Speed menu
        let speeds: [(String, Float)] = [
            ("0.5×", 0.5), ("0.75×", 0.75), (String(localized: "1× Normal"), 1.0),
            ("1.25×", 1.25), ("1.5×", 1.5), ("2×", 2.0)
        ]
        let currentRate = PlaybackSpeed.current(of: player)
        let speedActions = speeds.map { title, rate in
            UIAction(
                title: title,
                state: currentRate == rate ? .on : .off
            ) { [weak viewModel = self.viewModel] _ in
                // Not on the player: the next stream has to start at it too.
                viewModel?.setPlaybackSpeed(rate)
            }
        }
        let speedMenu = UIMenu(
            title: String(localized: "Speed"),
            image: UIImage(systemName: "speedometer"),
            children: speedActions
        )
        menus.append(speedMenu)

        if includeAudio { menus.append(audioMenu()) }

        // Subtitles menu
        let subtitleActions = viewModel.subtitleTracks.map { track in
            UIAction(
                title: track.displayName,
                state: track.id == viewModel.selectedSubtitleTrackId ? .on : .off
            ) { [weak viewModel = self.viewModel] _ in
                viewModel?.selectSubtitleTrack(track)
            }
        }
        if !subtitleActions.isEmpty {
            let subtitleMenu = UIMenu(
                title: String(localized: "Subtitles"),
                image: UIImage(systemName: "captions.bubble"),
                children: subtitleActions
            )
            menus.append(subtitleMenu)
        }

        // Quality menu. The subtitle names what is playing now ("Auto ·
        // 4 Mbps", "720p · 2 Mbps"), so a pick visibly takes effect.
        let qualityActions = { (tiers: [QualityOption]) in
            tiers.map { quality in
                UIAction(
                    title: quality.menuTitle,
                    state: viewModel.selectedQuality == quality ? .on : .off
                ) { [weak viewModel = self.viewModel] _ in
                    Task { await viewModel?.changeQuality(quality) }
                }
            }
        }
        let qualityMenu = UIMenu(
            title: String(localized: "Quality"),
            subtitle: viewModel.qualityStatusLabel,
            image: UIImage(systemName: "gearshape"),
            children: [
                UIMenu(options: .displayInline, children: qualityActions(QualityOption.standardTiers)),
                UIMenu(title: String(localized: "Low bandwidth"), options: .displayInline, children: qualityActions(QualityOption.lowBandwidthTiers))
            ]
        )
        menus.append(qualityMenu)

        menus.append(Self.viewModeMenu(store: viewModes))

        return menus
    }

    /// "View Mode": Normal, Zoom or Stretch for this session, plus "Use for
    /// All Videos" to save the active mode as the default. The entry's
    /// subtitle names the active mode.
    static func viewModeMenu(store: VideoViewModeStore) -> UIMenu {
        let active = store.activeMode
        let modeActions = VideoViewMode.allCases.map { mode in
            UIAction(
                title: mode.displayName,
                image: UIImage(systemName: mode.systemImage),
                state: mode == active ? .on : .off
            ) { _ in
                store.choose(mode)
            }
        }
        // Checked once the active mode already is the default, so the menu
        // answers "is this saved?" without a second screen.
        let useForAll = UIAction(
            title: String(localized: "Use for All Videos"),
            subtitle: String(localized: "Default: \(store.defaultMode.displayName)"),
            state: active == store.defaultMode ? .on : .off
        ) { _ in
            store.useActiveModeForAllVideos()
        }
        return UIMenu(
            title: String(localized: "View Mode"),
            subtitle: active.displayName,
            image: UIImage(systemName: "aspectratio"),
            children: [
                UIMenu(options: .displayInline, children: modeActions),
                UIMenu(options: .displayInline, children: [useForAll])
            ]
        )
    }

    private func audioMenu() -> UIMenu {
        let actions = viewModel.audioTracks.map { track in
            UIAction(
                title: track.menuLabel,
                state: track.id == viewModel.selectedAudioTrackId ? .on : .off
            ) { [weak viewModel = self.viewModel] _ in
                viewModel?.selectAudioTrack(track)
            }
        }
        return UIMenu(title: String(localized: "Audio"), image: UIImage(systemName: "speaker.wave.2"), children: actions)
    }
}

/// Whether the default AVKit transport bar needs Sashimi's own Audio menu.
///
/// Direct play leaves the choice to AVKit's native Audio tab, which lists
/// every track in the file. A transcode or remux carries ONE audio track
/// (#590), so the native tab can only show that one and a viewer could not
/// switch, say, a Portuguese dub to English. Then our menu, which lists the
/// source's streams and renegotiates the stream on a pick, is the only
/// working control. One track has nothing to switch to.
enum TransportAudioMenuPolicy {
    static func includesAudioMenu(usesServerSideAudioSelection: Bool, audioTrackCount: Int) -> Bool {
        usesServerSideAudioSelection && audioTrackCount > 1
    }
}
