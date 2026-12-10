/// Which Home row takes default focus: the first one on screen. The Wrapped
/// row pinned above the rows is never the default, so the launch handoff and
/// the hand-back after "Hide Wrapped" land on a real row, and Wrapped is one
/// Up away.
enum HomeDefaultFocusRow {
    static func id(in rows: [HomeRowConfig], isOnScreen: (HomeRowConfig) -> Bool) -> String? {
        rows.first { $0.isVisible && $0.type != .hero && isOnScreen($0) }?.id
    }
}
