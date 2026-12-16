import Foundation

/// The mpv controls' buttons above the bar, left to right: Episodes and
/// Info, then the Apple screen's own order (speed, subtitles, quality,
/// view mode, audio).
enum MPVMenuTab: String, CaseIterable {
    case episodes, info, speed, subtitles, quality, zoom, audio
}

/// Pure state machine deciding what each remote input does on the mpv screen.
/// Views and the UIKit host only feed it inputs and act on the returned effect.
struct MPVControlsState: Equatable {
    enum Level: Equatable {
        case hidden, bar, scrubbing(headSeconds: Double), topRow(open: MPVMenuTab?)
    }

    /// Swipes map to up/down.
    enum Input: Equatable {
        case select, menu, playPause, up, down, left, right
        /// A light tap on the touch surface (no click).
        case tap
        /// Horizontal movement on the touch surface since the previous pan
        /// event (a delta, not the gesture's total), as a fraction of the
        /// surface's full width. Feed it incrementally from the recogniser.
        case pan(fraction: Double)
        case idle
    }

    /// `skip(by:)` is relative to the playing position, `seek(to:)` absolute.
    /// `resume(seekingTo:)` plays (if paused) after an optional seek.
    /// (Distinct base names: Swift cannot pattern-match two cases sharing one.)
    enum Effect: Equatable {
        case none, togglePlayPause, skip(by: Double), seek(to: Double), resume(seekingTo: Double?), exit
    }

    static let idleHide: TimeInterval = 5
    static let skipSeconds: Double = 10

    private(set) var level: Level = .hidden
    var duration: Double
    var position: Double
    /// A live channel owns arrows, select and play/pause while the bar is
    /// hidden. Turning it on puts the controls away, so an arrow can never
    /// skip a live channel from a bar that was up before it tuned.
    var stationsActive = false {
        didSet { if stationsActive, !oldValue { level = .hidden } }
    }

    init(duration: Double, position: Double) {
        self.duration = duration
        self.position = position
    }

    /// A full-width swipe moves 10% of the duration, at least 60 s.
    private var panSpan: Double { max(0.1 * duration, 60) }

    mutating func handle(_ input: Input) -> Effect {
        switch level {
        case .hidden: return handleHidden(input)
        case .bar: return handleBar(input)
        case .scrubbing(let head): return handleScrubbing(input, head: head)
        case .topRow(let open): return handleTopRow(input, open: open)
        }
    }

    /// The top row opened a tab's menu (only valid while the top row has focus).
    mutating func openMenu(_ tab: MPVMenuTab) {
        guard case .topRow = level else { return }
        level = .topRow(open: tab)
    }

    /// Select on a top-row tab (Apple TV style: menus open on select, never
    /// on focus, so moving along the row leaves the open menu alone). The
    /// open tab closes again; another tab with rows replaces it; a tab
    /// with nothing to list opens nothing.
    mutating func selectTab(_ tab: MPVMenuTab, hasRows: Bool) {
        guard case .topRow(let open) = level else { return }
        level = .topRow(open: open != tab && hasRows ? tab : nil)
    }

    /// A menu row was picked: the menu closes, focus is back on its tab.
    mutating func closeMenu() {
        guard case .topRow(let open) = level, open != nil else { return }
        level = .topRow(open: nil)
    }

    private mutating func handleHidden(_ input: Input) -> Effect {
        if input == .menu { return .exit }
        if stationsActive { return .none }
        switch input {
        // As on Apple's player: a tap, or a finger moving on the touch
        // surface, brings the controls up without scrubbing yet.
        case .select, .up, .down, .tap, .pan:
            level = .bar
            return .none
        case .playPause:
            level = .bar
            return .togglePlayPause
        case .left: return .skip(by: -Self.skipSeconds)
        case .right: return .skip(by: Self.skipSeconds)
        default: return .none
        }
    }

    private mutating func handleBar(_ input: Input) -> Effect {
        switch input {
        case .left: return .skip(by: -Self.skipSeconds)
        case .right: return .skip(by: Self.skipSeconds)
        case .pan(let fraction):
            // No length (live, unknown): nothing to scrub through.
            guard duration > 0 else { return .none }
            level = .scrubbing(headSeconds: clamp(position + fraction * panSpan))
            return .none
        case .select, .playPause: return .togglePlayPause
        case .up:
            level = .topRow(open: nil)
            return .none
        case .menu, .idle:
            level = .hidden
            return .none
        case .down, .tap: return .none
        }
    }

    private mutating func handleScrubbing(_ input: Input, head: Double) -> Effect {
        switch input {
        case .pan(let fraction):
            guard duration > 0 else { return .none }
            level = .scrubbing(headSeconds: clamp(head + fraction * panSpan))
            return .none
        case .select:
            level = .bar
            // The length went away mid-scrub: never commit a seek to 0.
            return duration > 0 ? .seek(to: head) : .none
        case .playPause:
            // Apple TV: Play/Pause mid-scrub commits the head and plays.
            level = .bar
            return .resume(seekingTo: duration > 0 ? head : nil)
        case .menu:
            level = .bar
            return .none
        default: return .none
        }
    }

    private mutating func handleTopRow(_ input: Input, open: MPVMenuTab?) -> Effect {
        switch input {
        case .menu:
            level = open == nil ? .bar : .topRow(open: nil)
        case .down where open == nil:
            // Focus left the row for the bar; follow it, so idle hides again.
            level = .bar
        case .playPause:
            // Play/Pause works from anywhere; the row and its menu stay.
            return .togglePlayPause
        default:
            break
        }
        return .none
    }

    private func clamp(_ seconds: Double) -> Double {
        min(max(seconds, 0), duration)
    }
}
