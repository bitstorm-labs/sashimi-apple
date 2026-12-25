import Foundation

/// The letters beside a grid sorted by name.
enum LibraryLetters {
    /// "#" is everything that doesn't start with a letter from A to Z.
    static let ascending = ["#"] + "ABCDEFGHIJKLMNOPQRSTUVWXYZ".map(String.init)

    /// Fewer titles than this are quicker to scroll by hand (as on Android).
    static let minimumItems = 50

    /// Top to bottom, in the grid's own order.
    static func shown(_ order: SortOrder) -> [String] {
        order == .ascending ? ascending : ascending.reversed()
    }

    static func isOffered(_ sort: LibrarySortChoice, searchText: String, totalCount: Int) -> Bool {
        sort.option == .name && searchText.isEmpty && totalCount >= minimumItems
    }

    /// The first item at `letter`. When none is, the one at the next letter,
    /// or the last item past the end; nil while that takes loading more.
    static func target(for letter: String, in items: [BaseItemDto], order: SortOrder, isAllLoaded: Bool) -> BaseItemDto? {
        guard let wanted = ascending.firstIndex(of: letter) else { return nil }
        if let exact = items.first(where: { place(of: $0) == wanted }) { return exact }
        func isPast(_ item: BaseItemDto) -> Bool {
            guard let place = place(of: item) else { return false }
            return order == .ascending ? place > wanted : place < wanted
        }
        guard let last = items.last, isAllLoaded || isPast(last) else { return nil }
        return items.first(where: isPast) ?? last
    }

    @MainActor
    static func target(for letter: String, in grid: LibraryGridLoader, order: SortOrder) -> BaseItemDto? {
        target(for: letter, in: grid.items, order: order, isAllLoaded: !grid.hasMore)
    }

    /// Where an item is filed: 0 for "#", 1 to 26 for A to Z, 27 for the
    /// alphabets that come after Z (Cyrillic, Japanese). By the server's sort
    /// title, not the name: it files "The Ultimate Gift" under U. Nil for signs
    /// like "¿", which the servers put at different ends.
    private static func place(of item: BaseItemDto) -> Int? {
        let key = item.sortName.flatMap { $0.isEmpty ? nil : $0 } ?? item.name
        guard let first = key.first(where: { !$0.isWhitespace }) else { return 0 }
        let letter = String(first).folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).uppercased()
        if let index = ascending.firstIndex(of: String(letter.prefix(1))) { return index }
        if first.isLetter { return ascending.count }
        return first.isASCII || first.isNumber ? 0 : nil
    }
}
