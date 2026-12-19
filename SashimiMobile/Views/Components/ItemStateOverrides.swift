import Combine
import Foundation

/// Watched and favorite marks made in this session, over the copy of each item
/// a card was drawn from. A context menu's Mark as Watched used to change
/// nothing on screen until the row was fetched again (and the menu still
/// offered "Mark as Watched"); cards and menus read through this instead.
@MainActor
final class ItemStateOverrides: ObservableObject {
    static let shared = ItemStateOverrides()

    enum Mark: Equatable {
        case played(Bool)
        case favorite(Bool)

        var failureMessage: String {
            switch self {
            case .played(true): return String(localized: "Couldn't mark it as watched.")
            case .played(false): return String(localized: "Couldn't mark it as unwatched.")
            case .favorite(true): return String(localized: "Couldn't add it to Favorites.")
            case .favorite(false): return String(localized: "Couldn't remove it from Favorites.")
            }
        }
    }

    @Published private(set) var played: [String: Bool] = [:]
    @Published private(set) var favorite: [String: Bool] = [:]
    private var subscription: AnyCancellable?

    init(notificationCenter: NotificationCenter = .default) {
        // A mark made anywhere else (a detail page, the episode page) shows on
        // the cards too. Posted on the main actor once the server accepted it.
        subscription = notificationCenter.publisher(for: .sashimiPlayedStateDidChange)
            .compactMap(PlayedStateChange.from)
            .sink { [weak self] change in
                MainActor.assumeIsolated { self?.played[change.itemId] = change.played }
            }
    }

    func isPlayed(_ item: BaseItemDto) -> Bool {
        played[item.id] ?? (item.userData?.played == true)
    }

    func isFavorite(_ item: BaseItemDto) -> Bool {
        favorite[item.id] ?? (item.userData?.isFavorite == true)
    }

    /// Sends a mark with `call` and keeps it once the server accepted it.
    /// Returns false when the server refused or could not be reached, so the
    /// caller can say so; nothing changes on screen then.
    func apply(_ mark: Mark, to itemId: String, call: () async throws -> Void) async -> Bool {
        do {
            try await call()
        } catch {
            return false
        }
        switch mark {
        case .played(let value): played[itemId] = value
        case .favorite(let value): favorite[itemId] = value
        }
        return true
    }
}
