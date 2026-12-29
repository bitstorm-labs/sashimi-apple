import SwiftUI

/// What the mpv transport bar draws. The host fills it from `PlayerViewModel`
/// and `MPVControlsState`; the bar never reads an engine itself.
@MainActor
final class MPVTransportModel: ObservableObject {
    @Published var level: MPVControlsState.Level = .hidden
    @Published var position: Double = 0
    @Published var duration: Double = 0
    @Published var rate: Float = 1
    @Published var chapters: [EngineChapter] = []
    @Published var item: BaseItemDto?
    @Published var now = Date()
    @Published var isPaused = false
    /// The drawn height of the title, progress and time lines, measured
    /// from layout (0 until then). Not published: only the host reads it,
    /// through `onContentHeight`, to keep the Skip pill clear of the bar.
    private(set) var contentHeight: CGFloat = 0
    var onContentHeight: (CGFloat) -> Void = { _ in }

    func reportContentHeight(_ height: CGFloat) {
        guard height != contentHeight else { return }
        contentHeight = height
        onContentHeight(height)
    }

    var isVisible: Bool { level != .hidden }

    var isScrubbing: Bool {
        if case .scrubbing = level { return true }
        return false
    }

    /// The scrub head while scrubbing, else the playing position.
    var shownPosition: Double {
        if case .scrubbing(let head) = level { return head }
        return position
    }
}

/// The mpv controls drawn as Apple's player screen draws them: the shared
/// top info bar (series logo, episode line, meta line with the delivery
/// chip, clock) on its scrim, and at the bottom a thin full-width progress
/// line with the elapsed time under the playhead and the time left at the
/// right end. While scrubbing, `MPVScrubPreview` rides above the head and the
/// chapter label replaces the time left. It draws only; presses and swipes
/// go to `MPVPlayerViewController`.
struct MPVTransportBar: View {
    @ObservedObject var model: MPVTransportModel
    @ObservedObject var preview: TrickplayLoader
    @ObservedObject var viewModel: PlayerViewModel

    static let ink = Color.white
    /// From the safe area's bottom to the time line's bottom.
    static let contentBottomPadding: CGFloat = 68
    /// The bar's sides from the screen's edges, as Apple's player sets its
    /// progress line.
    static let horizontalPadding: CGFloat = 84
    /// Progress line and time line; stands in until layout has measured
    /// the real height.
    static let estimatedContentHeight: CGFloat = 54

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                if let item = model.item {
                    TVPlayerTopInfoBar(
                        viewModel: viewModel,
                        item: item,
                        finishesAt: finishesAt,
                        now: model.now,
                        playing: viewModel.playingBadges
                    )
                }
                Spacer(minLength: 0)
            }
            .ignoresSafeArea(edges: .top)
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                content
                    .background {
                        GeometryReader { geo in
                            Color.clear.preference(key: MPVBarContentHeightKey.self, value: geo.size.height)
                        }
                    }
                    .onPreferenceChange(MPVBarContentHeightKey.self) { model.reportContentHeight($0) }
                    .padding(.horizontal, Self.horizontalPadding)
                    .padding(.bottom, Self.contentBottomPadding)
            }
            // Measured from the screen's sides, as Apple's bar is.
            .ignoresSafeArea(edges: .horizontal)
        }
        .foregroundStyle(Self.ink)
        .opacity(model.isVisible ? 1 : 0)
        .animation(.easeInOut(duration: 0.25), value: model.isVisible)
        .allowsHitTesting(false)
        .accessibilityHidden(!model.isVisible)
        // As on the Apple screen: the delivery chip refreshes from the
        // server each time the controls come up.
        .task(id: model.isVisible) {
            if model.isVisible { await viewModel.refreshStreamInfo() }
        }
    }

    private var finishesAt: String? {
        guard model.duration > 0 else { return nil }
        return PlayerInfoText.finishesAt(remaining: model.duration - model.shownPosition, rate: model.rate, now: model.now)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            MPVProgressTrack(
                fraction: fraction,
                ticks: PlayerTransportText.chapterFractions(model.chapters, duration: model.duration),
                ink: Self.ink
            )
            .overlay(alignment: .topLeading) { scrubPreview }
            belowBar
                .font(.system(size: 26, weight: .medium).monospacedDigit())
                .padding(.top, 12)
        }
    }

    /// The elapsed time (with a pause glyph while paused) centred under the
    /// playhead, kept inside the bar's ends; the time left at the right end.
    /// While scrubbing the head's time is in the preview, so the chapter
    /// label takes the left instead.
    private var belowBar: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                if model.isScrubbing {
                    Text(PlayerTransportText.chapterLabel(at: model.shownPosition, chapters: model.chapters) ?? " ")
                        .lineLimit(1)
                } else {
                    MPVCenteredUnderHead(headX: geo.size.width * fraction, width: geo.size.width) {
                        HStack(spacing: 10) {
                            Text(PlayerTransportText.elapsed(model.shownPosition))
                            if model.isPaused {
                                Image(systemName: "pause.circle")
                                    .accessibilityLabel(Text("Paused"))
                            }
                        }
                    }
                }
                if !model.isScrubbing, model.duration > 0 {
                    Text(PlayerTransportText.remaining(position: model.shownPosition, duration: model.duration))
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
        }
        .frame(height: 34)
    }

    private var fraction: Double {
        model.duration > 0 ? min(max(model.shownPosition / model.duration, 0), 1) : 0
    }

    /// Centred over the head, kept inside the bar's ends, its bottom just
    /// above the line.
    @ViewBuilder private var scrubPreview: some View {
        if model.isScrubbing {
            GeometryReader { geo in
                let half = MPVScrubPreview.frameWidth / 2
                let headX = geo.size.width * fraction
                MPVScrubPreview(
                    tile: preview.tile,
                    info: preview.info,
                    time: PlayerTransportText.elapsed(model.shownPosition),
                    ink: Self.ink
                )
                .position(
                    x: min(max(headX, half), max(geo.size.width - half, half)),
                    y: -MPVScrubPreview.height / 2 - 20
                )
            }
        }
    }
}

/// Lays its content out centred on `headX`, nudged inward so it never runs
/// past either end of the bar.
private struct MPVCenteredUnderHead<Content: View>: View {
    let headX: CGFloat
    let width: CGFloat
    @ViewBuilder let content: () -> Content
    @State private var contentWidth: CGFloat = 0

    var body: some View {
        content()
            .fixedSize()
            .background {
                GeometryReader { geo in
                    Color.clear.preference(key: MPVBarContentWidthKey.self, value: geo.size.width)
                }
            }
            .onPreferenceChange(MPVBarContentWidthKey.self) { contentWidth = $0 }
            .offset(x: PlayerTransportText.labelOffset(headX: headX, labelWidth: contentWidth, barWidth: width))
    }
}

private struct MPVBarContentWidthKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

private struct MPVBarContentHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// The progress line: played part filled, chapter starts as small ticks.
private struct MPVProgressTrack: View {
    let fraction: Double
    let ticks: [Double]
    let ink: Color

    private static let height: CGFloat = 8

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(ink.opacity(0.25))
                Capsule().fill(ink)
                    .frame(width: width * min(max(fraction, 0), 1))
                ForEach(ticks, id: \.self) { tick in
                    Rectangle()
                        .fill(Color.black.opacity(0.6))
                        .frame(width: 3, height: Self.height)
                        .offset(x: width * tick - 1.5)
                }
            }
        }
        .frame(height: Self.height)
    }
}
