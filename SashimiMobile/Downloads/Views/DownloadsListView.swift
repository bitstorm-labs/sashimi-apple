import SwiftUI
import SwiftData

// The list owns sections, selection, confirmations and the actions behind
// them; the rows themselves live in DownloadRows.swift.
// swiftlint:disable type_body_length
struct DownloadsListView: View {
    @Query(sort: \DownloadedItem.dateAdded, order: .reverse) private var downloads: [DownloadedItem]
    @ObservedObject private var downloadManager = DownloadManager.shared
    @ObservedObject private var networkMonitor = NetworkMonitor.shared
    @ObservedObject private var watchStore = DownloadWatchStateStore.shared
    @ObservedObject private var foldStore = DownloadFoldStore.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showingDeleteAll = false
    @State private var playingItem: BaseItemDto?
    @State private var playingServerID: String?
    @State private var showRoute: ShowRoute?
    @State private var isEditing = false
    @State private var selection: Set<String> = []
    @State private var pendingRemoval: RemovalRequest?
    /// Cached off the render path (see DownloadStorageSummary); refreshed
    /// when the completed downloads change.
    @State private var storage: DownloadStorageSummary?
    @State private var fixedRecordIDs: Set<String> = []
    @AppStorage(DownloadNetworkPolicy.allowCellularKey) private var downloadOverCellular = false
    @AppStorage("showReviewRatings") private var showReviewRatings = true

    /// Why downloads can't move right now, if they can't.
    private var waitReason: DownloadWaitReason? {
        DownloadNetworkPolicy.waitReason(
            allowCellular: downloadOverCellular,
            network: DownloadNetworkStatus(
                isConnected: networkMonitor.isConnected,
                isExpensive: networkMonitor.isExpensive,
                isConstrained: networkMonitor.isConstrained
            )
        )
    }

    private func signInTo(for item: DownloadedItem) -> String? {
        guard let serverID = item.serverID, downloadManager.serversToSignInTo.contains(serverID) else { return nil }
        return SessionManager.shared.servers.first { $0.id == serverID }?.name
    }

    /// Destination of a show header's "Go to show". A button plus
    /// navigationDestination rather than a NavigationLink: inside a List a
    /// link takes over the whole row (and adds a second chevron).
    private struct ShowRoute: Hashable, Identifiable {
        let item: BaseItemDto
        let serverID: String?
        var id: String { DownloadRecordKey.make(itemId: item.id, serverID: serverID) }
        static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
        func hash(into hasher: inout Hasher) { hasher.combine(id) }
    }

    /// A deletion that needs confirming: Remove watched, or Edit mode's Delete.
    private struct RemovalRequest: Identifiable {
        let id = UUID()
        let title: String
        let message: String
        let confirmLabel: String
        let items: [(itemId: String, serverID: String?)]
    }

    var body: some View {
        Group {
            if downloads.isEmpty {
                emptyState
            } else {
                downloadsList
            }
        }
        .safeAreaInset(edge: .top) { DownloadStoreNotice(recovery: downloadManager.storeRecovery) }
        .background(MobileColors.background)
        .navigationTitle("Downloads")
        .navigationDestination(item: $showRoute) { route in
            DownloadedTitlePage(item: route.item, serverID: route.serverID)
        }
        .fullScreenPlayer(item: $playingItem, serverID: playingServerID)
        .confirmationDialog("Delete All Downloads?", isPresented: $showingDeleteAll) {
            Button("Delete All", role: .destructive) {
                Task {
                    await downloadManager.deleteAllDownloads()
                    // Leaves no rows, so no selection to keep.
                    endEditing()
                }
            }
        } message: {
            Text("This will remove all downloaded files from your device. This cannot be undone.")
        }
        .confirmationDialog(
            pendingRemoval?.title ?? "",
            isPresented: Binding(
                get: { pendingRemoval != nil },
                set: { if !$0 { pendingRemoval = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingRemoval
        ) { request in
            Button(request.confirmLabel, role: .destructive) {
                delete(request.items)
            }
        } message: { request in
            Text(request.message)
        }
        .task(id: completedKey) {
            fixedRecordIDs = DownloadEncodingAudit.fixedRecordIDs()
            storage = await DownloadStorageSummary.load()
            await refreshWatchState()
        }
        .onReceive(NotificationCenter.default.publisher(for: .playbackDidStop)) { _ in
            Task { await refreshWatchState() }
        }
        .onChange(of: completedKey) { _, _ in
            // Rows that went away (deleted elsewhere) leave the selection.
            selection.formIntersection(Set(completedItems.map(\.recordID)))
            if completedItems.isEmpty { endEditing() }
        }
    }

    private var emptyState: some View {
        VStack(spacing: MobileSpacing.md) {
            Image(systemName: "arrow.down.circle")
                .font(.system(size: 48))
                .foregroundStyle(MobileColors.textTertiary)
            Text("No Downloads")
                .font(MobileTypography.headline)
                .foregroundStyle(MobileColors.textPrimary)
            Text("Downloaded movies and episodes will appear here for offline viewing.")
                .font(MobileTypography.body)
                .foregroundStyle(MobileColors.textSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 300)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Derived state

    private var completedItems: [DownloadedItem] {
        downloads.filter(\.isComplete)
    }

    private var completedKey: String {
        completedItems.map(\.recordID).joined(separator: ",")
    }

    private var watchStates: [String: DownloadWatchState] {
        var states: [String: DownloadWatchState] = [:]
        for item in completedItems {
            states[item.recordID] = DownloadWatchPolicy.resolve(
                server: watchStore.serverStates[item.recordID],
                runTimeTicks: item.runTimeTicks,
                localPositionTicks: item.lastPlaybackPositionTicks,
                localNeedsSync: downloadManager.hasUnsentPosition(item),
                isWatchedUnsent: downloadManager.isWatchedUnsent(item)
            )
        }
        return states
    }

    private func watchedItems(in items: [DownloadedItem], states: [String: DownloadWatchState]) -> [DownloadedItem] {
        let targets = Set(DownloadWatchPolicy.watchedTargets(items.map(\.watchCandidate), states: states).map(\.recordID))
        return items.filter { targets.contains($0.recordID) }
    }

    private static func bytesText(_ items: [DownloadedItem]) -> String {
        ByteCountFormatter.string(
            fromByteCount: DownloadWatchPolicy.totalBytes(items.map(\.watchCandidate)),
            countStyle: .file
        )
    }

    // MARK: - List

    private var downloadsList: some View {
        let states = watchStates
        let completed = completedItems
        let active = downloads.filter { DownloadListSections.isActive(status: $0.status) }.sorted { $0.dateAdded < $1.dateAdded }
        let failed = downloads.filter { $0.status == .failed }
        let lowQuality = completed.filter { downloadManager.needsRedownload($0, fixedRecordIDs: fixedRecordIDs) }

        return List {
            Section {
                storageSection(allWatched: watchedItems(in: completed, states: states))
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }

            if !lowQuality.isEmpty, !isEditing {
                Section {
                    LowQualityDownloadsBanner(count: lowQuality.count) {
                        let targets = lowQuality.map { (itemId: $0.itemId, serverID: $0.serverID) }
                        Task { await downloadManager.redownload(targets) }
                    }
                    .cardRow()
                }
            }

            if !active.isEmpty {
                Section {
                    ForEach(active, id: \.recordID) { item in
                        ActiveDownloadRow(
                            item: item,
                            isPreparing: downloadManager.preparingItems.contains(item.recordID),
                            detail: downloadManager.progressDetails[item.recordID],
                            waitReason: waitReason,
                            signInTo: signInTo(for: item),
                            onCancel: {
                                Task { await downloadManager.deleteDownload(itemId: item.itemId, serverID: item.serverID) }
                            }
                        )
                        .cardRow()
                    }
                } header: {
                    sectionHeader(String(localized: "downloads heading active", defaultValue: "Active"))
                }
            }

            if !completed.isEmpty {
                Section {
                    ForEach(DownloadGroup.groups(completed)) { group in
                        completedGroupRows(group, states: states, lowQualityIDs: Set(lowQuality.map(\.recordID)))
                    }
                } header: {
                    sectionHeader(String(localized: "downloads heading completed", defaultValue: "Completed")) {
                        Button(isEditing ? LocalizedStringKey("Done") : LocalizedStringKey("Edit")) {
                            withAnimation {
                                if isEditing {
                                    endEditing()
                                } else {
                                    isEditing = true
                                }
                            }
                        }
                        .font(MobileTypography.scaled(15, weight: .semibold))
                        .foregroundStyle(MobileColors.accent)
                    }
                }
            }

            if !failed.isEmpty {
                Section {
                    ForEach(failed, id: \.recordID) { item in
                        // Ticks so the countdown stays current while the list is open.
                        TimelineView(.periodic(from: .now, by: 15)) { context in
                            FailedDownloadRow(
                                item: item,
                                retryNote: downloadManager.retryLabel(
                                    for: item,
                                    now: context.date,
                                    waitReason: waitReason
                                ),
                                onRetry: {
                                    Task { await downloadManager.retryDownload(itemId: item.itemId, serverID: item.serverID) }
                                },
                                onDelete: {
                                    Task { await downloadManager.deleteDownload(itemId: item.itemId, serverID: item.serverID) }
                                }
                            )
                        }
                        .cardRow()
                    }
                } header: {
                    sectionHeader(String(localized: "downloads heading failed", defaultValue: "Failed")) {
                        Button("Retry All") {
                            Task { await downloadManager.restartAllFailed() }
                        }
                        .font(MobileTypography.scaled(14, weight: .medium))
                        .foregroundStyle(MobileColors.accent)
                    }
                }
            }

            if !isEditing {
                Section {
                    Button(role: .destructive) {
                        showingDeleteAll = true
                    } label: {
                        Text("Delete All Downloads")
                            .font(MobileTypography.body)
                            .foregroundStyle(MobileColors.error)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                    }
                    .buttonStyle(.plain)
                    .cardRow()
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, 0)
        .listSectionSpacing(MobileSpacing.md)
        .frame(maxWidth: 700)
        .frame(maxWidth: .infinity)
        .safeAreaInset(edge: .bottom) {
            if isEditing {
                let selected = completed.filter { selection.contains($0.recordID) }
                DownloadEditBar(
                    selectedCount: selected.count,
                    selectedSize: Self.bytesText(selected),
                    allSelected: !completed.isEmpty && selected.count == completed.count,
                    onSelectAll: { selection = $0 ? Set(completed.map(\.recordID)) : [] },
                    onDelete: {
                        requestRemoval(of: selected, title: String(localized: "Delete selected downloads?"), what: .download)
                    }
                )
            }
        }
    }

    private func sectionHeader(_ title: String) -> some View {
        sectionHeader(title) { EmptyView() }
    }

    private func sectionHeader<Trailing: View>(_ title: String, @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack {
            Text(title)
                .font(MobileTypography.headline)
                .foregroundStyle(MobileColors.textPrimary)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            trailing()
        }
        .textCase(nil)
        .padding(.bottom, 4)
    }

    // MARK: - Storage

    private func storageSection(allWatched: [DownloadedItem]) -> some View {
        let completedCount = completedItems.count
        let totalSize = storage?.usedText ?? ""

        return HStack(alignment: .center) {
            if !allWatched.isEmpty && !isEditing {
                Button {
                    requestRemoval(
                        of: allWatched,
                        title: String(localized: "Remove all watched downloads?"),
                        what: .watchedDownload
                    )
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "trash")
                        Text("Remove all watched (\(Self.bytesText(allWatched)))")
                    }
                    .font(MobileTypography.scaled(14, weight: .medium))
                    .foregroundStyle(MobileColors.error.opacity(0.9))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(MobileColors.cardBackground, in: Capsule())
                }
                .buttonStyle(.plain)
            }

            Spacer(minLength: MobileSpacing.sm)

            VStack(alignment: .trailing, spacing: 2) {
                Text("\(storage?.availableText ?? "…") available")
                    .font(MobileTypography.scaled(14, weight: .medium))
                    .foregroundStyle(MobileColors.textPrimary)
                if completedCount > 0, storage != nil {
                    (completedCount == 1 ? Text("1 item · \(totalSize)") : Text("\(completedCount) items · \(totalSize)"))
                        .font(MobileTypography.scaled(12))
                        .foregroundStyle(MobileColors.textTertiary)
                }
            }

            Image(systemName: "internaldrive")
                .font(.system(size: 18))
                .foregroundStyle(MobileColors.textTertiary)
                .accessibilityHidden(true)
        }
        .padding(.vertical, MobileSpacing.xs)
    }

    // MARK: - Completed

    @ViewBuilder
    private func completedGroupRows(
        _ group: DownloadGroup,
        states: [String: DownloadWatchState],
        lowQualityIDs: Set<String>
    ) -> some View {
        if group.isShow, let first = group.items.first {
            let watched = watchedItems(in: group.items, states: states)
            DownloadShowHeader(
                episode: first,
                episodeCount: group.items.count,
                watchedCount: watched.count,
                watchedBytes: DownloadWatchPolicy.totalBytes(watched.map(\.watchCandidate)),
                showsGoToShow: networkMonitor.isConnected,
                isEditing: isEditing,
                selectedCount: selectedCount(in: group.items),
                isFolded: foldStore.isFolded(group),
                onFold: { fold { foldStore.toggle(group) } },
                onSelect: { toggleAll(group.items) },
                onGoToShow: { showRoute = ShowRoute(item: first.asSeriesDto, serverID: first.serverID) },
                onRemoveWatched: {
                    requestRemoval(
                        of: watched,
                        title: String(localized: "Remove watched episodes of \(first.seriesName ?? first.name)?"),
                        what: .watchedEpisode
                    )
                }
            )
            .onTapGesture {
                if isEditing { toggleAll(group.items) } else { fold { foldStore.toggle(group) } }
            }
            .cardRow()

            if !foldStore.isFolded(group) {
                let seasons = group.seasons
                ForEach(seasons) { season in
                    // One season needs no row of its own: the show's folds it.
                    if seasons.count > 1 {
                        seasonRow(season, in: group, states: states)
                    }
                    if seasons.count == 1 || !foldStore.isFolded(season, in: group) {
                        ForEach(season.items, id: \.recordID) { item in
                            completedRow(item, isEpisode: true, states: states, needsRedownload: lowQualityIDs.contains(item.recordID))
                        }
                    }
                }
            }
        } else if let movie = group.items.first {
            completedRow(movie, isEpisode: false, states: states, needsRedownload: lowQualityIDs.contains(movie.recordID))
        }
    }

    private func seasonRow(_ season: DownloadSeason, in group: DownloadGroup, states: [String: DownloadWatchState]) -> some View {
        DownloadSeasonRow(
            season: season,
            watchedCount: watchedItems(in: season.items, states: states).count,
            selectedCount: selectedCount(in: season.items),
            isFolded: foldStore.isFolded(season, in: group),
            isEditing: isEditing,
            onFold: { fold { foldStore.toggle(season, in: group) } },
            onSelect: { toggleAll(season.items) }
        )
        .cardRow()
    }

    private func fold(_ change: () -> Void) {
        withAnimation(reduceMotion ? nil : .default, change)
    }

    private func completedRow(
        _ item: DownloadedItem,
        isEpisode: Bool,
        states: [String: DownloadWatchState],
        needsRedownload: Bool
    ) -> some View {
        CompletedDownloadRow(
            item: item,
            isEpisode: isEpisode,
            watchState: states[item.recordID] ?? .unwatched,
            communityRating: showReviewRatings ? watchStore.serverStates[item.recordID]?.communityRating : nil,
            isEditing: isEditing,
            isSelected: selection.contains(item.recordID),
            subtitlesWaitForWiFi: downloadManager.subtitlesWaitingForWiFi.contains(item.recordID),
            needsRedownload: needsRedownload,
            onRedownload: {
                let target = (itemId: item.itemId, serverID: item.serverID)
                Task { await downloadManager.redownload([target]) }
            },
            onSelect: { toggle(item.recordID) },
            onPlay: { play(item) }
        )
        // The whole row plays; the play button keeps its own tap.
        .onTapGesture {
            if isEditing {
                toggle(item.recordID)
            } else {
                play(item)
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            if !isEditing {
                Button(role: .destructive) {
                    let target = (itemId: item.itemId, serverID: item.serverID)
                    Task { await downloadManager.deleteDownload(itemId: target.itemId, serverID: target.serverID) }
                } label: {
                    Label("Delete", systemImage: "trash")
                }
            }
        }
        .cardRow()
    }

    // MARK: - Edit mode

    private func toggle(_ recordID: String) {
        if selection.contains(recordID) {
            selection.remove(recordID)
        } else {
            selection.insert(recordID)
        }
    }

    private func selectedCount(in items: [DownloadedItem]) -> Int {
        items.count { selection.contains($0.recordID) }
    }

    private func toggleAll(_ items: [DownloadedItem]) {
        let ids = Set(items.map(\.recordID))
        if ids.isSubset(of: selection) {
            selection.subtract(ids)
        } else {
            selection.formUnion(ids)
        }
    }

    private func endEditing() {
        isEditing = false
        selection = []
    }

    // MARK: - Actions

    private func requestRemoval(of items: [DownloadedItem], title: String, what: DownloadRemovalNoun) {
        guard !items.isEmpty else { return }
        let text = what.text(count: items.count, size: Self.bytesText(items))
        pendingRemoval = RemovalRequest(
            title: title,
            message: text.message,
            confirmLabel: text.confirm,
            items: items.map { (itemId: $0.itemId, serverID: $0.serverID) }
        )
    }

    private func delete(_ items: [(itemId: String, serverID: String?)]) {
        pendingRemoval = nil
        Task {
            await downloadManager.deleteDownloads(items)
            endEditing()
        }
    }

    private func play(_ item: DownloadedItem) {
        DetailAmbience.stopForPlayback()
        playingServerID = item.serverID
        playingItem = item.asBaseItemDto
    }

    private func refreshWatchState() async {
        guard networkMonitor.isConnected else { return }
        await watchStore.refresh(completedItems.map {
            DownloadWatchStateStore.ItemRef(recordID: $0.recordID, itemID: $0.itemId, serverID: $0.serverID)
        })
    }
}

private extension View {
    /// A row on the dark card background, edge to edge, without the system
    /// separators (the cards read as one surface, as before the List).
    func cardRow() -> some View {
        listRowInsets(EdgeInsets())
            .listRowBackground(MobileColors.cardBackground)
            .listRowSeparator(.hidden)
    }
}
