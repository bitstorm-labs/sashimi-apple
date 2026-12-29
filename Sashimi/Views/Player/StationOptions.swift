import UIKit

/// Subtitles, audio and view mode for a channel. AVKit's transport bar carries
/// these for everything else, but a channel turns that bar off, so a hold on
/// the clickpad opens them here instead.
@MainActor
enum StationOptions {
    static func present(
        from host: UIViewController,
        model: PlayerViewModel,
        viewModes: VideoViewModeStore = .shared
    ) {
        guard host.presentedViewController == nil else { return }
        let sheet = UIAlertController(title: String(localized: "Options"), message: nil, preferredStyle: .actionSheet)

        let subtitle = model.subtitleTracks.first { $0.id == model.selectedSubtitleTrackId }?.displayName ?? String(localized: "Off")
        if !model.subtitleTracks.isEmpty {
            sheet.addAction(UIAlertAction(title: String(localized: "Subtitles: \(subtitle)"), style: .default) { _ in
                let pick = UIAlertController(title: String(localized: "Subtitles"), message: nil, preferredStyle: .actionSheet)
                for track in model.subtitleTracks {
                    pick.addAction(choice(track.displayName, isChosen: track.id == model.selectedSubtitleTrackId) {
                        model.selectSubtitleTrack(track)
                    })
                }
                pick.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
                host.present(pick, animated: true)
            })
        }

        let audio = model.audioTracks.first { $0.id == model.selectedAudioTrackId }?.menuLabel ?? String(localized: "Default")
        if model.audioTracks.count > 1 {
            sheet.addAction(UIAlertAction(title: String(localized: "Audio: \(audio)"), style: .default) { _ in
                let pick = UIAlertController(title: String(localized: "Audio"), message: nil, preferredStyle: .actionSheet)
                for track in model.audioTracks {
                    pick.addAction(choice(track.menuLabel, isChosen: track.id == model.selectedAudioTrackId) {
                        model.selectAudioTrack(track)
                    })
                }
                pick.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
                host.present(pick, animated: true)
            })
        }

        if sheet.actions.isEmpty {
            sheet.message = String(localized: "This programme has no subtitles or other audio tracks.")
        }
        sheet.addAction(viewModeAction(host: host, store: viewModes))
        sheet.addAction(UIAlertAction(title: String(localized: "Close"), style: .cancel))
        host.present(sheet, animated: true)
    }

    /// One of several, ticked when it is the one in use. An alert's buttons have
    /// no selected state, and VoiceOver reads the tick as a symbol (#943).
    static func choice(_ name: String, isChosen: Bool, pick: @escaping () -> Void) -> UIAlertAction {
        let action = UIAlertAction(title: (isChosen ? "✓ " : "") + name, style: .default) { _ in pick() }
        action.accessibilityLabel = isChosen ? SpokenText.joined([name, String(localized: "Selected")]) : name
        return action
    }

    /// "View Mode: Zoom" opens the same choices as the transport bar's View
    /// Mode menu, so a channel frames the picture the way any other video does.
    private static func viewModeAction(host: UIViewController, store: VideoViewModeStore) -> UIAlertAction {
        UIAlertAction(title: String(localized: "View Mode: \(store.activeMode.displayName)"), style: .default) { _ in
            let pick = UIAlertController(title: String(localized: "View Mode"), message: nil, preferredStyle: .actionSheet)
            for mode in VideoViewMode.allCases {
                pick.addAction(choice(mode.displayName, isChosen: mode == store.activeMode) { store.choose(mode) })
            }
            pick.addAction(choice(String(localized: "Use for All Videos"), isChosen: store.activeMode == store.defaultMode) {
                store.useActiveModeForAllVideos()
            })
            pick.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
            host.present(pick, animated: true)
        }
    }
}
