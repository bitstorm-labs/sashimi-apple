import SwiftUI
import UIKit

/// The story's touch and pause rules, kept out of the view so they're testable.
enum MobileWrappedStoryControls {
    /// A press this long is a hold (pause), not a tap.
    static let holdThreshold: TimeInterval = 0.3
    /// A swipe down past this closes the story.
    static let closeDistance: CGFloat = 120

    enum Release: Equatable {
        case next, previous, close
        /// A hold or a drag that wasn't a close: just carry on.
        case resume
    }

    /// What a finger lifting off the story does.
    static func release(translation: CGSize, predictedEnd: CGSize, heldFor: TimeInterval,
                        x: CGFloat, width: CGFloat) -> Release {
        let down = translation.height
        if down > closeDistance || (down > 40 && predictedEnd.height > 300) { return .close }
        let moved = abs(translation.width) + abs(translation.height)
        guard heldFor < holdThreshold, moved < 12 else { return .resume }
        return x < width / 2 ? .previous : .next
    }

    /// The clock stands still when the app isn't active, under VoiceOver (it
    /// reads at its own pace), while held, or after Space on a keyboard.
    static func isPaused(isActive: Bool, voiceOver: Bool, heldFor: TimeInterval?, keyboardPaused: Bool) -> Bool {
        if !isActive || voiceOver || keyboardPaused { return true }
        if let heldFor, heldFor >= holdThreshold { return true }
        return false
    }
}

/// The full-screen Wrapped story on iPhone, iPad and Mac: tap the right half
/// for the next card and the left half for the previous one, hold to pause,
/// swipe down or X to close. A hardware keyboard uses ← → Space and Esc.
struct MobileWrappedStoryView: View {
    let wrapped: Wrapped
    let onClose: () -> Void

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var clock: WrappedStoryClock
    @State private var posters: [String: UIImage]
    @State private var posterTheme: WrappedThemeColors?
    @State private var shareImage: UIImage?
    @State private var pressStart: Date?
    @State private var keyboardPaused = false
    @State private var dragOffset: CGFloat = 0
    // Copies of the environment the clock task reads. A long-running task
    // sees the view as it was when it started, so it can't read these from
    // `@Environment` directly: it would keep the launch's `.inactive` forever.
    @State private var isActive = false
    @State private var isVoiceOverOn = false
    @FocusState private var focused: Bool

    /// Passed in, the posters are used as they are (the demo); nil loads them.
    private let givenPosters: [String: UIImage]?
    private let cards: [WrappedCard]
    private static let tickNanoseconds: UInt64 = 50_000_000
    /// Past the full-screen cover's opening animation.
    private static let shareRenderDelayNanoseconds: UInt64 = 400_000_000

    init(wrapped: Wrapped, posters: [String: UIImage]? = nil, onClose: @escaping () -> Void) {
        self.wrapped = wrapped
        self.onClose = onClose
        givenPosters = posters
        cards = WrappedPolicy.cards(for: wrapped)
        _clock = State(initialValue: WrappedStoryClock(cardCount: cards.count))
        _posters = State(initialValue: posters ?? [:])
    }

    private var card: WrappedCard { cards[min(clock.index, cards.count - 1)] }

    private func theme(for card: WrappedCard) -> WrappedThemeColors {
        WrappedThemeColors.theme(for: card, wrapped: wrapped, poster: posterTheme)
    }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .top) {
                stage(width: geo.size.width)
                chrome
            }
            .background(Color(theme(for: card).background).ignoresSafeArea())
            .offset(y: dragOffset)
        }
        .accessibilityAction(.escape, onClose)
        .statusBarHidden()
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onAppear { focused = true }
        // The share image takes ~0.1 s on the main actor, so it isn't drawn
        // before the first frame: it waits out the opening, or is drawn as
        // soon as the summary shows if that comes first. The summary draws no
        // poster, so Share never waits on the poster fetch (a slow server).
        .task {
            try? await Task.sleep(nanoseconds: Self.shareRenderDelayNanoseconds)
            guard !Task.isCancelled else { return }
            renderShareImageIfNeeded()
        }
        .onChange(of: card) { _, card in
            if card == .summary { renderShareImageIfNeeded() }
        }
        .onKeyPress(.rightArrow) { goNext(); return .handled }
        .onKeyPress(.leftArrow) { goPrevious(); return .handled }
        .onKeyPress(.space) { keyboardPaused.toggle(); return .handled }
        .onKeyPress(.escape) { onClose(); return .handled }
        .onChange(of: scenePhase, initial: true) { _, phase in isActive = phase == .active }
        .onChange(of: voiceOver, initial: true) { _, isOn in isVoiceOverOn = isOn }
        .task { await loadPosters() }
        .task { await runClock() }
    }

    // MARK: - Layout

    private func stage(width: CGFloat) -> some View {
        ZStack {
            Color(theme(for: card).background).ignoresSafeArea()
            WrappedCardView(card: card, wrapped: wrapped, theme: theme(for: card), posters: posters, layout: .phone)
                .id(clock.index)
                .transition(.opacity)
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: clock.index)
        .contentShape(Rectangle())
        .gesture(pressGesture(width: width))
        // One stop that stays put as the cards change, and says the new one.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: goNext()
            case .decrement: goPrevious()
            @unknown default: break
            }
        }
        .accessibilityAction(named: "Next card") { goNext() }
        .accessibilityAction(named: "Previous card") { goPrevious() }
        .onChange(of: clock.index) { _, _ in Announcement.post(spoken) }
    }

    private var spoken: String {
        WrappedCardText.spoken(card, wrapped: wrapped, position: min(clock.index, cards.count - 1) + 1, of: cards.count)
    }

    private var chrome: some View {
        let theme = theme(for: card)
        return VStack(spacing: 4) {
            WrappedProgressBars(clock: clock, color: Color(theme.text))
                .padding(.top, 8)
            HStack {
                Spacer()
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(Color(theme.text))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Close")
            }
            Spacer(minLength: 0)
            if card == .summary {
                shareButton(theme: theme)
                    .frame(maxWidth: 500)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 24)
            }
        }
        .padding(.horizontal, 12)
    }

    @ViewBuilder
    private func shareButton(theme: WrappedThemeColors) -> some View {
        if let shareImage {
            let image = Image(uiImage: shareImage)
            ShareLink(item: image,
                      preview: SharePreview("My \(String(wrapped.year)) on Sashimi", image: image)) {
                Label("Share", systemImage: "square.and.arrow.up")
                    .font(MobileTypography.scaled(17, weight: .semibold))
                    .foregroundStyle(Color(theme.background))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 15)
                    .background(Capsule().fill(Color(theme.text)))
            }
        }
    }

    private func renderShareImageIfNeeded() {
        guard shareImage == nil else { return }
        shareImage = WrappedShareRenderer.image(wrapped: wrapped)
    }

    // MARK: - Controls

    private func pressGesture(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                if pressStart == nil { pressStart = Date() }
                dragOffset = max(0, value.translation.height)
            }
            .onEnded { value in
                let held = Date().timeIntervalSince(pressStart ?? Date())
                pressStart = nil
                let release = MobileWrappedStoryControls.release(
                    translation: value.translation, predictedEnd: value.predictedEndTranslation,
                    heldFor: held, x: value.location.x, width: width)
                if release == .close {
                    onClose()
                    return
                }
                withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { dragOffset = 0 }
                switch release {
                case .next: goNext()
                case .previous: goPrevious()
                case .close, .resume: break
                }
            }
    }

    private func goNext() {
        clock.next()
    }

    private func goPrevious() {
        clock.previous()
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
            clock.isPaused = MobileWrappedStoryControls.isPaused(
                isActive: isActive, voiceOver: isVoiceOverOn,
                heldFor: pressStart.map { now.timeIntervalSince($0) }, keyboardPaused: keyboardPaused)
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
