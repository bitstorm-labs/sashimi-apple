import Foundation

/// Holds mpv's per-frame properties to a few updates a second.
///
/// `time-pos`, `container-fps` and `frame-drop-count` change on every frame
/// (24 to 60 times a second), and each change used to reach the view model
/// and, through it, the transport bar, the skip-segment tracker, the Now
/// Playing card and the diagnostics. Nothing there needs more than ~10 Hz.
///
/// Only the newest value of each is kept. Any other event (a seek, a pause,
/// the first frame, end of file) first lets the held values out, so the
/// order the reducer sees is the order mpv reported, minus the in-between
/// values. Whatever is still held when the window closes goes out then
/// (`flush`), so the last position before a pause is never lost.
struct MPVEventThrottle {
    static let interval: TimeInterval = 0.1

    private var held: [MPVEvent] = []
    private var lastRelease: TimeInterval = -.infinity

    /// Whether anything is waiting for the window to close.
    var isHolding: Bool { !held.isEmpty }

    /// When the held values may go out.
    var nextRelease: TimeInterval { lastRelease + Self.interval }

    static func isThrottled(_ event: MPVEvent) -> Bool {
        switch event {
        case .timePos, .fps, .frameDropCount: return true
        default: return false
        }
    }

    /// The events to deliver now from one drained batch. `throttle: false`
    /// passes a per-frame property straight through (the position read
    /// after a seek lands or at the first frame).
    mutating func admit(_ events: [(event: MPVEvent, throttle: Bool)], now: TimeInterval) -> [MPVEvent] {
        var out: [MPVEvent] = []
        for (event, throttle) in events {
            if throttle, Self.isThrottled(event) {
                hold(event)
            } else {
                out += release(now: now)
                out.append(event)
            }
        }
        if now >= nextRelease { out += release(now: now) }
        return out
    }

    /// The held values, once their window has closed.
    mutating func flush(now: TimeInterval) -> [MPVEvent] {
        guard now >= nextRelease else { return [] }
        return release(now: now)
    }

    /// A new file: values held for the old one are dropped.
    mutating func reset() {
        held = []
        lastRelease = -.infinity
    }

    private mutating func hold(_ event: MPVEvent) {
        if let index = held.firstIndex(where: { Self.sameKind($0, event) }) {
            held[index] = event
        } else {
            held.append(event)
        }
    }

    private mutating func release(now: TimeInterval) -> [MPVEvent] {
        guard !held.isEmpty else { return [] }
        let out = held
        held = []
        lastRelease = now
        return out
    }

    private static func sameKind(_ lhs: MPVEvent, _ rhs: MPVEvent) -> Bool {
        switch (lhs, rhs) {
        case (.timePos, .timePos), (.fps, .fps), (.frameDropCount, .frameDropCount): return true
        default: return false
        }
    }
}
