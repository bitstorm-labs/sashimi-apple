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
    @Published var use24Hour = false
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

/// The bottom of mockup 1: title (and episode line), "Ends at", the progress
/// bar with chapter ticks, elapsed on the left and time left on the right.
/// While scrubbing (mockup 2) the title lines give way to `MPVScrubPreview`
/// above the head and the chapter label under the bar. It draws only; presses and swipes go to
/// `MPVPlayerViewController`.
struct MPVTransportBar: View {
    @ObservedObject var model: MPVTransportModel
    @ObservedObject var preview: MPVTrickplayLoader

    private static let ink = Color(red: 0xF1 / 255, green: 0xEF / 255, blue: 0xE8 / 255)
    /// From the safe area's bottom to the time line's bottom.
    static let contentBottomPadding: CGFloat = 60
    /// Title, subtitle, "Ends at", progress and time lines at their usual
    /// sizes; stands in until layout has measured the real height.
    static let estimatedContentHeight: CGFloat = 190

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            ZStack(alignment: .bottom) {
                LinearGradient(colors: [.clear, .black.opacity(0.75)], startPoint: .top, endPoint: .bottom)
                    .frame(height: 420)
                content
                    .background {
                        GeometryReader { geo in
                            Color.clear.preference(key: MPVBarContentHeightKey.self, value: geo.size.height)
                        }
                    }
                    .onPreferenceChange(MPVBarContentHeightKey.self) { model.reportContentHeight($0) }
                    .padding(.horizontal, 90)
                    .padding(.bottom, Self.contentBottomPadding)
            }
        }
        .foregroundStyle(Self.ink)
        .opacity(model.isVisible ? 1 : 0)
        .animation(.easeInOut(duration: 0.25), value: model.isVisible)
        .allowsHitTesting(false)
        .accessibilityHidden(!model.isVisible)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            titleLines
                .opacity(model.isScrubbing ? 0 : 1)
            MPVProgressTrack(
                fraction: fraction,
                ticks: MPVTransportText.chapterFractions(model.chapters, duration: model.duration),
                ink: Self.ink
            )
            .overlay(alignment: .topLeading) { scrubPreview }
            .padding(.top, 18)
            belowBar
                .font(.system(size: 26, weight: .medium).monospacedDigit())
                .padding(.top, 10)
        }
    }

    /// Elapsed and time left; while scrubbing (mockup 2) the chapter label
    /// instead, as the head's time is already above the head.
    private var belowBar: some View {
        HStack {
            if model.isScrubbing {
                Text(MPVTransportText.chapterLabel(at: model.shownPosition, chapters: model.chapters) ?? " ")
                    .lineLimit(1)
            } else {
                Text(MPVTransportText.elapsed(model.shownPosition))
            }
            Spacer()
            if !model.isScrubbing, model.duration > 0 {
                Text(MPVTransportText.remaining(position: model.shownPosition, duration: model.duration))
            }
        }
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
                    time: MPVTransportText.elapsed(model.shownPosition),
                    ink: Self.ink
                )
                .position(
                    x: min(max(headX, half), max(geo.size.width - half, half)),
                    y: -MPVScrubPreview.height / 2 - 20
                )
            }
        }
    }

    @ViewBuilder private var titleLines: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let item = model.item {
                let lines = MPVTransportText.titleLines(for: item)
                Text(lines.title)
                    .font(.system(size: 38, weight: .semibold))
                    .lineLimit(1)
                if let subtitle = lines.subtitle {
                    Text(subtitle)
                        .font(.system(size: 28, weight: .medium))
                        .lineLimit(1)
                        .padding(.top, 4)
                }
            }
            if model.duration > 0 {
                Text(MPVTransportText.endsAt(
                    now: model.now, position: model.shownPosition, duration: model.duration,
                    rate: model.rate, use24Hour: model.use24Hour
                ))
                .font(.system(size: 26, weight: .medium))
                .opacity(0.7)
                .padding(.top, 6)
            }
        }
    }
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

    private static let height: CGFloat = 10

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
