import SwiftUI
import UIKit

/// The Apple TV story's pause rule, kept out of the view so it's testable.
enum TVWrappedStoryControls {
    /// The clock stands still when the app isn't active, under VoiceOver (it
    /// reads at its own pace), or after Play/Pause.
    static func isPaused(isActive: Bool, voiceOver: Bool, remotePaused: Bool) -> Bool {
        !isActive || voiceOver || remotePaused
    }
}

/// The full-screen Wrapped story on Apple TV. The whole screen is one focus
/// stage: ← and → move between cards, Select moves on (and does nothing on the
/// summary), Play/Pause pauses, Menu closes. There is no Share on tvOS.
struct TVWrappedStoryView: View {
    let wrapped: Wrapped
    let onClose: () -> Void

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.resetFocus) private var resetFocus

    @State private var clock: WrappedStoryClock
    @State private var posters: [String: UIImage]
    @State private var posterTheme: WrappedThemeColors?
    @State private var remotePaused = false
    // Copies of the environment the clock task reads. A long-running task
    // sees the view as it was when it started, so it can't read these from
    // `@Environment` directly: it would keep the launch's `.inactive` forever.
    @State private var isActive = false
    @State private var isVoiceOverOn = false
    @FocusState private var stageFocused: Bool
    @Namespace private var storyScope

    /// Passed in, the posters are used as they are (the demo); nil loads them.
    private let givenPosters: [String: UIImage]?
    private let cards: [WrappedCard]
    private static let tickNanoseconds: UInt64 = 50_000_000

    init(wrapped: Wrapped, posters: [String: UIImage]? = nil, onClose: @escaping () -> Void) {
        self.wrapped = wrapped
        self.onClose = onClose
        givenPosters = posters
        cards = WrappedPolicy.cards(for: wrapped)
        _clock = State(initialValue: WrappedStoryClock(cardCount: cards.count))
        _posters = State(initialValue: posters ?? [:])
    }

    private var card: WrappedCard { cards[min(clock.index, cards.count - 1)] }

    private var theme: WrappedThemeColors {
        WrappedThemeColors.theme(for: card, wrapped: wrapped, poster: posterTheme)
    }

    var body: some View {
        ZStack(alignment: .top) {
            stage
            chrome
        }
        .background(Color(theme.background).ignoresSafeArea())
        .focusScope(storyScope)
        .onAppear {
            // The stage is the scope's default; the reset makes the engine
            // honour it now rather than leave focus behind the cover.
            stageFocused = true
            DispatchQueue.main.async { resetFocus(in: storyScope) }
        }
        .onChange(of: scenePhase, initial: true) { _, phase in isActive = phase == .active }
        .onChange(of: voiceOver, initial: true) { _, isOn in isVoiceOverOn = isOn }
        .task { await loadPosters() }
        .task { await runClock() }
    }

    // MARK: - Layout

    private var stage: some View {
        ZStack {
            Color(theme.background).ignoresSafeArea()
            WrappedCardView(card: card, wrapped: wrapped, theme: theme, posters: posters, layout: .tv)
                .id(clock.index)
                .transition(.opacity)
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.4), value: clock.index)
        .contentShape(Rectangle())
        .focusable()
        .focusEffectDisabled()
        .focused($stageFocused)
        .prefersDefaultFocus(true, in: storyScope)
        .onMoveCommand { direction in
            switch direction {
            case .left: clock.previous()
            case .right: clock.next()
            default: break
            }
        }
        // Select moves on; the clock keeps the summary where it is.
        .onTapGesture { clock.next() }
        .onPlayPauseCommand { remotePaused.toggle() }
        .onExitCommand(perform: onClose)
        // One stop that stays put as the cards change, and says the new one.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: clock.next()
            case .decrement: clock.previous()
            @unknown default: break
            }
        }
        .accessibilityAction(named: "Next card") { clock.next() }
        .accessibilityAction(named: "Previous card") { clock.previous() }
        .accessibilityAction(.escape, onClose)
        .onChange(of: clock.index) { _, _ in Announcement.post(spoken) }
    }

    private var spoken: String {
        WrappedCardText.spoken(card, wrapped: wrapped, position: min(clock.index, cards.count - 1) + 1, of: cards.count)
    }

    private var chrome: some View {
        VStack(spacing: 20) {
            WrappedProgressBars(clock: clock, color: Color(theme.text), layout: .tv)
            if remotePaused {
                Text("Paused")
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(Color(theme.background))
                    .padding(.horizontal, 20)
                    .padding(.vertical, 8)
                    .background(Capsule().fill(Color(theme.text)))
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, 80)
        .padding(.top, 60)
        .animation(.easeOut(duration: 0.2), value: remotePaused)
        .allowsHitTesting(false)
    }

    // MARK: - Clock

    /// Ticks with the real time since the last tick; a paused tick still
    /// moves the mark, so coming back never counts the time away.
    private func runClock() async {
        var last = Date()
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: Self.tickNanoseconds)
            let now = Date()
            let elapsed = now.timeIntervalSince(last)
            last = now
            clock.isPaused = TVWrappedStoryControls.isPaused(
                isActive: isActive, voiceOver: isVoiceOverOn, remotePaused: remotePaused)
            clock.tick(elapsed)
        }
    }

    // MARK: - Posters

    /// Posters first, then the poster card's colour from them.
    private func loadPosters() async {
        let loader = WrappedPosterLoader()
        let loaded: [String: UIImage]
        if let givenPosters {
            loaded = givenPosters
        } else {
            loaded = await loader.posters(for: wrapped)
            guard !Task.isCancelled else { return }
            posters = loaded
        }
        posterTheme = await loader.posterColours(for: wrapped, posters: loaded)
    }
}

/// Presents the signed-in user's story over the view, opened from the Home
/// row or the Settings row. The store keeps the year fixed while it is
/// open, and a sign-out or server switch closes it.
private struct WrappedStoryCover: ViewModifier {
    /// Runs once the story has fully gone, e.g. to present a deep link that
    /// closed it.
    let onDismiss: () -> Void
    @ObservedObject private var store = WrappedStore.shared

    func body(content: Content) -> some View {
        content.fullScreenCover(isPresented: $store.isStoryPresented, onDismiss: onDismiss) {
            if let wrapped = store.storyWrapped {
                TVWrappedStoryView(wrapped: wrapped) { store.isStoryPresented = false }
            }
        }
    }
}

extension View {
    func wrappedStoryCover(onDismiss: @escaping () -> Void = {}) -> some View {
        modifier(WrappedStoryCover(onDismiss: onDismiss))
    }
}
