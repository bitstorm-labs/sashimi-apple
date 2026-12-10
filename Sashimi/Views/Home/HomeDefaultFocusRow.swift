/// Which Home row takes default focus: the first one on screen. The Wrapped
/// row pinned above the rows takes it instead while it shows (as on Roku):
/// with launch focus one row lower, the focus engine scrolled every row up
/// over the hero's text to fit the focused row (seen on a real Apple TV,
/// 2026-12-10). "Hide Wrapped" hands focus back to the first real row.
enum HomeDefaultFocusRow {
    static func id(in rows: [HomeRowConfig], isOnScreen: (HomeRowConfig) -> Bool) -> String? {
        rows.first { $0.isVisible && $0.type != .hero && isOnScreen($0) }?.id
    }

    /// The row id that prefers default focus, or nil while the Wrapped card has it.
    static func id(in rows: [HomeRowConfig], wrappedShows: Bool,
                   isOnScreen: (HomeRowConfig) -> Bool) -> String? {
        wrappedShows ? nil : id(in: rows, isOnScreen: isOnScreen)
    }
}
