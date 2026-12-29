import SwiftUI
import NukeUI

// Row building blocks for DownloadsListView. Each row draws its own content
// only; the list decides taps, swipes and selection.

// MARK: - Grouping

/// A show's finished episodes under one header, or a single movie.
struct DownloadGroup: Identifiable {
    let id: String
    let items: [DownloadedItem]
    var isShow: Bool { items.first?.seriesId != nil }

    /// Groups episodes by show (per server), keeping the list's newest-first
    /// order between groups and episode order within a show.
    static func groups(_ completed: [DownloadedItem]) -> [DownloadGroup] {
        var order: [String] = []
        var byKey: [String: [DownloadedItem]] = [:]
        for item in completed {
            let key = item.seriesId.map { "\(item.serverID ?? "legacy"):series:\($0)" } ?? item.recordID
            if byKey[key] == nil { order.append(key) }
            byKey[key, default: []].append(item)
        }
        return order.map { key in
            let items = byKey[key] ?? []
            let sorted = items.first?.seriesId == nil ? items : items.sorted {
                let (first, second) = (DownloadSeason.rank($0.seasonNumber), DownloadSeason.rank($1.seasonNumber))
                return first == second ? ($0.episodeNumber ?? 0) < ($1.episodeNumber ?? 0) : first < second
            }
            return DownloadGroup(id: key, items: sorted)
        }
    }
}

extension DownloadedItem {
    var watchCandidate: DownloadWatchCandidate {
        DownloadWatchCandidate(recordID: recordID, sizeBytes: sizeBytes, isComplete: isComplete)
    }

    /// "42 min" or "1h 38m", as on the detail pages.
    var runtimeLabel: String? {
        guard let ticks = runTimeTicks, ticks > 0 else { return nil }
        let seconds = ticks / 10_000_000
        let hours = seconds / 3600
        let minutes = (seconds % 3600) / 60
        return hours > 0 ? String(localized: "\(hours)h \(minutes)m") : String(localized: "\(minutes) min")
    }
}

/// "[720p]  42 min · TMDb 7.6 · 777 MB": the quality as the poster cards'
/// chip, then runtime, community rating (when known) and size. Where that is
/// too wide (an episode on an iPhone) rating and size go on a second line,
/// and at large text sizes each part gets its own: nothing is cut.
struct DownloadMetadataLine: View {
    let item: DownloadedItem
    let communityRating: Double?

    private enum Part: Hashable {
        case quality, runtime(String), rating(Double), size
    }

    private var parts: [Part] {
        var parts: [Part] = [.quality]
        if let runtime = item.runtimeLabel { parts.append(.runtime(runtime)) }
        if let communityRating, communityRating > 0 { parts.append(.rating(communityRating)) }
        return parts + [.size]
    }

    var body: some View {
        let parts = parts
        let split = parts.firstIndex { if case .rating = $0 { true } else { $0 == .size } } ?? parts.endIndex
        ViewThatFits(in: .horizontal) {
            lines([parts])
            lines([Array(parts[..<split]), Array(parts[split...])])
            lines(parts.map { [$0] })
        }
        .font(MobileTypography.scaled(12))
        .foregroundStyle(MobileColors.textTertiary)
        .lineLimit(1)
    }

    private func lines(_ lines: [[Part]]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(lines, id: \.self) { line in
                HStack(spacing: 4) {
                    ForEach(line, id: \.self) { part in
                        view(for: part)
                        if part != .quality, part != line.last { separator }
                    }
                }
                // Only a line that fits is shown; one that just fits could
                // still lose a fraction of a point and cut its chip.
                .fixedSize()
            }
        }
    }

    @ViewBuilder
    private func view(for part: Part) -> some View {
        switch part {
        case .quality:
            QualityBadge(
                label: item.downloadQuality.shortLabel,
                fontSize: 10,
                horizontalPadding: 5,
                verticalPadding: 2,
                cornerRadius: 4
            )
            .padding(.trailing, 2)
        case .runtime(let runtime):
            Text(runtime)
        case .rating(let rating):
            Image("TMDBLogo", label: Text("TMDb rating"))
                .resizable().scaledToFit()
                .frame(height: 10)
                .accessibilityLabel("TMDb")
            Text(String(format: "%.1f", rating))
        case .size:
            Text(item.formattedSize)
        }
    }

    private var separator: some View {
        Text("·").accessibilityHidden(true)
    }
}

// MARK: - Artwork

@MainActor
enum DownloadArtwork {
    /// The widths the server's pictures are asked for at.
    enum Width: CaseIterable {
        case row, still, snippet

        @MainActor var pixels: Int {
            switch self {
            case .row: return ImageSizing.pixelWidth(points: 60)
            case .still: return ImageSizing.pixelWidth(points: 112)
            case .snippet: return 400
            }
        }
    }

    /// The picture on the title's own server, the way that kind of server
    /// gives it. Nil when the server is no longer saved, or is signed out and
    /// gives none without a sign-in: never another server's.
    static func serverImageURL(itemId: String, serverID: String?, imageType: String = "Primary", maxWidth: Int) -> URL? {
        let session = SessionManager.shared
        let client = session.screenClient(forServerID: serverID)
        guard let owner = serverID ?? session.activeServerId,
              let server = session.servers.first(where: { $0.id == owner }), client.kind == server.kind else { return nil }
        return client.syncImageURL(itemId: itemId, imageType: imageType, maxWidth: maxWidth, tag: nil, serverURL: server.url)
    }

    /// The poster saved with the download, in the record's own folder; nil when
    /// none was saved. An episode only ever gets the series poster: its own
    /// poster.jpg is the 16:9 still, which the 60 pt portrait tile would crop.
    static func localPosterURL(
        itemId: String,
        serverID: String?,
        isEpisode: Bool,
        root: URL = DownloadFileManager.downloadsRoot
    ) -> URL? {
        // The record's server exactly (nil is a legacy record's own folder),
        // so no active-server candidate.
        DownloadFileManager.existingFile(
            named: isEpisode ? ["series_poster.jpg"] : ["poster.jpg"],
            itemId: itemId,
            serverID: serverID,
            activeServerID: nil,
            root: root
        )
    }
}

/// The 60x90 poster (the series poster for episodes). The copy saved with
/// the download comes first: the Downloads screen is what people open
/// offline, where the server's image never loads.
struct DownloadPoster: View {
    let item: DownloadedItem

    var body: some View {
        if let local = DownloadArtwork.localPosterURL(
            itemId: item.itemId, serverID: item.serverID, isEpisode: item.itemType == .episode
        ), let image = OfflineArtwork.image(at: local) {
            image.resizable().scaledToFill()
                .frame(width: 60, height: 90)
                .clipShape(RoundedRectangle(cornerRadius: 6))
        } else if let url = DownloadArtwork.serverImageURL(
            itemId: item.seriesId ?? item.itemId, serverID: item.serverID, maxWidth: DownloadArtwork.Width.row.pixels
        ) {
            LazyImage(request: SashimiImagePipeline.request(url: url, serverID: item.serverID)) { state in
                if let image = state.image {
                    image.resizable().scaledToFill()
                } else {
                    placeholder
                }
            }
            .frame(width: 60, height: 90)
            .clipShape(RoundedRectangle(cornerRadius: 6))
        } else {
            placeholder
        }
    }

    private var placeholder: some View {
        RoundedRectangle(cornerRadius: 6)
            .fill(MobileColors.background)
            .frame(width: 60, height: 90)
            .overlay {
                Image(systemName: "film")
                    .font(MobileTypography.scaled(16))
                    .foregroundStyle(MobileColors.textTertiary)
            }
    }
}

/// The episode's own still, so a show's downloads are told apart at a
/// glance. The file saved with the download is preferred (it works
/// offline); the server copy covers downloads whose image never arrived.
struct DownloadEpisodeThumbnail: View {
    let item: DownloadedItem

    var body: some View {
        let url = OfflineImageHelper.thumbnailURL(for: item.itemId, serverID: item.serverID)
            ?? DownloadArtwork.serverImageURL(itemId: item.itemId, serverID: item.serverID, maxWidth: DownloadArtwork.Width.still.pixels)
        Group {
            if let url {
                LazyImage(request: SashimiImagePipeline.request(url: url, serverID: item.serverID)) { state in
                    if let image = state.image {
                        image.resizable().scaledToFill()
                    } else {
                        Rectangle().fill(MobileColors.background)
                    }
                }
            } else {
                Rectangle().fill(MobileColors.background)
            }
        }
        .frame(width: 112, height: 63)
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }
}

/// Progress along the artwork's bottom edge and the watched check in its
/// top-right corner — the same marks as the show pages' episode cards.
struct DownloadWatchMarks: ViewModifier {
    let state: DownloadWatchState
    var checkSize: CGFloat = 16

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                if state.progress > 0 {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Rectangle().fill(ServerAccent.activeProgressTrack)
                            Rectangle()
                                .fill(MobileColors.accent)
                                .frame(width: geo.size.width * CGFloat(state.progress))
                        }
                    }
                    .frame(height: 3)
                    .accessibilityLabel("\(Int(state.progress * 100))% watched")
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(alignment: .topTrailing) {
                if state.isPlayed {
                    Image(systemName: "checkmark.circle.fill")
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.black, Color(red: 0.29, green: 0.73, blue: 0.47))
                        .font(.system(size: checkSize))
                        .padding(4)
                        .accessibilityLabel("Watched")
                }
            }
    }
}

/// Edit mode's selection circle.
struct DownloadSelectionMark: View {
    let isSelected: Bool
    /// A show or season with only some of its episodes selected.
    var isPartial = false

    var body: some View {
        Image(systemName: isSelected ? "checkmark.circle.fill" : isPartial ? "minus.circle.fill" : "circle")
            .font(MobileTypography.scaled(22))
            .foregroundStyle(isSelected || isPartial ? MobileColors.accent : MobileColors.textTertiary)
            .accessibilityLabel(isSelected ? "Selected" : isPartial ? "Partly selected" : "Not selected")
    }
}

// MARK: - Completed rows

/// An episode under its show header (thumbnail) or a movie (poster).
struct CompletedDownloadRow: View {
    let item: DownloadedItem
    let isEpisode: Bool
    let watchState: DownloadWatchState
    /// Cached from the server; nil when unknown or ratings are hidden.
    var communityRating: Double?
    let isEditing: Bool
    let isSelected: Bool
    /// Its subtitles are on the server and come with the next Wi-Fi.
    var subtitlesWaitForWiFi = false
    /// Made by the pre-fix transcode URL (1 kbps video): offer to replace it.
    var needsRedownload = false
    var onRedownload: () -> Void = {}
    let onSelect: () -> Void
    let onPlay: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: MobileSpacing.xs) {
            HStack(spacing: MobileSpacing.md) {
                if isEditing {
                    DownloadSelectionMark(isSelected: isSelected)
                }

                if isEpisode {
                    DownloadEpisodeThumbnail(item: item)
                        .modifier(DownloadWatchMarks(state: watchState))
                        .accessibilityHidden(true)
                } else {
                    DownloadPoster(item: item)
                        .modifier(DownloadWatchMarks(state: watchState, checkSize: 14))
                        .accessibilityHidden(true)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(isEpisode ? episodeLabel : item.displayTitle)
                        .font(MobileTypography.scaled(15, weight: .medium))
                        .foregroundStyle(MobileColors.textPrimary)
                        .lineLimit(isEpisode ? 1 : 2)
                        // Says the whole row; the pieces around it are hidden.
                        .accessibilityLabel(spokenText)

                    if !isEpisode, item.seriesName != nil {
                        Text(item.name)
                            .font(MobileTypography.caption)
                            .foregroundStyle(MobileColors.textSecondary)
                            .lineLimit(1)
                            .accessibilityHidden(true)
                    }

                    DownloadMetadataLine(item: item, communityRating: communityRating)
                        .accessibilityHidden(true)

                    if needsRedownload, !isEditing {
                        LowQualityDownloadBadge(onRedownload: onRedownload)
                    }
                }

                Spacer(minLength: 0)

                // Downloads are for watching: play right here, from the local file,
                // instead of leaving to search for the title (iPad feedback).
                if !isEditing {
                    Button(action: onPlay) {
                        Image(systemName: "play.circle.fill")
                            .font(.system(size: 30))
                            .foregroundStyle(MobileColors.accent)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Play \(item.displayTitle)")
                }
            }

            if subtitlesWaitForWiFi {
                HStack(spacing: 6) {
                    Image(systemName: "wifi")
                        .accessibilityHidden(true)
                    Text("Subtitles waiting for Wi-Fi")
                }
                .font(MobileTypography.scaled(12))
                .foregroundStyle(MobileColors.textSecondary)
            }
        }
        .padding(.horizontal, MobileSpacing.md)
        .padding(.vertical, isEpisode ? 10 : MobileSpacing.md)
        .contentShape(Rectangle())
        .downloadSelectable(isEditing, isSelected: isSelected, label: spokenText, onSelect: onSelect)
    }

    private var spokenText: String {
        var parts = [isEpisode ? SpokenText.episode(item.asBaseItemDto) : item.displayTitle]
        if !isEpisode, item.seriesName != nil { parts.append(item.name) }
        if watchState.isPlayed {
            parts.append(String(localized: "watched"))
        } else if watchState.progress > 0 {
            parts.append(String(localized: "\(Int(watchState.progress * 100))% watched"))
        }
        parts.append(item.downloadQuality.shortLabel)
        if let length = item.runTimeTicks.flatMap(SpokenText.duration) { parts.append(length) }
        if let communityRating, communityRating > 0 { parts.append(SpokenText.tmdbRating(communityRating)) }
        parts.append(item.formattedSize)
        return parts.filter { !$0.isEmpty }.joined(separator: ", ")
    }

    private var episodeLabel: String {
        guard let season = item.seasonNumber, let episode = item.episodeNumber else { return item.name }
        return "S\(season):E\(episode) · \(item.name)"
    }
}

/// "Low quality file · Re-download": on downloads made before the transcode
/// fix, whose video was encoded at 1 kbps and cannot be watched.
struct LowQualityDownloadBadge: View {
    let onRedownload: () -> Void

    var body: some View {
        Button(action: onRedownload) {
            HStack(spacing: 4) {
                Image(systemName: "exclamationmark.triangle.fill")
                Text("Low quality file · Re-download")
            }
            .font(MobileTypography.scaled(12, weight: .semibold))
            .foregroundStyle(.orange)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color.orange.opacity(0.15), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Low quality file. Re-download")
    }
}

/// The show's poster and name, a way to fold its episodes away, a way to its page (the seasons and
/// episodes that aren't downloaded live there) and a way to clear the
/// episodes already watched.
struct DownloadShowHeader: View {
    let episode: DownloadedItem
    let episodeCount: Int
    let watchedCount: Int
    let watchedBytes: Int64
    let showsGoToShow: Bool
    let isEditing: Bool
    let selectedCount: Int
    let isFolded: Bool
    let onFold: () -> Void
    let onSelect: () -> Void
    let onGoToShow: () -> Void
    let onRemoveWatched: () -> Void

    var body: some View {
        HStack(spacing: MobileSpacing.md) {
            if isEditing {
                DownloadSelectionMark(isSelected: isAllSelected, isPartial: selectedCount > 0)
                    .accessibilityHidden(true)
            }

            DownloadPoster(item: episode)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                Text(episode.seriesName ?? episode.name)
                    .font(MobileTypography.scaled(17, weight: .semibold))
                    .foregroundStyle(MobileColors.textPrimary)
                    .lineLimit(1)
                    .accessibilityLabel(spokenText)
                    // While editing, this is what selects the show; the arrow beside it still folds.
                    .accessibilityAddTraits(isEditing ? (isAllSelected ? [.isHeader, .isButton, .isSelected] : [.isHeader, .isButton]) : .isHeader)
                    .accessibilityAction(.default) { if isEditing { onSelect() } else { onFold() } }
                Text(countText)
                    .font(MobileTypography.caption)
                    .foregroundStyle(MobileColors.textSecondary)
                    .accessibilityHidden(true)

                if !isEditing, let seriesId = episode.seriesId {
                    KeepNextEpisodesHeaderControl(serverID: episode.serverID, seriesId: seriesId)
                }

                if watchedCount > 0 && !isEditing {
                    Button(action: onRemoveWatched) {
                        HStack(spacing: 5) {
                            Image(systemName: "trash")
                            Text("Remove watched (\(ByteCountFormatter.string(fromByteCount: watchedBytes, countStyle: .file)))")
                        }
                        .font(MobileTypography.scaled(13, weight: .medium))
                        .foregroundStyle(MobileColors.error.opacity(0.9))
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 2)
                }
            }

            Spacer(minLength: 0)

            VStack(alignment: .trailing, spacing: 2) {
                DownloadFoldButton(name: episode.seriesName ?? episode.name, isFolded: isFolded, action: onFold)

                // The show page comes from the server; offline there is nothing to open.
                if showsGoToShow && !isEditing {
                    Button(action: onGoToShow) {
                        HStack(spacing: 4) {
                            Text("Go to show")
                            Image(systemName: "chevron.right")
                        }
                        .font(MobileTypography.scaled(14, weight: .medium))
                        .foregroundStyle(MobileColors.accent)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(MobileSpacing.md)
        .contentShape(Rectangle())
        .accessibilityElement(children: .contain)
    }

    private var isAllSelected: Bool { selectedCount == episodeCount }

    private var countText: String {
        if isEditing, selectedCount > 0 { return DownloadSelectionText.count(selectedCount, of: episodeCount) }
        return episodeCount == 1 ? String(localized: "1 episode") : String(localized: "\(episodeCount) episodes")
    }

    private var spokenText: String { "\(episode.seriesName ?? episode.name), \(countText)" }
}

private extension View {
    /// While editing, the whole row is one thing to choose (#943).
    @ViewBuilder
    func downloadSelectable(_ isEditing: Bool, isSelected: Bool, label: String, onSelect: @escaping () -> Void) -> some View {
        if isEditing {
            accessibilityElement(children: .ignore)
                .accessibilityLabel(label)
                .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
                .accessibilityAction(.default, onSelect)
        } else {
            accessibilityElement(children: .contain)
        }
    }
}

// MARK: - Failed rows (the active row is in ActiveDownloadRow.swift)

struct FailedDownloadRow: View {
    let item: DownloadedItem
    /// "Retrying in 5 min" while an automatic retry is scheduled.
    var retryNote: String?
    let onRetry: () -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack(spacing: MobileSpacing.md) {
            DownloadPoster(item: item)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                Text(item.displayTitle)
                    .font(MobileTypography.scaled(15, weight: .medium))
                    .foregroundStyle(MobileColors.textPrimary)
                    .lineLimit(1)

                Text(item.errorMessage ?? String(localized: "Download failed"))
                    .font(MobileTypography.scaled(12))
                    .foregroundStyle(MobileColors.error)
                    // The whole reason: it says what to do about it.
                    .fixedSize(horizontal: false, vertical: true)

                if let retryNote {
                    HStack(spacing: 4) {
                        Image(systemName: "clock.arrow.circlepath")
                            .accessibilityHidden(true)
                        Text(retryNote)
                    }
                    .font(MobileTypography.scaled(12))
                    .foregroundStyle(MobileColors.textSecondary)
                    .lineLimit(1)
                }
            }
            .accessibilityElement(children: .combine)

            Spacer()

            HStack(spacing: 12) {
                Button(action: onRetry) {
                    Image(systemName: "arrow.clockwise.circle.fill")
                        .font(MobileTypography.scaled(22))
                        .foregroundStyle(MobileColors.accent)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Retry \(item.displayTitle)")

                Button(action: onDelete) {
                    Image(systemName: "trash.circle.fill")
                        .font(MobileTypography.scaled(22))
                        .foregroundStyle(MobileColors.textTertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Delete \(item.displayTitle)")
            }
        }
        .padding(MobileSpacing.md)
    }
}

enum DownloadListSections {
    /// Whether a record belongs in Active: by its status alone. A live
    /// progress or preparing entry used to count too, and one still
    /// published for a just-finished download (the completion and the
    /// progress timer race) put the record in Active and Completed at once.
    static func isActive(status: DownloadStatus) -> Bool {
        switch status {
        case .completed, .failed: return false
        case .queued, .preparing, .downloading: return true
        }
    }
}
