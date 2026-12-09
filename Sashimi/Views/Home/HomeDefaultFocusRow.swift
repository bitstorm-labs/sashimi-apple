/// Which Home row takes default focus: the first one on screen. The Wrapped
/// banner above the rows is never the default, so the launch handoff and the
/// hand-back after "Not now" land on a row, and the banner is one Up away.
enum HomeDefaultFocusRow {
    static func id(in rows: [HomeRowConfig], isOnScreen: (HomeRowConfig) -> Bool) -> String? {
        rows.first { $0.isVisible && $0.type != .hero && isOnScreen($0) }?.id
    }
}
