import SwiftUI

/// TMDb and critic ratings; nothing when the title has neither.
struct DetailRatingsRow: View {
    let community: Double?
    let critic: Int?

    var body: some View {
        if community != nil || critic != nil {
            HStack(spacing: MobileSpacing.md) {
                if let community, community > 0 {
                    HStack(spacing: 4) {
                        Image("TMDBLogo", label: Text("TMDb rating"))
                            .resizable().scaledToFit()
                            .frame(height: 16)
                        Text(String(format: "%.1f", community))
                            .font(MobileTypography.scaled(14, weight: .bold))
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(SpokenText.tmdbRating(community))
                }

                if let critic {
                    HStack(spacing: 4) {
                        Text("🍅")
                            .font(MobileTypography.scaled(14))
                        Text("\(critic)%")
                            .font(MobileTypography.scaled(14, weight: .bold))
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(SpokenText.criticRating(critic))
                }
            }
            .foregroundStyle(MobileColors.textPrimary)
        }
    }
}

/// A line of ratings and badges. It is as high as a badge from the start: they
/// come in late, and would push the buttons below it down (#1168).
struct DetailBadgeLine<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ZStack(alignment: .leading) {
            SeriesStatusBadge(status: .continuing).hidden()
            DetailMediaBadges.badge("4K").hidden()
            WrappingHStack(spacing: MobileSpacing.sm) { content }
        }
    }
}

/// Resolution, video codec, audio format and audio language chips.
struct DetailMediaBadges: View {
    let info: MediaSourceInfo?
    @ScaledMetric(relativeTo: .caption2) private var logoHeight: CGFloat = 10

    var body: some View {
        if let info {
            // Onto a second line at large text sizes: squeezed, the channels were cut to "…".
            WrappingHStack(spacing: 6) {
                if let resolution = info.videoResolution {
                    Self.badge(resolution)
                }
                if let videoCodec = info.videoCodec {
                    Self.badge(DetailText.codec(videoCodec))
                }
                if let audioCodec = info.audioCodec, let channels = info.audioChannels {
                    audioBadge(codec: audioCodec, channels: channels)
                }
                // The audio language that will play, plus the others (#828).
                if let chip = info.audioLanguageChip(
                    preferredLanguage: PlaybackSettings.shared.preferredAudioLanguage
                ) {
                    Self.badge(chip.text())
                }
            }
        }
    }

    /// With the real Dolby/DTS wordmark where available (tvOS parity).
    @ViewBuilder
    private func audioBadge(codec: String, channels: Int) -> some View {
        if let logoName = DetailText.audioLogoName(codec) {
            HStack(spacing: 4) {
                Image(logoName)
                    .resizable().scaledToFit()
                    .frame(height: logoHeight)
                Text(DetailText.channels(channels))
                    .font(MobileTypography.scaled(11, weight: .bold))
                    .fixedSize()
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 4).fill(MobileColors.cardBackground))
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.white.opacity(0.3), lineWidth: 1))
            // The format's name, not its logo's file name.
            .accessibilityElement(children: .ignore)
            .accessibilityLabel([DetailText.codec(codec), DetailText.channels(channels)].joined(separator: " "))
        } else {
            Self.badge("\(DetailText.codec(codec)) \(DetailText.channels(channels))")
        }
    }

    fileprivate static func badge(_ text: String) -> some View {
        Text(text)
            .font(MobileTypography.scaled(11, weight: .bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 4).fill(MobileColors.cardBackground))
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.white.opacity(0.3), lineWidth: 1))
    }
}
