import SwiftUI

struct HomeScreenSettingsView: View {
    @ObservedObject private var settings = HomeScreenSettings.shared
    @ObservedObject private var sideMenu = SideMenuSettings.shared
    @ObservedObject private var seerr = SeerrSession.shared
    @ObservedObject private var watchlist = WatchlistStore.shared
    @EnvironmentObject private var sessionManager: SessionManager
    @State private var isLoading = true
    /// Every library the rail can list, for the ones Home has no row for.
    @State private var railLibraries: [JellyfinLibrary] = []

    /// What the list shows: on Plex, `allEntries` less SashimiTV and Lists.
    private var entries: [SideMenuOrder.Entry] {
        let capabilities = sessionManager.activeCapabilities
        return allEntries.filter { $0.isListed(in: settings.rowConfigs, capabilities: capabilities) }
    }

    /// One list (#841): Home's rows with Lists and the menu-only libraries
    /// among them, in side-menu order.
    private var allEntries: [SideMenuOrder.Entry] {
        settings.sideMenuEntries(
            libraryIds: railLibraries.map(\.id),
            available: RailOrder.conditionalDestinations(
                seerr: seerr.state,
                canViewDashboard: sessionManager.canViewServerDashboard,
                hasWatchlist: RailOrder.hasWatchlist(watchlist.availability),
                capabilities: sessionManager.activeCapabilities
            )
        )
    }

    var body: some View {
        SettingsContainer {
            if isLoading {
                ProgressView("Loading...")
                    .padding(.top, 60)
            } else if settings.rowConfigs.isEmpty {
                VStack(spacing: 20) {
                    Image(systemName: "square.grid.2x2")
                        .font(.system(size: 60))
                        .foregroundStyle(.secondary)
                    Text("No rows configured")
                        .font(Typography.titleSmall)
                        .foregroundStyle(.secondary)
                    Text("Visit the Home tab first to load your libraries")
                        .font(Typography.caption)
                        .foregroundStyle(.tertiary)
                }
                .padding(.top, 60)
            } else {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Home & Side Menu")
                        .font(Typography.headline)
                        .foregroundStyle(SashimiTheme.textPrimary)
                        .padding(.bottom, 8)

                    Text("Arrows move an item on Home and in the side menu. Home and Settings stay where they are.")
                        .font(Typography.caption)
                        .foregroundStyle(SashimiTheme.textSecondary)
                        .padding(.bottom, 16)

                    let entries = entries
                    ForEach(Array(entries.enumerated()), id: \.element) { index, entry in
                        entryRow(entry, index: index, entries: entries)
                    }
                }
                .padding(.horizontal, 60)
                .padding(.bottom, 60)
            }
        }
        .task {
            // Wait for the libraries before listing: moving anything before
            // the menu-only ones are known would save an order without them.
            railLibraries = (try? await SessionManager.shared.currentClient.getLibraryViews()) ?? []
            if settings.rowConfigs.isEmpty {
                for type in HomeRowType.allCases {
                    settings.rowConfigs.append(.builtIn(type))
                }
            }
            isLoading = false
        }
    }

    @ViewBuilder
    private func entryRow(_ entry: SideMenuOrder.Entry, index: Int, entries: [SideMenuOrder.Entry]) -> some View {
        switch entry {
        case .row(let id):
            if let config = settings.rowConfigs.first(where: { $0.id == id }) {
                HomeScreenRowItem(
                    config: config,
                    index: index,
                    totalCount: entries.count,
                    isInSideMenu: config.railDestination.map(sideMenu.isShown) ?? true,
                    onToggle: { settings.toggleVisibility(for: config) },
                    onToggleSideMenu: { config.railDestination.map(sideMenu.toggle) },
                    onMoveUp: { move(entries, from: index, by: -1) },
                    onMoveDown: { move(entries, from: index, by: 1) }
                )
            }
        case .menuOnly(let destination):
            SideMenuOnlyRow(
                name: name(of: destination),
                destination: destination,
                index: index,
                totalCount: entries.count,
                isOn: sideMenu.isShown(destination),
                onToggle: { sideMenu.toggle(destination) },
                onMoveUp: { move(entries, from: index, by: -1) },
                onMoveDown: { move(entries, from: index, by: 1) }
            )
        }
    }

    private func name(of destination: RailOrder.Destination) -> String {
        switch destination {
        case .lists: return String(localized: "Lists")
        case .requests: return String(localized: "Requests")
        case .dashboard: return String(localized: "Dashboard")
        case .watchlist: return WatchlistText.name
        case .search: return String(localized: "Search")
        case .downloads: return String(localized: "Downloads")
        case .finTV: return HomeRowType.channels.displayName
        case .library(let id): return railLibraries.first { $0.id == id }?.name ?? String(localized: "Library")
        }
    }

    /// Moves within what is shown; entries hidden on this server keep their places.
    private func move(_ entries: [SideMenuOrder.Entry], from index: Int, by offset: Int) {
        guard let moved = SideMenuOrder.movingDisplayed(allEntries, displayed: entries, from: index, by: offset) else { return }
        settings.applySideMenuOrder(moved)
    }
}

struct HomeScreenRowItem: View {
    let config: HomeRowConfig
    let index: Int
    let totalCount: Int
    /// Rows that are not side-menu destinations (Featured, Continue Watching)
    /// show a dash instead of a switch.
    let isInSideMenu: Bool
    let onToggle: () -> Void
    let onToggleSideMenu: () -> Void
    let onMoveUp: () -> Void
    let onMoveDown: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            controls
            if let note = RailOrder.reachabilityNote(isOnHome: config.isVisible, isInSideMenu: isInSideMenu) {
                ReachabilityNote(text: note)
            }
        }
    }

    private var controls: some View {
        HStack(spacing: 12) {
            // Move up button
            HomeRowMoveButton(
                direction: .up,
                name: config.displayName,
                isEnabled: index > 0,
                action: onMoveUp
            )

            // Move down button
            HomeRowMoveButton(
                direction: .down,
                name: config.displayName,
                isEnabled: index < totalCount - 1,
                action: onMoveDown
            )

            // Toggle visibility button
            HomeRowToggleButton(config: config, onToggle: onToggle)

            // Side menu (#753): only rows that are menu destinations.
            if config.railDestination != nil {
                HomeRowSideMenuButton(name: config.displayName, isOn: isInSideMenu, action: onToggleSideMenu)
            } else {
                Text("\u{2014}")
                    .font(Typography.body)
                    .foregroundStyle(SashimiTheme.textTertiary)
                    .frame(width: 190)
                    .accessibilityLabel("Not in the side menu")
            }
        }
    }
}

/// A side-menu entry Home has no row for (Lists, Collections, Playlists):
/// it moves like a row, but says "Side menu only" where the Home switch would be.
struct SideMenuOnlyRow: View {
    let name: String
    let destination: RailOrder.Destination
    let index: Int
    let totalCount: Int
    let isOn: Bool
    let onToggle: () -> Void
    let onMoveUp: () -> Void
    let onMoveDown: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                HomeRowMoveButton(direction: .up, name: name, isEnabled: index > 0, action: onMoveUp)
                HomeRowMoveButton(direction: .down, name: name, isEnabled: index < totalCount - 1, action: onMoveDown)

                HStack(spacing: 16) {
                    Image(systemName: "minus.circle")
                        .font(Typography.title)
                        .foregroundStyle(SashimiTheme.textTertiary)
                    Text(name)
                        .font(Typography.body)
                        .foregroundStyle(SashimiTheme.textPrimary)
                    Spacer()
                    Text("Side menu only")
                        .font(Typography.captionSmall)
                        .foregroundStyle(SashimiTheme.textTertiary)
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 18)
                .accessibilityElement(children: .combine)

                HomeRowSideMenuButton(name: name, isOn: isOn, action: onToggle)
            }
            if let note = RailOrder.reachabilityNote(for: destination, isOnHome: false, isInSideMenu: isOn) {
                ReachabilityNote(text: note)
            }
        }
    }
}

struct ReachabilityNote: View {
    let text: String

    var body: some View {
        Text(text)
            .font(Typography.captionSmall)
            .foregroundStyle(SashimiTheme.textTertiary)
            .padding(.leading, 136)
    }
}

/// "Side Menu" on/off for one row.
struct HomeRowSideMenuButton: View {
    /// The row it belongs to, for VoiceOver.
    let name: String
    let isOn: Bool
    let action: () -> Void
    @FocusState private var isFocused: Bool

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isOn ? SashimiTheme.accent : SashimiTheme.textTertiary)
                Text("Side Menu")
                    .foregroundStyle(isOn ? SashimiTheme.textPrimary : SashimiTheme.textSecondary)
            }
            .font(Typography.bodySmall)
            .frame(width: 190)
            .padding(.vertical, 18)
        }
        .buttonStyle(.card)
        .focusHighlight(isFocused, cornerRadius: 14)
        .focused($isFocused)
        .accessibilityLabel("\(String(localized: "Side menu")), \(name)")
        .accessibilityValue(isOn ? String(localized: "Shown") : String(localized: "Hidden"))
    }
}

enum MoveDirection {
    case up, down

    var icon: String {
        switch self {
        case .up: return "chevron.up"
        case .down: return "chevron.down"
        }
    }
}

struct HomeRowMoveButton: View {
    let direction: MoveDirection
    /// The row it moves, for VoiceOver.
    let name: String
    let isEnabled: Bool
    let action: () -> Void
    @FocusState private var isFocused: Bool

    var body: some View {
        Button(action: action) {
            Image(systemName: direction.icon)
                .font(Typography.bodySmall.weight(.semibold))
                .foregroundStyle(isEnabled ? (isFocused ? .white : SashimiTheme.textSecondary) : SashimiTheme.textTertiary.opacity(0.3))
                .frame(width: 50, height: 50)
                .focusHighlight(isFocused, cornerRadius: 10, lineWidth: 2, scales: false)
        }
        .buttonStyle(.card)
        .focused($isFocused)
        .disabled(!isEnabled)
        .accessibilityLabel("\(direction == .up ? String(localized: "Move Up") : String(localized: "Move Down")), \(name)")
    }
}

struct HomeRowToggleButton: View {
    let config: HomeRowConfig
    let onToggle: () -> Void
    @FocusState private var isFocused: Bool

    var body: some View {
        Button(action: onToggle) {
            HStack(spacing: 16) {
                Image(systemName: config.isVisible ? "checkmark.circle.fill" : "circle")
                    .font(Typography.title)
                    .foregroundStyle(config.isVisible ? SashimiTheme.accent : SashimiTheme.textTertiary)

                Text(config.displayName)
                    .font(Typography.body)
                    .foregroundStyle(config.isVisible ? SashimiTheme.textPrimary : SashimiTheme.textSecondary)

                Spacer()

                if config.type != nil {
                    Text("Built-in")
                        .font(Typography.captionSmall)
                        .foregroundStyle(SashimiTheme.textTertiary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(SashimiTheme.cardBackground.opacity(0.5)))
                }
            }
        }
        .buttonStyle(.card)
        .spokenSwitch(String(localized: "Show \(config.displayName) on Home"), isOn: config.isVisible)
        .padding(.horizontal, 24)
        .padding(.vertical, 18)
        .focusHighlight(isFocused, cornerRadius: 14)
        .focused($isFocused)
    }
}
