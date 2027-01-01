import NukeUI
import SwiftUI

/// The Watchlist on iPhone, iPad and Mac: the selected title's Spotlight
/// (backdrop, details, and Play, or Request / Sign in to Requests for a title
/// the server doesn't have), "Use Plex too?" (or the Plex sync line), then
/// every title, with those the server doesn't have dimmed and tagged "Not on
/// server" or "Requested". A tap shows a title in the Spotlight; a tap on the
/// title it shows, or Details, opens it. All | Available, over the titles,
/// leaves out what the server doesn't have.
struct MobileWatchlistView: View {
    @StateObject private var model = WatchlistPageViewModel()
    @StateObject private var connect = PlexConnectModel()
    @Environment(\.dismiss) private var dismiss
    @State private var connectTask: Task<Void, Never>?
    @State private var removing = false
    @State private var removal: WatchlistTile?
    @State private var confirmDisconnect = false
    @ListMessage private var message: String?
    @State private var playing: BaseItemDto?
    @State private var adding = false
    /// Taps that selected a title, so the page scrolls back up to it.
    @State private var selectionCount = 0
    @State private var opened: WatchlistOpenedTitle?

    private let columns = [GridItem(.adaptive(minimum: PhoneSizing.posterWidth, maximum: MobileSizing.posterWidth),
                                    spacing: MobileSpacing.sm, alignment: .top)]

    var body: some View {
        MobileListSpotlightPage(
            eyebrow: model.eyebrow,
            spotlight: model.spotlightTile.map(model.spotlight(for:)),
            selectionCount: selectionCount,
            actions: { actions },
            notice: { plexAndRemoval },
            content: { content }
        )
        .navigationDestination(item: $opened) { opened in
            switch opened {
            case .library(let item): AdaptiveDetailView(item: item, libraryName: item.libraryName)
            case .title(let seed): MobileWatchlistTitleView(seed: seed)
            case .request(let target): MobileSeerrDetailView(target: target)
            }
        }
        .onChange(of: opened) { old, new in
            if old != nil && new == nil { reload() }
        }
        .fullScreenPlayer(item: $playing)
        .task(id: model.spotlightTile?.id) {
            if let tile = model.spotlightTile { await model.spotlightShown(tile) }
        }
        .navigationTitle(WatchlistText.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if model.canAdd {
                ToolbarItem(placement: .primaryAction) {
                    Button { adding = true } label: { Label(WatchlistV2Text.add, systemImage: "plus") }
                }
            }
            ToolbarItem(placement: .primaryAction) { menu }
        }
        .sheet(isPresented: $adding, onDismiss: reload, content: { NavigationStack { MobileWatchlistSearchView() } })
        .listMessage($message)
        .task {
            await model.load()
            await connect.resumePendingIfAny()
        }
        .refreshable { await model.load() }
        // Connect Plex is not cancelled here: presenting Plex's sign-in page can
        // make this view "disappear", and the flow ends itself when that page
        // closes (one last PIN check, capped, then the grace), as in Settings.
        .onDisappear { model.cancelLookups() }
        .onChange(of: model.isGone) { _, gone in
            if gone { dismiss() }
        }
        .onChange(of: model.shownTiles.isEmpty) { _, empty in
            if empty { removing = false }
        }
        .plexConnectFeedback(connect, message: $message.text)
        .disconnectPlexConfirmation(isPresented: $confirmDisconnect) {
            Task { if !(await model.disconnect()) { message = WatchlistText.couldntDisconnect } }
        }
        .confirmationDialog(removal?.entry.title ?? "", isPresented: removalShown, titleVisibility: .visible) {
            if let tile = removal {
                Button(WatchlistText.remove, role: .destructive) { remove(tile) }
            }
        }
    }

    // MARK: Header

    @ViewBuilder
    private var actions: some View {
        if let tile = model.spotlightTile {
            MobileListSpotlightAction(action: model.spotlight(for: tile).action) { playing = $0 }
            MobileListSpotlightDetailsButton { open(tile) }
        }
    }

    @ViewBuilder
    private var plexAndRemoval: some View {
        VStack(alignment: .leading, spacing: MobileSpacing.sm) {
            if let progress = connect.progressText {
                HStack {
                    ProgressView()
                    Text(progress)
                        .font(MobileTypography.bodySmall)
                        .foregroundStyle(MobileColors.textSecondary)
                    Spacer()
                    Button("Cancel") { cancelConnect() }
                }
            } else {
                plexHeader
            }
            if removing {
                HStack {
                    Text(WatchlistText.tapToRemove)
                        .font(MobileTypography.bodySmall)
                        .foregroundStyle(MobileColors.accentSecondary)
                    Spacer()
                    Button("Done") { removing = false }
                }
            }
        }
    }

    @ViewBuilder
    private var plexHeader: some View {
        switch model.header {
        case .connectCard:
            VStack(alignment: .leading, spacing: MobileSpacing.xs) {
                Text(WatchlistText.cardTitle)
                    .font(MobileTypography.title)
                    .foregroundStyle(MobileColors.textPrimary)
                Text(WatchlistText.cardBody)
                    .font(MobileTypography.bodySmall)
                    .foregroundStyle(MobileColors.textSecondary)
                HStack(spacing: MobileSpacing.sm) {
                    Button(WatchlistText.connect) { startConnect() }
                        .buttonStyle(.borderedProminent)
                        .tint(MobileColors.accent)
                    Button(WatchlistText.notNow) { Task { await model.dismissCard() } }
                        .buttonStyle(.plain)
                        .foregroundStyle(MobileColors.textSecondary)
                }
                .font(MobileTypography.scaled(15, weight: .semibold))
                .padding(.top, MobileSpacing.xxs)
            }
            .padding(MobileSpacing.sm)
            .frame(maxWidth: 560, alignment: .leading)
            .background(MobileColors.plexCardBackground, in: RoundedRectangle(cornerRadius: MobileCornerRadius.large))
        case .synced:
            Label(WatchlistText.synced, systemImage: "checkmark")
                .font(MobileTypography.bodySmall.weight(.semibold))
                .foregroundStyle(MobileColors.syncedText)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .frame(maxWidth: 560, alignment: .leading)
                .background(MobileColors.syncedBackground, in: RoundedRectangle(cornerRadius: MobileCornerRadius.medium))
        case .needsReconnect:
            HStack(spacing: MobileSpacing.sm) {
                Label(WatchlistText.stoppedSyncing, systemImage: "exclamationmark.triangle.fill")
                    .font(MobileTypography.bodySmall.weight(.semibold))
                    .foregroundStyle(MobileColors.warning)
                Button(WatchlistText.reconnect) { startConnect() }
                    .buttonStyle(.bordered)
                    .font(MobileTypography.scaled(14, weight: .semibold))
            }
        case .none:
            EmptyView()
        }
    }

    private var menu: some View {
        Menu {
            ForEach(model.menuItems, id: \.self) { item in
                switch item {
                case .connectPlex:
                    Button { startConnect() } label: { Label(WatchlistText.connect, systemImage: "link") }
                case .reconnectPlex:
                    Button { startConnect() } label: { Label(WatchlistText.reconnect, systemImage: "arrow.clockwise") }
                case .disconnectPlex:
                    Button(role: .destructive) { confirmDisconnect = true } label: {
                        Label(WatchlistText.disconnect, systemImage: "xmark.circle")
                    }
                case .removeTitles:
                    Button { removing = true } label: { Label(WatchlistText.removeATitle, systemImage: "minus.circle") }
                }
            }
        } label: {
            Label("More", systemImage: "ellipsis.circle")
        }
    }

    // MARK: Titles

    @ViewBuilder
    private var content: some View {
        if model.isLoading {
            LoadingWheel().frame(maxWidth: .infinity, minHeight: 200)
        } else if model.tiles.isEmpty {
            Text(model.failed ? WatchlistText.couldntLoad : WatchlistText.empty)
                .font(MobileTypography.body)
                .foregroundStyle(MobileColors.textTertiary)
        } else {
            VStack(alignment: .leading, spacing: MobileSpacing.md) {
                if model.offersFilter { filterPicker }
                if model.isNothingAvailable {
                    Text(WatchlistText.nothingAvailable)
                        .font(MobileTypography.body)
                        .foregroundStyle(MobileColors.textTertiary)
                } else {
                    grid
                }
            }
        }
    }

    private var filterPicker: some View {
        Picker("Filter", selection: Binding(get: { model.filter }, set: { model.show($0) })) {
            ForEach(WatchlistFilter.allCases) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(maxWidth: 320)
    }

    private var grid: some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: MobileSpacing.md) {
            ForEach(model.shownTiles) { tile in
                tileLink(tile)
                    .opacity(model.isRemoving(tile) ? 0.4 : 1)
                    .disabled(model.isRemoving(tile))
                    .onAppear { model.tileAppeared(tile) }
            }
        }
    }

    @ViewBuilder
    private func tileLink(_ tile: WatchlistTile) -> some View {
        let label = WatchlistTileView(tile: tile)
            .listSpotlightSelected(!removing && tile.id == model.spotlightTile?.id)
        if removing {
            Button { removal = tile } label: { label }
                .buttonStyle(.plain)
        } else {
            Button { tap(tile) } label: { label }
                .buttonStyle(.plain)
                .listSpotlightSpoken(isShown: tile.id == model.spotlightTile?.id)
                .contextMenu {
                    Button(ListSpotlightText.details, systemImage: "info.circle") { open(tile) }
                    Button(WatchlistText.remove, systemImage: "minus.circle", role: .destructive) { remove(tile) }
                }
        }
    }

    private func tap(_ tile: WatchlistTile) {
        switch ListSpotlightTap.tapped(tile.id, shownId: model.spotlightTile?.id) {
        case .select(let id):
            model.spotlightId = id
            selectionCount += 1
        case .open:
            open(tile)
        }
    }

    private func open(_ tile: WatchlistTile) {
        switch model.action(for: tile) {
        case .openLibrary(let item): opened = .library(item)
        case .openTitle(let seed): opened = .title(seed)
        case .openRequest(let target): opened = .request(target)
        case .explain(let text): message = text
        }
    }

    private var removalShown: Binding<Bool> {
        Binding(get: { removal != nil }, set: { if !$0 { removal = nil } })
    }

    private func remove(_ tile: WatchlistTile) {
        Task {
            if !(await model.remove(tile)) { message = WatchlistText.couldntChange }
        }
    }

    private func reload() {
        Task { await model.load() }
    }

    private func startConnect() {
        connectTask?.cancel()
        connectTask = Task { await connectPlex(model: connect) }
    }

    private func cancelConnect() {
        connectTask?.cancel()
        connectTask = nil
        connect.cancel()
    }
}

/// A Watchlist title opened from its page.
enum WatchlistOpenedTitle: Hashable {
    case library(BaseItemDto)
    case title(WatchlistTitleSeed)
    case request(SeerrTarget)

    func hash(into hasher: inout Hasher) {
        switch self {
        case .library(let item): hasher.combine("library-\(item.id)")
        case .title(let seed): hasher.combine("title-\(seed.id)")
        case .request(let target): hasher.combine(target)
        }
    }
}

/// One Watchlist poster. Titles the server doesn't have keep their poster,
/// dimmed and grey, with the tag laid over it undimmed.
struct WatchlistTileView: View {
    let tile: WatchlistTile
    var width: CGFloat = PhoneSizing.posterWidth

    private var titleFontSize: CGFloat { min(16, max(13, width * 0.095)) }

    var body: some View {
        if let item = tile.libraryItem {
            ListPosterCard(item: item, width: width, isNew: false)
        } else {
            VStack(alignment: .leading, spacing: MobileSpacing.xs) {
                WatchlistArtworkView(artwork: tile.artwork, title: tile.entry.title, width: width)
                    .notOnServerDimmed()
                    .frame(width: width, height: width / PosterAspectRatio.portrait)
                    .clipShape(RoundedRectangle(cornerRadius: MobileCornerRadius.medium))
                    .overlay(alignment: .topLeading) {
                        if let tag = tile.missingTag {
                            Text(tag.label)
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(Color.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 4))
                                .padding(6)
                        }
                    }
                Text(tile.entry.title)
                    .font(.system(size: titleFontSize, weight: .medium))
                    .foregroundStyle(MobileColors.textSecondary)
                    .lineLimit(1)
                    .frame(width: width, height: titleFontSize + 5, alignment: .leading)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(Self.accessibilityLabel(for: tile))
        }
    }

    /// VoiceOver's name for a missing title's poster: the title and its tag,
    /// without a dangling ", " when there is no tag.
    static func accessibilityLabel(for tile: WatchlistTile) -> String {
        [tile.entry.title, tile.missingTag?.label ?? ""].filter { !$0.isEmpty }.joined(separator: ", ")
    }
}

/// A Watchlist poster: the server's own, the one saved with the title, or the
/// title standing in.
struct WatchlistArtworkView: View {
    let artwork: WatchlistArtwork
    let title: String
    let width: CGFloat

    var body: some View {
        switch artwork {
        case .library(let itemId, let fallback):
            ZStack {
                MobileColors.cardBackground
                LazyImage(url: JellyfinClient.shared.syncImageURL(
                    itemId: itemId, imageType: "Primary", maxWidth: ImageSizing.pixelWidth(points: width)
                )) { state in
                    if let image = state.image {
                        image.resizable().scaledToFill()
                    } else if state.error != nil {
                        // The server has no image for that id: the saved poster.
                        SeerrArtwork(url: fallback, title: title, cornerRadius: 0)
                    }
                }
                .pipeline(SashimiImagePipeline.shared)
            }
        case .remote(let url):
            SeerrArtwork(url: url, title: title, cornerRadius: 0)
        case .none:
            SeerrArtwork(url: nil, title: title, cornerRadius: 0)
        }
    }
}

/// The Watchlist's card, first under "Your lists".
struct MobileWatchlistCard: View {
    let card: WatchlistCardInfo

    var body: some View {
        VStack(alignment: .leading, spacing: MobileSpacing.xxs) {
            MobilePosterStackCover(posters: card.cover, placeholder: "bookmark")
            Label(WatchlistText.name, systemImage: "bookmark.fill")
                .font(MobileTypography.title)
                .foregroundStyle(MobileColors.textPrimary)
                .lineLimit(1)
            Text(card.subtitle)
                .font(MobileTypography.caption)
                .foregroundStyle(MobileColors.textSecondary)
                .lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }
}
