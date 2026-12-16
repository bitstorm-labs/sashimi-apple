import SwiftUI

/// Settings > Playback > Player: which engine plays video. Hidden behind the
/// `showPlayerEngineSetting` default until the mpv controls exist (stage 2), so
/// TestFlight users cannot reach the control-less stage-1 screen. Launch with
/// `-showPlayerEngineSetting YES` to show it.
struct PlayerEngineSettingsView: View {
    @ObservedObject private var settings = PlaybackSettings.shared

    static let defaultsKey = "showPlayerEngineSetting"

    static var isOffered: Bool { isOffered(in: .standard) }

    static func isOffered(in defaults: UserDefaults) -> Bool {
        defaults.bool(forKey: defaultsKey)
    }

    var body: some View {
        SettingsContainer {
            VStack(alignment: .leading, spacing: 16) {
                Text("Player")
                    .font(Typography.headline)
                    .foregroundStyle(SashimiTheme.textPrimary)
                    .padding(.bottom, 8)

                ForEach(PlayerEngineSetting.allCases) { engine in
                    SettingsPickerOptionRow(
                        title: engine.title,
                        subtitle: engine.summary,
                        isSelected: settings.playerEngine == engine
                    ) {
                        settings.playerEngine = engine
                    }
                }
            }
            .padding(.horizontal, 60)
            .padding(.bottom, 60)
        }
    }
}
