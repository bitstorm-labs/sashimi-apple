import SwiftUI

/// Settings > Playback > Player: which engine plays video (default Apple).
struct PlayerEngineSettingsView: View {
    @ObservedObject private var settings = PlaybackSettings.shared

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
