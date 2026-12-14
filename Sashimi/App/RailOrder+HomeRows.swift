import Foundation

extension RailOrder {
    /// The tvOS rail's entries between Home and Settings: Search, Home's rows that
    /// are destinations (SashimiTV, the libraries) and the menu-only entries
    /// (Lists, Collections, Playlists) in the one order Settings edits
    /// (#841). Rows that are not destinations — hero, Continue Watching,
    /// shared-list rows — contribute nothing. `hidden` is what the user took
    /// out of the side menu (#753); `available` is `RailOrder.conditionalDestinations` (Requests,
    /// Dashboard, #845); `savedOrder` is
    /// `HomeScreenSettings.sideMenuOrder` (nil before anything was moved).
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

extension HomeRowConfig {
    /// The rail entry this row stands for; nil for rows that are not
    /// destinations (Featured, Continue Watching, shared-list rows). The
    /// Requests row carries the Requests entry (#861).
    var railDestination: RailOrder.Destination? {
        if type == .channels { return .finTV }
        if type == .requests { return .requests }
        return libraryId.map(RailOrder.Destination.library)
    }

    var sideMenuRow: SideMenuOrder.Row {
        SideMenuOrder.Row(id: id, destination: railDestination)
    }
}

extension SideMenuOrder.Entry {
    /// Whether Settings › Home & Side Menu lists this entry on a server with
    /// `capabilities`: on Plex, no SashimiTV or Lists (shared-list rows too).
    /// Display only; the saved order and visibility keep them for Jellyfin.
    func isListed(in rowConfigs: [HomeRowConfig], capabilities: ServerCapabilities) -> Bool {
        switch self {
        case .menuOnly(let destination):
            return !RailOrder.gatedNavDestinations([destination], capabilities: capabilities).isEmpty
        case .row(let id):
            guard let config = rowConfigs.first(where: { $0.id == id }) else { return true }
            if config.type == .channels { return capabilities.channels }
            if config.listId != nil { return capabilities.lists }
            return true
        }
    }
}
