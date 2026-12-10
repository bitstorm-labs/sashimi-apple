import Foundation

/// Where a Wrapped story is: which card, and how far through it.
///
/// The host ticks it with the time since its last tick. A tick moves at most
/// one card, so a long gap (the app coming back from the background, a stalled
/// timer) can never skip cards. The summary is the last card and the clock
/// stops there; it never closes the story.
struct WrappedStoryClock: Equatable {
    static let secondsPerCard = 6.0

    let cardCount: Int
    private(set) var index = 0
    private(set) var progress = 0.0
    /// Set by the host while the app isn't active, under VoiceOver, or while held.
    var isPaused = false

    init(cardCount: Int) {
        self.cardCount = max(1, cardCount)
    }

    var isOnLastCard: Bool {
        index >= cardCount - 1
    }

    mutating func tick(_ seconds: Double) {
        guard !isPaused, seconds > 0, progress < 1 else { return }
        progress = min(1, progress + seconds / Self.secondsPerCard)
        if progress >= 1, !isOnLastCard { next() }
    }

    /// The summary stays put.
    mutating func next() {
        guard !isOnLastCard else { return }
        index += 1
        progress = 0
    }

    /// Back a card, or to the start of the first one.
    mutating func previous() {
        if index > 0 { index -= 1 }
        progress = 0
    }

    /// How full card `card`'s progress bar is: done, current, or to come.
    func fill(for card: Int) -> Double {
        if card < index { return 1 }
        if card == index { return progress }
        return 0
    }
}
