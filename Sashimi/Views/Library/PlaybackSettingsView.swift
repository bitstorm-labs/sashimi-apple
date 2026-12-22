import SwiftUI

struct PlaybackSettingsView: View {
    @ObservedObject private var settings = PlaybackSettings.shared
    @ObservedObject private var viewModes = VideoViewModeStore.shared
    /// Nil until the client answers; drives the Auto-quality diagnostics row.
    @State private var bandwidthStatus: JellyfinClient.BandwidthStatus?

    var body: some View {
        SettingsContainer {
            VStack(alignment: .leading, spacing: 24) {
                Text("Playback Settings")
                    .font(Typography.headline)
                    .foregroundStyle(SashimiTheme.textPrimary)
                    .padding(.bottom, 8)

                // Video Quality Section
                SettingsSection(title: String(localized: "Video Quality")) {
                    SettingsNavigationRow(title: String(localized: "Maximum Bitrate"), subtitle: bitrateLabel) {
                        VideoQualitySettingsView()
                    }
                    SettingsToggleRow(title: String(localized: "Always Play Original"), isOn: $settings.forceDirectPlay)
                    // Auto's real ceiling was invisible: a stream capped by a
                    // failed bandwidth probe looked like a struggling server.
                    // Adaptive Auto, and so its measurement, is Jellyfin's.
                    if settings.maxBitrate == 0 && Self.showsAutoLimit {
                        SettingsInfoRow(label: String(localized: "Auto Limit"), value: autoLimitLabel)
                    }
                }

                Text("Plays the original file untouched, never converted. If your connection cannot keep up, playback may stall rather than drop quality.")
                    .font(Typography.captionSmall)
                    .foregroundStyle(SashimiTheme.textTertiary)
                    .padding(.horizontal, 8)

                // Video Player Section
                SettingsSection(title: String(localized: "Video Player")) {
                    SettingsToggleRow(title: String(localized: "Show Episode Navigation Controls"), isOn: $settings.showEpisodeNavigationControls)
                    SettingsNavigationRow(title: String(localized: "Player"), subtitle: settings.playerEngine.title) {
                        PlayerEngineSettingsView()
                    }
                    SettingsNavigationRow(title: String(localized: "Default View Mode"), subtitle: viewModes.defaultMode.displayName) {
                        ViewModeSettingsView()
                    }
                }

                // Playback Behavior Section
                SettingsSection(title: String(localized: "Playback Behavior")) {
                    SettingsToggleRow(title: String(localized: "Auto-Play Next Episode"), isOn: $settings.autoPlayNextEpisode)
                    SettingsToggleRow(title: String(localized: "Auto-Skip Intro"), isOn: $settings.autoSkipIntro)
                    SettingsToggleRow(title: String(localized: "Auto-Skip Credits"), isOn: $settings.autoSkipCredits)
                    SettingsToggleRow(title: String(localized: "Play Theme Songs"), isOn: $settings.playThemeSongs)
                    SettingsToggleRow(title: String(localized: "Play Trailers on Detail Pages"), isOn: $settings.playHeroTrailers)
                    SettingsNavigationRow(title: String(localized: "TV Shuffle"), subtitle: settings.tvShuffleMode.title) {
                        TVShuffleSettingsView()
                    }
                }

                Text("Auto-skip uses the skip segments your server provides: built in on Jellyfin 10.10 and later, or from the intro-skipper plugin on older versions.")
                    .font(Typography.captionSmall)
                    .foregroundStyle(SashimiTheme.textTertiary)
                    .padding(.horizontal, 8)

                // Resume Section
                SettingsSection(title: String(localized: "Resume Playback")) {
                    SettingsNavigationRow(title: String(localized: "Resume Threshold"), subtitle: resumeLabel) {
                        ResumeThresholdSettingsView()
                    }
                }

                // Audio Section
                SettingsSection(title: String(localized: "Audio")) {
                    SettingsNavigationRow(title: String(localized: "Preferred Language"), subtitle: audioLanguageLabel) {
                        LanguagePickerView(title: String(localized: "Audio Language"), selection: $settings.preferredAudioLanguage)
                    }
                }

                // Subtitles Section
                SettingsSection(title: String(localized: "Subtitles")) {
                    SettingsToggleRow(title: String(localized: "Enable Subtitles"), isOn: $settings.subtitlesEnabled)
                    if settings.subtitlesEnabled {
                        SettingsNavigationRow(title: String(localized: "Preferred Language"), subtitle: subtitleLanguageLabel) {
                            LanguagePickerView(title: String(localized: "Subtitle Language"), selection: $settings.preferredSubtitleLanguage)
                        }
                    }
                }

                // Display Section
                SettingsSection(title: String(localized: "Display")) {
                    SettingsToggleRow(title: String(localized: "24-Hour Time"), isOn: $settings.use24HourTime)
                    SettingsToggleRow(title: String(localized: "Show Quality Badges"), isOn: $settings.showQualityBadges)
                    SettingsToggleRow(title: String(localized: "Show Review Ratings"), isOn: $settings.showReviewRatings)
                    SettingsToggleRow(title: String(localized: "Use Episode Ratings"), isOn: $settings.useEpisodeRatings)
                }
            }
            .padding(.horizontal, 60)
            .padding(.bottom, 60)
        }
        .task {
            guard Self.showsAutoLimit else { return }
            bandwidthStatus = await SessionManager.shared.currentClient.bandwidthStatus
        }
    }

    /// The Auto Limit readout: the active server's measured cap, wherever
    /// adaptive quality runs.
    @MainActor private static var showsAutoLimit: Bool {
        SessionManager.shared.activeCapabilities.adaptiveQuality
    }

    /// The cap Auto is actually sending, and whether it came from a real
    /// measurement or the fallback default.
    private var autoLimitLabel: String {
        guard let bandwidthStatus else { return String(localized: "Checking…") }
        let mbps = Int(round(Double(bandwidthStatus.cap) / 1_000_000))
        if bandwidthStatus.isMeasured { return String(localized: "\(mbps) Mbps measured") }
        return bandwidthStatus.skippedOnMeteredNetwork
            ? String(localized: "\(mbps) Mbps (not measured: metered network)")
            : String(localized: "\(mbps) Mbps (not measured)")
    }

    private var bitrateLabel: String {
        let bitrate = settings.maxBitrate
        if bitrate == 0 { return String(localized: "Auto") }
        if bitrate >= 1_000_000 { return String(localized: "\(bitrate / 1_000_000) Mbps") }
        return String(localized: "\(bitrate / 1000) Kbps")
    }

    private var resumeLabel: String {
        ResumeThresholdSettingsView.label(for: settings.resumeThresholdSeconds)
    }

    private var audioLanguageLabel: String {
        settings.preferredAudioLanguage.isEmpty ? String(localized: "System Default") : languageName(for: settings.preferredAudioLanguage)
    }

    private var subtitleLanguageLabel: String {
        settings.preferredSubtitleLanguage.isEmpty ? String(localized: "System Default") : languageName(for: settings.preferredSubtitleLanguage)
    }

    private func languageName(for code: String) -> String {
        Locale.current.localizedString(forLanguageCode: code) ?? code
    }
}

struct VideoQualitySettingsView: View {
    // Default must match PlaybackSettings.maxBitrate (0 = Auto).
    @AppStorage("maxBitrate") private var maxBitrate = 0

    let bitrateOptions = BitrateLadder.options.map { (label: $0.tvTitle, value: $0.bitrate) }

    var body: some View {
        SettingsContainer {
            VStack(alignment: .leading, spacing: 16) {
                Text("Video Quality")
                    .font(Typography.headline)
                    .foregroundStyle(SashimiTheme.textPrimary)
                    .padding(.bottom, 8)

                ForEach(bitrateOptions, id: \.value) { option in
                    SettingsPickerOptionRow(
                        title: option.label,
                        isSelected: maxBitrate == option.value
                    ) {
                        maxBitrate = option.value
                    }
                }
            }
            .padding(.horizontal, 60)
            .padding(.bottom, 60)
        }
    }
}

struct ResumeThresholdSettingsView: View {
    @AppStorage("resumeThresholdSeconds") private var resumeThresholdSeconds = 30

    /// The player never asks: past the threshold it resumes on its own,
    /// below it it starts over, and 0 resumes from any saved position. 0 was
    /// labelled "Always ask", which promised a prompt that never came; the
    /// stored values are unchanged.
    static let thresholdOptions = [
        (label: String(localized: "Always resume"), value: 0),
        (label: String(localized: "10 seconds"), value: 10),
        (label: String(localized: "30 seconds"), value: 30),
        (label: String(localized: "1 minute"), value: 60),
        (label: String(localized: "2 minutes"), value: 120),
        (label: String(localized: "5 minutes"), value: 300),
        (label: String(localized: "10 minutes"), value: 600),
    ]

    /// What the screen says the threshold does.
    static let caption = String(localized: "Resume where you left off once you've watched more than this. Anything less starts from the beginning.")

    /// A threshold's name, in the picker and on the Settings row.
    static func label(for seconds: Int) -> String {
        if let option = thresholdOptions.first(where: { $0.value == seconds }) { return option.label }
        if seconds >= 120 { return String(localized: "\(seconds / 60) minutes") }
        if seconds >= 60 { return String(localized: "1 minute") }
        return String(localized: "\(seconds) seconds")
    }

    var body: some View {
        SettingsContainer {
            VStack(alignment: .leading, spacing: 16) {
                Text("Resume Threshold")
                    .font(Typography.headline)
                    .foregroundStyle(SashimiTheme.textPrimary)
                    .padding(.bottom, 8)

                Text(Self.caption)
                    .font(Typography.caption)
                    .foregroundStyle(SashimiTheme.textSecondary)
                    .padding(.bottom, 16)

                ForEach(Self.thresholdOptions, id: \.value) { option in
                    SettingsPickerOptionRow(
                        title: option.label,
                        isSelected: resumeThresholdSeconds == option.value
                    ) {
                        resumeThresholdSeconds = option.value
                    }
                }
            }
            .padding(.horizontal, 60)
            .padding(.bottom, 60)
        }
    }
}

struct TVShuffleSettingsView: View {
    @ObservedObject private var settings = PlaybackSettings.shared

    var body: some View {
        SettingsContainer {
            VStack(alignment: .leading, spacing: 16) {
                Text("TV Shuffle")
                    .font(Typography.headline)
                    .foregroundStyle(SashimiTheme.textPrimary)
                    .padding(.bottom, 8)

                Text("What a TV library's Shuffle button plays. A show's own Shuffle always picks a random episode.")
                    .font(Typography.caption)
                    .foregroundStyle(SashimiTheme.textSecondary)
                    .padding(.bottom, 16)

                ForEach(TVShuffleMode.allCases) { mode in
                    SettingsPickerOptionRow(
                        title: mode.title,
                        subtitle: mode.detail,
                        isSelected: settings.tvShuffleMode == mode
                    ) {
                        settings.tvShuffleMode = mode
                    }
                }
            }
            .padding(.horizontal, 60)
            .padding(.bottom, 60)
        }
    }
}

struct LanguagePickerView: View {
    let title: String
    @Binding var selection: String

    let languages = [
        (code: "", name: String(localized: "System Default")),
        (code: "en", name: String(localized: "English")),
        (code: "es", name: String(localized: "Spanish")),
        (code: "fr", name: String(localized: "French")),
        (code: "de", name: String(localized: "German")),
        (code: "it", name: String(localized: "Italian")),
        (code: "pt", name: String(localized: "Portuguese")),
        (code: "ja", name: String(localized: "Japanese")),
        (code: "ko", name: String(localized: "Korean")),
        (code: "zh", name: String(localized: "Chinese")),
        (code: "ru", name: String(localized: "Russian")),
        (code: "ar", name: String(localized: "Arabic")),
        (code: "hi", name: String(localized: "Hindi")),
        (code: "nl", name: String(localized: "Dutch")),
        (code: "pl", name: String(localized: "Polish")),
        (code: "sv", name: String(localized: "Swedish")),
        (code: "da", name: String(localized: "Danish")),
        (code: "no", name: String(localized: "Norwegian")),
        (code: "fi", name: String(localized: "Finnish")),
    ]

    var body: some View {
        SettingsContainer {
            VStack(alignment: .leading, spacing: 16) {
                Text(title)
                    .font(Typography.headline)
                    .foregroundStyle(SashimiTheme.textPrimary)
                    .padding(.bottom, 8)

                ForEach(languages, id: \.code) { language in
                    SettingsPickerOptionRow(
                        title: language.name,
                        isSelected: selection == language.code
                    ) {
                        selection = language.code
                    }
                }
            }
            .padding(.horizontal, 60)
            .padding(.bottom, 60)
        }
    }
}
