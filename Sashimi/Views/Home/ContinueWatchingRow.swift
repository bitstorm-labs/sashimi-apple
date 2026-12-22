import SwiftUI

struct ContinueWatchingRow: View {
    let items: [BaseItemDto]
    var libraryNames: [String: String] = [:]  // Item ID -> Library name mapping
    let onSelect: (BaseItemDto) -> Void
    var onPlay: ((BaseItemDto) -> Void)?  // Optional: immediate playback on Play button
    /// "Remove from Continue Watching" in the card's long-press menu (#742).
    var onRemove: ((BaseItemDto) -> Void)?

    /// Which card has focus, so a removal can hand focus to its neighbour
    /// rather than letting tvOS re-resolve it (often onto the rail).
    @FocusState private var focusedId: String?

    private func isYouTube(_ item: BaseItemDto) -> Bool {
        guard let libraryName = libraryNames[item.id] else { return false }
        return libraryName.lowercased().contains("youtube")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Continue Watching")
                .font(.system(size: 40, weight: .bold))
                .foregroundStyle(SashimiTheme.textPrimary)
                .padding(.horizontal, 80)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 40) {
                    ForEach(items) { item in
                        ContinueWatchingCard(
                            item: item,
                            isYouTube: isYouTube(item),
                            focus: $focusedId,
                            onSelect: { onSelect(item) },
                            onPlayPause: onPlay != nil ? { onPlay?(item) } : nil,
                            onRemove: onRemove != nil ? { remove(item) } : nil
                        )
                    }
                }
                .padding(.horizontal, 80)
                .padding(.vertical, 20)
            }
        }
    }

    private func remove(_ item: BaseItemDto) {
        let neighbour = ContinueWatchingRemoval.focusAfterRemoving(item.id, from: items.map(\.id))
        onRemove?(item)
        // After the context menu has closed, hand focus to the card that
        // takes the removed one's place.
        if let neighbour {
            DispatchQueue.main.async { focusedId = neighbour }
        }
    }
}

struct ContinueWatchingCard: View {
    let item: BaseItemDto
    var isYouTube: Bool = false  // Whether this is YouTube content
    /// The row's focus, keyed by item id.
    let focus: FocusState<String?>.Binding
    let onSelect: () -> Void
    var onPlayPause: (() -> Void)?  // Optional: immediate playback on Play/Pause button
    var onRemove: (() -> Void)?

    private var isFocused: Bool { focus.wrappedValue == item.id }

    // Check if parent series has backdrop images (regular shows have it, YouTube doesn't)
    private var seriesHasBackdrop: Bool {
        if let tags = item.parentBackdropImageTags, !tags.isEmpty {
            return true
        }
        return false
    }

    private var imageId: String {
        // For episodes with backdrops (regular shows), use series backdrop
        // For episodes without backdrops (YouTube), use episode's own thumbnail
        if item.type == .episode {
            return seriesHasBackdrop ? (item.seriesId ?? item.id) : item.id
        }
        return item.id
    }

    private var imageType: String {
        switch item.type {
        case .episode:
            return seriesHasBackdrop ? "Backdrop" : "Primary"
        case .video:
            return "Primary"
        default:
            return "Backdrop"
        }
    }

    // Fallback image types for when primary choice fails
    private var fallbackImageTypes: [String] {
        if item.type == .episode && !seriesHasBackdrop {
            return ["Thumb", "Backdrop"]
        }
        return ["Primary", "Thumb"]
    }

    private var displayTitle: String {
        switch item.type {
        case .movie, .video:
            return item.name
        case .series:
            return item.name.cleanedYouTubeTitle
        case .episode:
            return (item.seriesName ?? item.name).cleanedYouTubeTitle
        default:
            return item.name
        }
    }

    private var episodeInfoString: String {
        // For YouTube, show just the video title (no date)
        if isYouTube {
            return item.name
        }
        guard let label = EpisodeNumberLabel.text(season: item.parentIndexNumber, episode: item.indexNumber) else {
            return item.name
        }
        return "\(label) - \(item.name)"
    }

    var body: some View {
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 14) {
                ZStack(alignment: .bottom) {
                    AsyncItemImage(
                        itemId: imageId,
                        imageType: imageType,
                        maxWidth: ImageSizing.pixelWidth(points: 440),
                        fallbackImageTypes: fallbackImageTypes,
                        tagSource: item
                    )
                    .frame(width: 440, height: 248)
                    .overlay(
                        LinearGradient(
                            colors: [.clear, .clear, .black.opacity(0.85)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                    .overlay(alignment: .topLeading) {
                        if isYouTube {
                            YouTubeBadge()
                                .padding(10)
                        }
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 10) {
                            Image(systemName: "play.fill")
                                .font(.caption)
                                .foregroundStyle(SashimiTheme.link)

                            Text(remainingTimeString)
                                .font(.caption)
                                .fontWeight(.medium)
                                .foregroundStyle(SashimiTheme.textSecondary)
                        }

                        SashimiProgressBar(progress: item.progressPercent, height: 5, useGradient: true)
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 14)
                    .frame(width: 440, alignment: .leading)
                }
                .clipShape(RoundedRectangle(cornerRadius: 16))
                .overlay(
                    RoundedRectangle(cornerRadius: 16)
                        .stroke(isFocused ? SashimiTheme.focus : .clear, lineWidth: 4)
                )
                .shadow(color: isFocused ? SashimiTheme.focusGlow : .clear, radius: 15)

                VStack(alignment: .leading, spacing: 4) {
                    MarqueeText(
                        text: displayTitle,
                        isScrolling: isFocused,
                        height: 34
                    )
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundStyle(SashimiTheme.textPrimary)

                    if item.type == .episode {
                        MarqueeText(
                            text: episodeInfoString,
                            isScrolling: isFocused,
                            height: 26
                        )
                        .font(.system(size: 20))
                        .foregroundStyle(SashimiTheme.textSecondary)
                    } else if let year = item.productionYear {
                        Text(String(year))
                            .font(.system(size: 20))
                            .foregroundStyle(SashimiTheme.textTertiary)
                    }
                }
                .frame(width: 440, alignment: .leading)
            }
            .scaleEffect(isFocused ? 1.05 : 1.0)
            .animation(.spring(response: 0.35, dampingFraction: 0.7), value: isFocused)
        }
        .buttonStyle(PlainNoHighlightButtonStyle())
        .focused(focus, equals: item.id)
        .homeCard(item.id)
        .contextMenu {
            // Long-press Select, as on the library posters (MediaRow).
            if let onRemove {
                Button(role: .destructive, action: onRemove) {
                    Label("Remove from Continue Watching", systemImage: "minus.circle")
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityDescription)
        .accessibilityHint("Double-tap to resume playback, or press Play to start immediately")
        .onPlayPauseCommand {
            if let playPause = onPlayPause {
                playPause()
            }
        }
    }

    private var remainingTimeString: String {
        guard let total = item.runTimeTicks else { return "" }
        let played = item.userData?.playbackPositionTicks ?? 0
        let remaining = total - played
        return DateFormatting.formatRemainingTime(remaining) ?? ""
    }

    private var accessibilityDescription: String {
        var parts: [String] = [displayTitle]

        if item.type == .episode {
            parts.append(episodeInfoString)
        }

        parts.append(remainingTimeString)

        return parts.joined(separator: ", ")
    }
}
