import SwiftUI

/// The Watchlist on Apple TV, as a Spotlight (design §6): the focused title's
/// backdrop and details with Play, or Request / Sign in to Requests for a title
/// the server doesn't have, over a row of every title (those the server
/// doesn't have dimmed and tagged "Not on server" or "Requested"). "Use Plex
/// too?" (or the Plex sync line) sits under the actions. Remove a Title works
/// as Edit List's does. Available Only leaves out what the server doesn't have.
///
/// Opened from Lists it is a full-screen cover; opened from the rail (#894)
/// it is the rail's page, and Menu goes back to Home like the other pages.
struct WatchlistPageView: View {
    /// Set when the rail shows the page: Menu at its root calls this.
    var onBackAtRoot: (() -> Void)?
    /// The rail's scope, so Right from the rail lands on the first title.
    var focusNamespace: Namespace.ID?

    @StateObject private var model = WatchlistPageViewModel()
    @Environment(\.dismiss) private var dismiss

    @State private var selected: BaseItemDto?
    @State private var playing: BaseItemDto?
    @State private var request: SeerrTarget?
    @State private var signingIn = false
    @State private var adding = false
    @State private var titleSeed: WatchlistTitleSeed?
    @State private var connecting = false
    @State private var removing = false
    @State private var removal: WatchlistTile?
    @State private var confirmDisconnect = false
    @FocusState private var menuFocused: Bool
    @FocusState private var filterFocused: Bool
    /// The poster with focus. Still set when that poster itself goes away.
    @State private var focusedPoster: String?
    /// The loading spinner holds focus (Right from the rail while loading).
    @FocusState private var spinnerFocused: Bool
    /// The spinner had focus when the load ended, so the first title takes it.
    @State private var spinnerHeldFocus = false
    @Environment(\.resetFocus) private var resetFocus

    var body: some View {
        ListSpotlightPage(
            eyebrow: model.eyebrow,
            spotlight: model.spotlightTile.map(model.spotlight(for:)),
            actions: { actions },
            notice: { notice },
            posters: { content }
        )
        .fullScreenCover(item: $selected) { item in
            MediaDetailView(item: item)
        }
        .fullScreenCover(item: $playing) { item in
            PlayerView(item: item, startFromBeginning: false)
        }
        .fullScreenCover(isPresented: $signingIn) {
            RequestsSignInCover()
        }
        .task(id: model.spotlightTile?.id) {
            if let tile = model.spotlightTile { await model.spotlightShown(tile) }
        }
        .fullScreenCover(isPresented: $adding) {
            WatchlistSearchView()
        }
        .fullScreenCover(item: $titleSeed) { seed in
            WatchlistTitleView(seed: seed)
        }
        .onChange(of: adding) { old, new in
            if old && !new { Task { await model.load() } }
        }
        .onChange(of: titleSeed) { old, new in
            if old != nil && new == nil { Task { await model.load() } }
        }
        .fullScreenCover(item: $request) { target in
            SeerrDetailView(target: target)
        }
        .fullScreenCover(isPresented: $connecting) {
            WatchlistPlexConnectView()
        }
        .onChange(of: selected) { old, new in
            if old != nil && new == nil { Task { await model.load() } }
        }
        .onChange(of: request) { old, new in
            if old != nil && new == nil { Task { await model.load() } }
        }
        // Connect Plex's cover hid the page too: reload, so lookups cut short resume.
        .onChange(of: connecting) { old, new in
            if old && !new { Task { await model.load() } }
        }
        .confirmationDialog(removal?.entry.title ?? "", isPresented: removalShown, titleVisibility: .visible) {
            if let tile = removal {
                Button(WatchlistText.remove, role: .destructive) { remove(tile) }
            }
            Button("Cancel", role: .cancel) {}
        }
        .destructiveConfirmation(
            WatchlistText.disconnectQuestion,
            isPresented: $confirmDisconnect,
            message: WatchlistText.disconnectMessage,
            confirmTitle: WatchlistText.disconnect
        ) {
            Task {
                if !(await model.disconnect()) { ToastManager.shared.show(WatchlistText.couldntDisconnect) }
            }
        }
        .onExitCommand {
            if removing { removing = false } else { leave() }
        }
        .task { await model.load() }
        .resumingPlexConnect()
        // A full-screen cover hides the app root's toasts: show them here too.
        .toastOverlay()
        .onDisappear { model.cancelLookups() }
        .onChange(of: model.isGone) { _, gone in
            if gone { leave() }
        }
        // The spinner goes when the titles come: focus on it would be
        // orphaned, so the first title takes it (the rail's page only).
        .onChange(of: spinnerFocused) { _, focused in
            // Leaving it while still loading (back to the rail) lets it go.
            if focused { spinnerHeldFocus = true } else if model.isLoading { spinnerHeldFocus = false }
        }
        .onChange(of: model.isLoading) { _, loading in
            guard !loading else { return }
            // More is there before the titles and can have had the focus since.
            if menuFocused, model.isNothingAvailable { focusFilter() }
            guard spinnerHeldFocus, let focusNamespace else { return }
            spinnerHeldFocus = false
            resetFocus(in: focusNamespace)
        }
        .onChange(of: model.shownTiles.isEmpty) { _, empty in
            if empty { removing = false }
        }
        // The last title shown went, and focus with it. Focus in the rail stays there.
        .onChange(of: model.isNothingAvailable) { _, nothing in
            guard nothing, focusedPoster != nil || focusNamespace == nil else { return }
            focusedPoster = nil
            focusFilter()
        }
    }

    /// Show All takes the focus. Asked again for a moment: a request made
    /// while the poster that had it is being taken away can come to nothing.
    private func focusFilter() {
        Task {
            for _ in 0..<5 where model.isNothingAvailable && !filterFocused {
                filterFocused = true
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    private func leave() {
        if let onBackAtRoot { onBackAtRoot() } else { dismiss() }
    }

    // MARK: Header

    @ViewBuilder
    private var actions: some View {
        if let tile = model.spotlightTile {
            ListSpotlightActionButton(
                action: model.spotlight(for: tile).action,
                onPlay: { playing = $0 },
                onRequest: { request = $0 },
                onSignIn: { signingIn = true }
            )
        }
        // With nothing to tell apart, Show All leaves no choice to offer: the
        // button goes once focus has left it, not from under it.
        if model.offersFilter || (filterFocused && !model.tiles.isEmpty) {
            ActionButton(
                title: model.filter.switchTitle,
                icon: "line.3.horizontal.decrease.circle" + (model.filter == .all ? "" : ".fill")
            ) { model.show(model.filter.other) }
                .focused($filterFocused)
                .listsDefaultFocus(model.isNothingAvailable, in: focusNamespace)
        }
        if model.canAdd {
            ActionButton(title: WatchlistV2Text.add, icon: "plus", isPrimary: model.spotlightTile == nil) { adding = true }
        }
        switch model.header {
        case .connectCard:
            ActionButton(title: WatchlistText.connect, icon: "link", isPrimary: model.spotlightTile == nil) { connecting = true }
            ActionButton(title: WatchlistText.notNow, icon: "xmark") {
                Task { await model.dismissCard() }
            }
        case .needsReconnect:
            ActionButton(title: WatchlistText.reconnect, icon: "arrow.clockwise", isPrimary: model.spotlightTile == nil) {
                connecting = true
            }
        case .synced, .none:
            EmptyView()
        }
        moreMenu
    }

    @ViewBuilder
    private var notice: some View {
        plexLine
        if removing {
            Text(WatchlistText.selectToRemove)
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(SashimiTheme.accentSecondary)
        }
    }

    @ViewBuilder
    private var plexLine: some View {
        switch model.header {
        case .connectCard:
            (Text(WatchlistText.cardTitle + " ").bold().foregroundColor(SashimiTheme.textPrimary)
                + Text(WatchlistText.cardBody).foregroundColor(SashimiTheme.textSecondary))
                .font(Typography.bodySmall)
                .padding(.horizontal, 24)
                .padding(.vertical, 14)
                .background(SashimiTheme.plexCardBackground, in: RoundedRectangle(cornerRadius: CornerRadius.large))
        case .synced:
            Label(WatchlistText.synced, systemImage: "checkmark")
                .font(Typography.bodySmall.weight(.semibold))
                .foregroundStyle(SashimiTheme.syncedText)
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .background(SashimiTheme.syncedBackground, in: RoundedRectangle(cornerRadius: CornerRadius.medium))
        case .needsReconnect:
            Label(WatchlistText.stoppedSyncing, systemImage: "exclamationmark.triangle.fill")
                .font(Typography.bodySmall.weight(.semibold))
                .foregroundStyle(SashimiTheme.warning)
        case .none:
            EmptyView()
        }
    }

    private var moreMenu: some View {
        Menu {
            ForEach(model.menuItems, id: \.self) { item in
                switch item {
                case .connectPlex:
                    Button { connecting = true } label: { Label(WatchlistText.connect, systemImage: "link") }
                case .reconnectPlex:
                    Button { connecting = true } label: { Label(WatchlistText.reconnect, systemImage: "arrow.clockwise") }
                case .disconnectPlex:
                    Button(role: .destructive) { confirmDisconnect = true } label: {
                        Label(WatchlistText.disconnect, systemImage: "xmark.circle")
                    }
                case .removeTitles:
                    Button { removing = true } label: { Label(WatchlistText.removeATitle, systemImage: "minus.circle") }
                }
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.subheadline)
                .fontWeight(.semibold)
                .frame(height: 30)
                .padding(.horizontal, 20)
                .padding(.vertical, 10)
                .foregroundStyle(.white)
                .background(SashimiTheme.cardBackground, in: Capsule())
                .overlay(Capsule().stroke(menuFocused ? SashimiTheme.focus : .clear, lineWidth: 3))
                .shadow(color: menuFocused ? SashimiTheme.focusGlow : .clear, radius: 12)
                .scaleEffect(menuFocused ? 1.05 : 1.0)
                .motion(.spring(response: 0.3), value: menuFocused)
        }
        .focused($menuFocused)
        .menuStyle(.borderlessButton)
        .accessibilityLabel("More")
    }

    // MARK: Titles

    @ViewBuilder
    private var content: some View {
        if model.isLoading {
            LoadingWheel()
                .focusable()
                .focusEffectDisabled()
                .focused($spinnerFocused)
                .listsDefaultFocus(in: focusNamespace)
        } else if model.tiles.isEmpty {
            Text(model.failed ? WatchlistText.couldntLoad : WatchlistText.empty)
                .font(Typography.body)
                .foregroundStyle(SashimiTheme.textTertiary)
                .focusable()
                .listsDefaultFocus(in: focusNamespace)
        } else if model.isNothingAvailable {
            // Not focusable: Show All is, and has the focus.
            Text(WatchlistText.nothingAvailable)
                .font(Typography.body)
                .foregroundStyle(SashimiTheme.textTertiary)
        } else {
            ForEach(model.shownTiles) { tile in
                tileButton(tile)
                    .listsDefaultFocus(tile.id == model.shownTiles.first?.id, in: focusNamespace)
                    .opacity(model.isRemoving(tile) ? 0.4 : 1)
                    .onAppear { model.tileAppeared(tile) }
            }
        }
    }

    @ViewBuilder
    private func tileButton(_ tile: WatchlistTile) -> some View {
        let focus: (Bool) -> Void = { focused in
            if focused {
                model.spotlightId = tile.id
                focusedPoster = tile.id
            } else if focusedPoster == tile.id {
                focusedPoster = nil
            }
        }
        if let item = tile.libraryItem {
            MediaPosterButton(item: item, libraryName: item.libraryName, onFocusChange: focus) { select(tile) }
        } else {
            WatchlistMissingTileButton(tile: tile, onFocusChange: focus) { select(tile) }
        }
    }

    private func select(_ tile: WatchlistTile) {
        if removing {
            removal = tile
            return
        }
        switch model.action(for: tile) {
        case .openLibrary(let item): selected = item
        case .openTitle(let seed): titleSeed = seed
        case .openRequest(let target): request = target
        case .explain(let text): ToastManager.shared.show(text, type: .info)
        }
    }

    private var removalShown: Binding<Bool> {
        Binding(get: { removal != nil }, set: { if !$0 { removal = nil } })
    }

    private func remove(_ tile: WatchlistTile) {
        Task {
            if !(await model.remove(tile)) { ToastManager.shared.show(WatchlistText.couldntChange) }
            // The question may still have had the focus when the last title went.
            if model.isNothingAvailable { focusFilter() }
        }
    }
}

/// A title the server doesn't have: its poster dimmed and grey, the tag laid
/// over it undimmed. Focusable like any poster, so it can be opened or removed.
struct WatchlistMissingTileButton: View {
    let tile: WatchlistTile
    var onFocusChange: ((Bool) -> Void)?
    let action: () -> Void

    @FocusState private var isFocused: Bool

    var body: some View {
        Button(action: action) {
            VStack(alignment: .center, spacing: 10) {
                WatchlistArtworkImage(artwork: tile.artwork, title: tile.entry.title, width: 220)
                    .notOnServerDimmed()
                    .frame(width: 220, height: 330)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .overlay(alignment: .topLeading) {
                        if let tag = tile.missingTag {
                            SeerrStatusTag(label: tag.label, color: .white, fontSize: 18, onArtwork: true)
                                .padding(10)
                        }
                    }
                    .overlay(
                        RoundedRectangle(cornerRadius: 12)
                            .stroke(isFocused ? SashimiTheme.focus : .clear, lineWidth: 4)
                    )
                    .shadow(color: isFocused ? SashimiTheme.focusGlow : .clear, radius: 15)
                Text(tile.entry.title)
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(SashimiTheme.textSecondary)
                    .lineLimit(1)
                    .frame(width: 220, height: 24, alignment: .center)
            }
            .scaleEffect(isFocused ? 1.05 : 1.0)
            .motion(.spring(response: 0.3, dampingFraction: 0.7), value: isFocused)
        }
        .buttonStyle(PlainNoHighlightButtonStyle())
        .focused($isFocused)
        .onChange(of: isFocused) { _, focused in onFocusChange?(focused) }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(tile.entry.title), \(tile.missingTag?.label ?? WatchlistText.notOnServer)")
    }
}

/// A Watchlist poster: the server's own, the one saved with the title, or the
/// title standing in.
struct WatchlistArtworkImage: View {
    let artwork: WatchlistArtwork
    let title: String
    let width: CGFloat

    /// The server had no image for the id: the saved poster instead.
    @State private var serverImageFailed = false

    var body: some View {
        switch artwork {
        case .library(let itemId, let fallback):
            if serverImageFailed {
                SeerrArtwork(url: fallback, title: title, cornerRadius: 0, titleFont: .system(size: 20, weight: .bold))
            } else {
                AsyncItemImage(
                    itemId: itemId,
                    imageType: "Primary",
                    // tvOS draws at 2x.
                    maxWidth: Int(width * 2),
                    contentMode: .fill,
                    onLoadFailed: { serverImageFailed = true }
                )
            }
        case .remote(let url):
            SeerrArtwork(url: url, title: title, cornerRadius: 0, titleFont: .system(size: 20, weight: .bold))
        case .none:
            SeerrArtwork(url: nil, title: title, cornerRadius: 0, titleFont: .system(size: 20, weight: .bold))
        }
    }
}
