import Foundation

extension RailOrder {
    /// The iPad rail's entries between Home and Settings: Search, Downloads, Home's rows that are
    /// destinations (SashimiTV, the libraries) and the menu-only entries
    /// (Lists, Collections, Playlists) in the one order Settings edits
    /// (#841) — the same rule as the tvOS rail. Continue Watching and
    /// shared-list rows are not destinations and contribute nothing.
    /// `hidden` is what the user took out of the side menu (#753);
    /// `available` is `RailOrder.conditionalDestinations` (Requests,
    /// Dashboard, #845); `savedOrder` is `HomeRowSettings.sideMenuOrder`.
    static func destinations(
        rowConfigs: [HomeRowConfig],
        libraryIds: [String],
        hidden: Set<Destination> = [],
        savedOrder: [String]? = nil,
        available: [Destination] = []
    ) -> [Destination] {
        SideMenuOrder.destinations(
            rows: rowConfigs.map(\.sideMenuRow),
            libraryIds: libraryIds,
            saved: savedOrder,
            hidden: hidden,
            available: available
        )
    }
}

extension RailOrder {
    /// The conditional entries on iPhone, iPad and Mac. Downloads stays while
    /// this device holds any, also on a server it can't download from:
    /// switching to Plex must not strand what was saved from Jellyfin.
    static func mobileConditionalDestinations(
        seerr: SeerrAuthState,
        canViewDashboard: Bool,
        hasWatchlist: Bool,
        hasSavedDownloads: Bool,
        capabilities: ServerCapabilities
    ) -> [Destination] {
        var result = conditionalDestinations(
            seerr: seerr, canViewDashboard: canViewDashboard, hasWatchlist: hasWatchlist,
            hasDownloads: true, capabilities: capabilities
        )
        if !result.contains(.downloads), showsDownloads(capabilities: capabilities, hasSavedDownloads: hasSavedDownloads) {
            result.append(.downloads)
        }
        return result
    }

    static func showsDownloads(capabilities: ServerCapabilities, hasSavedDownloads: Bool) -> Bool {
        capabilities.downloads || hasSavedDownloads
    }

    /// Whether the side menu may list `destination` on a server with
    /// `capabilities`; Downloads is `mobileConditionalDestinations`' call.
    static func isOffered(_ destination: Destination, capabilities: ServerCapabilities) -> Bool {
        destination == .downloads || !gatedNavDestinations([destination], capabilities: capabilities).isEmpty
    }
}

extension SideMenuOrder.Entry {
    /// Whether Home & Side Menu lists this entry on a server with
    /// `capabilities`: no SashimiTV or Lists on Plex. Display only; the saved
    /// order and visibility keep them for Jellyfin.
    func isListed(in rows: [HomeRowConfig], capabilities: ServerCapabilities) -> Bool {
        switch self {
        case .menuOnly(let destination):
            return RailOrder.isOffered(destination, capabilities: capabilities)
        case .row(let id):
            guard let config = rows.first(where: { $0.id == id }) else { return true }
            switch config.type {
            case .builtIn(.channels): return capabilities.channels
            case .list: return capabilities.lists
            default: return true
            }
        }
    }
}

extension HomeRowConfig {
    /// The side-menu entry this row stands for; nil for Continue Watching
    /// and shared-list rows. The Requests row carries Requests (#861).
    var railDestination: RailOrder.Destination? {
        switch type {
        case .builtIn(.channels): return .finTV
        case .builtIn(.requests): return .requests
        case .builtIn: return nil
        case .library(let id, _): return .library(id)
        case .list: return nil
        }
    }

    var sideMenuRow: SideMenuOrder.Row {
        SideMenuOrder.Row(id: id, destination: railDestination)
    }
}
