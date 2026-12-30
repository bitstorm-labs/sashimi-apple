import Foundation

/// What the user took out of the side menu (#753), per account on
/// this device (`SettingsSyncAccounts` swaps it). Kept apart
/// from the Home row config on purpose: the menu also lists libraries Home
/// has no row for (Collections, Playlists), and hiding something from one is
/// not hiding it from the other. Home and Settings are not
/// `RailOrder.Destination`s, so they can never be hidden; Search and
/// Downloads can (A1 parity).
@MainActor
final class SideMenuSettings: ObservableObject {
    static let shared = SideMenuSettings()

    static let defaultsKey = "sideMenuHidden"

    @Published private(set) var hidden: Set<RailOrder.Destination>

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        hidden = Self.saved(defaults)
    }

    /// The saved set was replaced (another account).
    func reload() {
        hidden = Self.saved(defaults)
    }

    private static func saved(_ defaults: UserDefaults) -> Set<RailOrder.Destination> {
        Set((defaults.stringArray(forKey: defaultsKey) ?? []).compactMap(RailOrder.Destination.init(storageKey:)))
    }

    func isShown(_ destination: RailOrder.Destination) -> Bool {
        !hidden.contains(destination)
    }

    func setShown(_ shown: Bool, for destination: RailOrder.Destination) {
        if shown { hidden.remove(destination) } else { hidden.insert(destination) }
        defaults.set(hidden.map(\.storageKey).sorted(), forKey: Self.defaultsKey)
    }

    func toggle(_ destination: RailOrder.Destination) {
        setShown(!isShown(destination), for: destination)
    }
}

extension RailOrder.Destination {
    var storageKey: String {
        switch self {
        case .finTV: return "fintv"
        case .lists: return "lists"
        case .requests: return "requests"
        case .dashboard: return "dashboard"
        case .watchlist: return "watchlist"
        case .search: return "search"
        case .downloads: return "downloads"
        case .library(let id): return "library:\(id)"
        }
    }

    init?(storageKey: String) {
        if storageKey == "fintv" {
            self = .finTV
        } else if storageKey == "lists" {
            self = .lists
        } else if storageKey == "requests" {
            self = .requests
        } else if storageKey == "dashboard" {
            self = .dashboard
        } else if storageKey == "watchlist" {
            self = .watchlist
        } else if storageKey == "search" {
            self = .search
        } else if storageKey == "downloads" {
            self = .downloads
        } else if storageKey.hasPrefix("library:") {
            self = .library(String(storageKey.dropFirst("library:".count)))
        } else {
            return nil
        }
    }
}
