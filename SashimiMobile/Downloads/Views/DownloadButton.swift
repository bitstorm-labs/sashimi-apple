import SwiftUI
import SwiftData

struct DownloadButton: View {
    let item: BaseItemDto
    var serverID: String?
    let quality: Binding<DownloadQuality>?
    var showQualityPicker: Bool = true
    /// An episode's button opens the episode download menu (#744) instead of
    /// acting straight away: the single-episode action, then "This and the
    /// Next…", the unwatched scopes and Keep Next. Offline it stays the plain
    /// single-episode button, since the bulk entries fetch the series.
    var offersBulkOptions: Bool = false

    @StateObject private var bulkFlow = BulkDownloadFlow()
    @State private var downloadState: DownloadButtonState = .notDownloaded
    /// The record's saved fraction, used until the manager publishes a live one.
    @State private var savedProgress: Double = 0
    @State private var showingQualitySheet = false
    @State private var showingDeleteConfirmation = false
    /// The server's answer about Original, kept so re-taps and the queue don't
    /// ask again.
    @State private var originalCheck: OriginalDownloadCheck?
    /// Subtitles inside a Plex server's video, asked about after the quality.
    @State private var subtitleChoices: [DownloadSubtitleChoice] = []
    @State private var qualityAwaitingSubtitle: DownloadQuality?
    @State private var showingSubtitleSheet = false
    @State private var determiningOptions = false
    @ObservedObject private var downloadManager = DownloadManager.shared
    @Environment(\.horizontalSizeClass) private var sizeClass

    private enum DownloadButtonState {
        case notDownloaded
        case queued
        case preparing
        case downloading
        case completed
        case failed
    }

    /// The kept answer, unless it is for the title this button showed before.
    private var currentOriginalCheck: OriginalDownloadCheck? {
        originalCheck?.itemID == item.id ? originalCheck : nil
    }

    /// The key DownloadManager tracks this download's progress under. A
    /// page opened without a server id (Home, Library, Search, Watchlist)
    /// shows the active server's item, and the manager keys that download by
    /// the active server's id: "legacy:<id>" here never matched, so those
    /// pages showed no progress or preparing state.
    private var downloadRecordID: String {
        DownloadRecordKey.progressKey(
            record: downloadManager.downloadStatus(for: item.id, serverID: serverID),
            itemId: item.id, serverID: serverID, activeServerID: SessionManager.shared.activeServerId
        )
    }

    /// The server the download belongs to. Cancel and delete need it too: an
    /// unscoped delete removed the legacy folder, not the active server's,
    /// and left the downloaded file behind with no record.
    private var resolvedServerID: String? {
        serverID ?? SessionManager.shared.activeServerId
    }

    private var showsBulkMenu: Bool {
        offersBulkOptions && item.type == .episode && item.seriesId != nil && NetworkMonitor.shared.isOnline
    }

    var body: some View {
        control
        .buttonStyle(.bordered)
        .tint(.white)
        .onAppear { refreshState() }
        .onChange(of: downloadManager.stateVersion) { _, _ in refreshState() }
        // First bytes arriving ends "preparing" without a state bump.
        .onChange(of: downloadManager.preparingItems) { _, _ in refreshState() }
        .accessibilityLabel(accessibilityText)
        // DownloadButton is recycled in ForEach/LazyVStack; `item` is a `let`,
        // so SwiftUI won't reset @State when a reused view gets a new item.
        // Clear cached Original availability so we don't show a stale result.
        .onChange(of: item.id) { _, _ in
            originalCheck = nil
            subtitleChoices = []
            qualityAwaitingSubtitle = nil
            determiningOptions = false
            // And the download state, or the new item shows the old one's.
            refreshState()
        }
        .confirmationDialog("Download Quality", isPresented: $showingQualitySheet) {
            qualityOptions
        } message: {
            if currentOriginalCheck?.isAllowed == false {
                Text("Original isn't available — this file's format can't play offline on this device.")
            }
        }
        .confirmationDialog("Include Subtitles?", isPresented: $showingSubtitleSheet, titleVisibility: .visible) {
            subtitleOptions
        } message: {
            Text("A download can include one of the subtitles inside this video. Plex remembers your choice.")
        }
        .bulkDownloadDialogs(bulkFlow)
        .onAppear { bulkFlow.serverID = serverID }
        .confirmationDialog("Remove Download?", isPresented: $showingDeleteConfirmation) {
            Button("Remove Download", role: .destructive) {
                Task { await downloadManager.deleteDownload(itemId: item.id, serverID: resolvedServerID) }
            }
        } message: {
            Text("This will remove the downloaded file from your device.")
        }
    }

    @ViewBuilder
    private var control: some View {
        if showsBulkMenu {
            Menu {
                Section(EpisodeDownloadPlanner.menuTitle(item)) {
                    singleEpisodeAction
                    EpisodeBulkDownloadItems(episode: item, flow: bulkFlow)
                }
            } label: {
                label
            }
            .disabled(bulkFlow.isLoading)
        } else {
            Button {
                handleTap()
            } label: {
                label
            }
        }
    }

    /// The menu's first entry: what the plain button's tap does, by state.
    @ViewBuilder
    private var singleEpisodeAction: some View {
        switch downloadState {
        case .notDownloaded:
            Button {
                // Let the menu finish closing before the quality dialog.
                Task {
                    try? await Task.sleep(for: .milliseconds(300))
                    handleTap()
                }
            } label: {
                Label("This Episode", systemImage: "arrow.down.circle")
            }
        case .queued, .preparing, .downloading:
            Button(role: .destructive) {
                handleTap()
            } label: {
                Label("Cancel Download", systemImage: "xmark.circle")
            }
        case .completed:
            Button(role: .destructive) {
                Task {
                    try? await Task.sleep(for: .milliseconds(300))
                    handleTap()
                }
            } label: {
                Label("Remove Download", systemImage: "trash")
            }
        case .failed:
            Button {
                handleTap()
            } label: {
                Label("Retry Download", systemImage: "arrow.clockwise")
            }
        }
    }

    @ViewBuilder
    private var label: some View {
        switch downloadState {
        case .notDownloaded:
            if determiningOptions {
                ProgressView()
                    .scaleEffect(0.7)
            } else if sizeClass == .compact {
                Image(systemName: "arrow.down.circle")
                    .font(MobileTypography.scaled(20))
            } else {
                Label("Download", systemImage: "arrow.down.circle")
                    .font(MobileTypography.scaled(14, weight: .semibold))
            }

        case .queued:
            Image(systemName: "clock")
                .font(MobileTypography.scaled(20))
                .foregroundStyle(MobileColors.textSecondary)

        case .preparing:
            ProgressView()
                .scaleEffect(0.7)

        case .downloading:
            // Read live: the manager republishes progress on a timer, and an
            // estimated-size download has a fraction too.
            if let progress = liveProgress {
                DownloadProgressRing(fraction: progress)
            } else {
                ProgressView()
                    .scaleEffect(0.7)
            }

        case .completed:
            Image(systemName: "checkmark.circle.fill")
                .font(MobileTypography.scaled(20))
                .foregroundStyle(MobileColors.success)

        case .failed:
            Label("Retry", systemImage: "exclamationmark.triangle")
                .font(MobileTypography.scaled(14, weight: .semibold))
                .foregroundStyle(MobileColors.error)
        }
    }

    /// 0...0.99, or nil when the size is neither known nor estimable.
    private var liveProgress: Double? {
        let progress = downloadManager.activeDownloads[downloadRecordID] ?? savedProgress
        return progress >= 0 ? progress : nil
    }

    private var accessibilityText: String {
        switch downloadState {
        case .notDownloaded: return String(localized: "Download")
        case .queued: return String(localized: "Download queued. Cancel")
        case .preparing: return String(localized: "Preparing download. Cancel")
        case .downloading:
            guard let detail = downloadManager.progressDetails[downloadRecordID] else {
                return String(localized: "Downloading. Cancel")
            }
            return String(localized: "Downloading, \(DownloadProgressText.accessibilityLabel(for: detail)). Cancel")
        case .completed: return String(localized: "Downloaded. Remove download")
        case .failed: return String(localized: "Download failed. Retry")
        }
    }

    // Drops .original unless the source is confirmed device-compatible.
    private var availableQualities: [DownloadQuality] {
        DownloadQuality.allCases.filter { $0 != .original || currentOriginalCheck?.isAllowed == true }
    }

    @ViewBuilder
    private var qualityOptions: some View {
        ForEach(availableQualities) { option in
            Button("\(option.displayName) — \(option.subtitle)") {
                guard !subtitleChoices.isEmpty else { return enqueue(option) }
                qualityAwaitingSubtitle = option
                Task {
                    // Let this dialog finish closing before the next.
                    try? await Task.sleep(for: .milliseconds(300))
                    showingSubtitleSheet = qualityAwaitingSubtitle != nil
                }
            }
        }
        Button("Cancel", role: .cancel) {}
    }

    @ViewBuilder
    private var subtitleOptions: some View {
        if let quality = qualityAwaitingSubtitle {
            ForEach(subtitleChoices) { subtitle in
                Button(subtitle.title) {
                    let itemID = item.id
                    Task {
                        await downloadManager.choose(subtitle, itemID: itemID, serverID: serverID)
                        enqueue(quality)
                    }
                }
            }
            Button("No Subtitles") { enqueue(quality) }
        }
        Button("Cancel", role: .cancel) {}
    }

    private func enqueue(_ quality: DownloadQuality) {
        downloadManager.enqueueDownload(item: item, quality: quality, serverID: serverID, originalCheck: currentOriginalCheck)
    }

    private func handleTap() {
        switch downloadState {
        case .notDownloaded:
            if showQualityPicker {
                presentQualitySheet()
            } else if let quality {
                enqueueBoundQuality(quality.wrappedValue)
            } else {
                presentQualitySheet()
            }

        case .queued, .preparing, .downloading:
            // A deliberate removal, like Delete (Keep Next won't bring it back).
            Task { await downloadManager.deleteDownload(itemId: item.id, serverID: resolvedServerID) }

        case .completed:
            showingDeleteConfirmation = true

        case .failed:
            Task { await downloadManager.retryDownload(itemId: item.id, serverID: resolvedServerID) }
        }
    }

    /// Determines Original compatibility (if not already cached), then shows
    /// the quality sheet. While the playback-info fetch is in flight a loading
    /// affordance is shown in the button label.
    private func presentQualitySheet() {
        if currentOriginalCheck != nil {
            showingQualitySheet = true
            return
        }
        Task {
            await determineOriginalAllowed()
            showingQualitySheet = true
        }
    }

    /// Enqueues a pre-bound quality. If the bound quality is .original but the
    /// source isn't device-compatible, downgrade to .high rather than silently
    /// downloading an unplayable original.
    private func enqueueBoundQuality(_ requested: DownloadQuality) {
        guard !determiningOptions else { return }
        guard requested == .original else {
            downloadManager.enqueueDownload(item: item, quality: requested, serverID: serverID)
            return
        }
        Task {
            await determineOriginalAllowed()
            let resolved: DownloadQuality = currentOriginalCheck?.isAllowed == true ? .original : .high
            downloadManager.enqueueDownload(
                item: item, quality: resolved, serverID: serverID, originalCheck: currentOriginalCheck
            )
        }
    }

    /// Asks the server once per title and keeps the answer. Fails closed: with
    /// no answer, Original isn't offered.
    @MainActor
    private func determineOriginalAllowed() async {
        guard currentOriginalCheck == nil else { return }
        determiningOptions = true
        defer { determiningOptions = false }
        let itemID = item.id
        let answer = try? await downloadManager.checkOriginal(itemID: itemID, itemType: item.type, serverID: serverID)
        let choices = await downloadManager.subtitlesToChoose(itemID: itemID, serverID: serverID)
        guard itemID == item.id else { return }
        subtitleChoices = choices
        originalCheck = answer ?? OriginalDownloadCheck(unansweredFor: item.id)
    }

    private func refreshState() {
        guard let record = downloadManager.downloadStatus(for: item.id, serverID: serverID) else {
            downloadState = .notDownloaded
            savedProgress = 0
            return
        }

        switch record.status {
        case .queued:
            downloadState = .queued
        case .preparing, .downloading:
            if downloadManager.preparingItems.contains(downloadRecordID) {
                downloadState = .preparing
            } else {
                downloadState = .downloading
                savedProgress = record.progress
            }
        case .completed:
            downloadState = .completed
        case .failed:
            downloadState = .failed
        }
    }
}

/// Determinate ring for a download in flight, with the stop square the tap
/// performs (cancel) in the middle.
struct DownloadProgressRing: View {
    let fraction: Double
    var diameter: CGFloat = 22
    var lineWidth: CGFloat = 2.5

    var body: some View {
        ZStack {
            Circle()
                .stroke(Color.white.opacity(0.25), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: min(max(fraction, 0.02), 1))
                .stroke(MobileColors.accent, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.linear(duration: 0.5), value: fraction)
            RoundedRectangle(cornerRadius: 1.5)
                .fill(Color.white)
                .frame(width: diameter * 0.32, height: diameter * 0.32)
        }
        .frame(width: diameter, height: diameter)
    }
}
