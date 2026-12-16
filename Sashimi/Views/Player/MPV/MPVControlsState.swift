import Foundation

/// The top-row tabs of the mpv controls.
enum MPVMenuTab: String, CaseIterable {
    case info, audio, subtitles, quality, speed, zoom, episodes
}

/// Pure state machine deciding what each remote input does on the mpv screen.
/// Views and the UIKit host only feed it inputs and act on the returned effect.
struct MPVControlsState: Equatable {
    enum Level: Equatable {
        case hidden, bar, scrubbing(headSeconds: Double), topRow(open: MPVMenuTab?)
    }

    /// Swipes map to up/down.
    enum Input: Equatable {
        case select, menu, playPause, up, down, left, right, pan(fraction: Double), idle
    }

    // seek(by:)/seek(to:) share a base name on purpose: the labels carry the meaning.
    // swiftlint:disable duplicate_enum_cases
    enum Effect: Equatable {
        case none, togglePlayPause, seek(by: Double), seek(to: Double), exit
    }
    // swiftlint:enable duplicate_enum_cases

    static let idleHide: TimeInterval = 5
    static let skipSeconds: Double = 10

    private(set) var level: Level = .hidden
    var duration: Double
    var position: Double
    /// A live channel owns arrows, select and play/pause while the bar is hidden.
    var stationsActive = false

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

    private mutating func handleHidden(_ input: Input) -> Effect {
        if input == .menu { return .exit }
        if stationsActive { return .none }
        switch input {
        case .select, .up, .down:
            level = .bar
            return .none
        case .playPause:
            level = .bar
            return .togglePlayPause
        case .left: return .seek(by: -Self.skipSeconds)
        case .right: return .seek(by: Self.skipSeconds)
        default: return .none
        }
    }

    private mutating func handleBar(_ input: Input) -> Effect {
        switch input {
        case .left: return .seek(by: -Self.skipSeconds)
        case .right: return .seek(by: Self.skipSeconds)
        case .pan(let fraction):
            level = .scrubbing(headSeconds: clamp(position + fraction * panSpan))
            return .none
        case .select, .playPause: return .togglePlayPause
        case .up:
            level = .topRow(open: nil)
            return .none
        case .menu, .idle:
            level = .hidden
            return .none
        case .down: return .none
        }
    }

    private mutating func handleScrubbing(_ input: Input, head: Double) -> Effect {
        switch input {
        case .pan(let fraction):
            level = .scrubbing(headSeconds: clamp(head + fraction * panSpan))
            return .none
        case .select:
            level = .bar
            return .seek(to: head)
        case .menu:
            level = .bar
            return .none
        default: return .none
        }
    }

    private mutating func handleTopRow(_ input: Input, open: MPVMenuTab?) -> Effect {
        guard input == .menu else { return .none }
        level = open == nil ? .bar : .topRow(open: nil)
        return .none
    }

    private func clamp(_ seconds: Double) -> Double {
        min(max(seconds, 0), duration)
    }
}
