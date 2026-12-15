import SwiftUI

/// What the tvOS rail lists, apart from how it is drawn (and the bits of its
/// drawing that need none of MainTabView's state). Split out of
/// SashimiApp.swift so MainTabView stays within the length the linter allows,
/// and so the order can be tested.
extension MainTabView {
    /// A destination in the rail. Libraries are dynamic, so this is an enum
    /// rather than a tab index.
    enum NavID: Hashable {
        case home, finTV, search, settings, avatar, lists
        /// Seerr requests and the admin Server dashboard (#845).
        case requests, dashboard
        /// The Watchlist's Spotlight page (#894).
        case watchlist
        case library(String)
    }

    /// Soft accent highlight in place of the tvOS default white focus platter:
    /// the same tinted fill + accent ring the settings rows use.
    static func railFocusHighlight(_ isFocused: Bool) -> some View {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(SashimiTheme.focus.opacity(isFocused ? 0.18 : 0))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(SashimiTheme.focus.opacity(isFocused ? 1 : 0), lineWidth: 3)
            )
    }

    /// The selected-item highlight: Jellyfin purple sampled from the logo
    /// (#BD3EED), or Plex gold while a Plex server is active.
    static var selectedTint: Color { ServerAccent.logoColor(for: ServerAccent.activeKind) }

    static var appVersion: String {
        "v" + ((Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "")
    }

    struct NavRow: Identifiable, Equatable {
        let id: NavID
        let title: String
        let icon: String
    }

    /// Nav rows follow the order set in Settings › Home & Side Menu, so the
    /// rail and the screen it opens onto agree with each other. Home leads
    /// and Settings trails, on every platform; everything between is that
    /// one list (A1 parity): Search, Home's rows with Lists and the
    /// menu-only libraries among them (#841), the Watchlist, Requests and
    /// Dashboard when `available` (#845, #894), less what the user hid (#753)
    /// and what the active server can't open (`capabilities`).
    static func navRows(
        rowConfigs: [HomeRowConfig],
        libraries: [JellyfinLibrary],
        hidden: Set<RailOrder.Destination>,
        savedOrder: [String]? = nil,
        available: [RailOrder.Destination] = [],
        capabilities: ServerCapabilities = .jellyfin
    ) -> [NavRow] {
        var rows: [NavRow] = [NavRow(id: .home, title: String(localized: "Home"), icon: "house")]

        let destinations = RailOrder.destinations(
            rowConfigs: rowConfigs,
            libraryIds: libraries.map(\.id),
            hidden: hidden,
            savedOrder: savedOrder,
            available: available
        )
        // No SashimiTV or Lists where the server has neither (Plex).
        for destination in RailOrder.gatedNavDestinations(destinations, capabilities: capabilities) {
            switch destination {
            case .finTV:
                rows.append(NavRow(id: .finTV, title: "SashimiTV", icon: "antenna.radiowaves.left.and.right"))
            case .library(let id):
                guard let lib = libraries.first(where: { $0.id == id }) else { continue }
                let icon = RailOrder.libraryIcon(name: lib.name, collectionType: lib.collectionType)
                rows.append(NavRow(id: .library(lib.id), title: lib.name, icon: icon))
            case .lists:
                rows.append(NavRow(id: .lists, title: String(localized: "Lists"), icon: "list.bullet.rectangle"))
            case .requests:
                rows.append(NavRow(id: .requests, title: String(localized: "Requests"), icon: RailOrder.requestsIcon))
            case .dashboard:
                rows.append(NavRow(id: .dashboard, title: String(localized: "Dashboard"), icon: RailOrder.dashboardIcon))
            case .watchlist:
                rows.append(NavRow(id: .watchlist, title: WatchlistText.name, icon: RailOrder.watchlistIcon))
            case .search:
                rows.append(NavRow(id: .search, title: String(localized: "Search"), icon: RailOrder.searchIcon))
            case .downloads:
                // No Downloads on Apple TV.
                continue
            }
        }

        rows.append(NavRow(id: .settings, title: String(localized: "Settings"), icon: "gearshape"))
        return rows
    }
}

/// Type metrics for the version under the avatar. The collapsed rail's
/// content column is only 56pt (120 less 32 padding a side), too narrow for
/// "v1.6.105" at a readable size. Shrinking it to fit (#936) left it at ~9pt,
/// unreadable from the couch, so instead the label alone reaches out into the
/// side padding and gets the rail's width less a small inset.
enum RailVersionLabel {
    static let fontSize: CGFloat = 20
    /// Headroom only; the label should normally draw at full size.
    static let minimumScale: CGFloat = 0.9
    /// How far the collapsed label extends into each side's 32pt padding.
    static let collapsedOutset: CGFloat = 24
    static let collapsedContentWidth: CGFloat = 56
    static var collapsedLabelWidth: CGFloat { collapsedContentWidth + 2 * collapsedOutset }
}
