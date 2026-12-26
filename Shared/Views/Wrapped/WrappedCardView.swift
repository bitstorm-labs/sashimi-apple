import SwiftUI
import UIKit

/// `.phone` is a portrait column (iPhone, and centred on iPad and Mac);
/// `.tv` is landscape for 1920×1080.
enum WrappedLayout {
    case phone, tv
}

/// The lines a card shows that depend on which data the year has. Kept out of
/// the view so the omission rules are testable.
enum WrappedCardText {
    struct Tile: Equatable {
        let title: String
        let value: String
    }

    /// Card 7's lines under the viewer label, each omitted when its data is missing.
    static func habitLines(for wrapped: Wrapped, locale: Locale = .current) -> [String] {
        var lines: [String] = []
        if let hour = wrapped.peakHour {
            lines.append(String(localized: "Most often at \(WrappedFormat.hourOfDay(hour, locale: locale))"))
        }
        if let day = wrapped.biggestDay.flatMap({ WrappedFormat.biggestDay($0, locale: locale) }) {
            lines.append(String(localized: "Biggest day: \(day)"))
        }
        if WrappedPolicy.showsStreak(wrapped) {
            lines.append(String(localized: "Longest streak: \(WrappedFormat.streak(wrapped.longestStreakDays, locale: locale))"))
        }
        return lines
    }

    /// The whole card for VoiceOver, and where it is in the story (#943).
    static func spoken(_ card: WrappedCard, wrapped: Wrapped, position: Int, of count: Int) -> String {
        var parts: [String?]
        switch card {
        case .intro:
            parts = [String(localized: "Sashimi Wrapped"), WrappedFormat.introTitle(year: wrapped.year),
                     wrapped.since.flatMap { WrappedFormat.since($0) }]
        case .time:
            parts = [String(localized: "Time watched"), WrappedFormat.hours(wrapped.totalSeconds), WrappedFormat.daysLine(wrapped.totalSeconds)]
        case .count:
            parts = [String(localized: "What you watched"), WrappedFormat.counts(episodes: wrapped.episodes, movies: wrapped.movies)]
        case .showOfYear:
            parts = [String(localized: "Show of the year"), wrapped.showOfYear?.name,
                     wrapped.showOfYear.map { WrappedFormat.showDetail(seconds: $0.seconds, episodes: $0.episodes) }]
        case .topShows:
            parts = [String(localized: "Your top shows")] + wrapped.topShows.prefix(5).enumerated().map {
                "\($0.offset + 1), \($0.element.name), \(WrappedFormat.shortHours($0.element.seconds))"
            }
        case .movieOfYear:
            parts = [String(localized: "Movie of the year"), wrapped.movieOfYear?.name, wrapped.movieOfYear.map { WrappedFormat.plays($0.plays) },
                     wrapped.topGenre.flatMap { $0.isEmpty ? nil : String(localized: "Top genre: \($0)") }]
        case .habits:
            parts = [String(localized: "Your viewing habits"), wrapped.viewer?.label] + habitLines(for: wrapped)
        case .summary:
            parts = [String(localized: "Your \(String(wrapped.year)) on Sashimi")] + summaryTiles(for: wrapped).map { "\($0.title): \($0.value)" }
        }
        parts.append(String(localized: "Item \(position) of \(count)"))
        return parts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ". ")
    }

    /// Card 8's tiles; a tile without data is omitted.
    static func summaryTiles(for wrapped: Wrapped, locale: Locale = .current) -> [Tile] {
        func number(_ value: Int) -> String { value.formatted(.number.locale(locale)) }
        var tiles: [Tile] = []
        if wrapped.totalSeconds > 0 {
            tiles.append(Tile(title: String(localized: "Hours"), value: number(Int((Double(wrapped.totalSeconds) / 3600).rounded()))))
        }
        if wrapped.episodes > 0 { tiles.append(Tile(title: String(localized: "Episodes"), value: number(wrapped.episodes))) }
        if wrapped.movies > 0 { tiles.append(Tile(title: String(localized: "Movies"), value: number(wrapped.movies))) }
        if let show = wrapped.showOfYear { tiles.append(Tile(title: String(localized: "Show of the year"), value: show.name)) }
        if let genre = wrapped.topGenre, !genre.isEmpty { tiles.append(Tile(title: String(localized: "Top genre"), value: genre)) }
        if let viewer = wrapped.viewer { tiles.append(Tile(title: String(localized: "Viewer type"), value: viewer.label)) }
        return tiles
    }
}

extension EnvironmentValues {
    /// Off for `ImageRenderer`, which draws before any entrance animation runs.
    @Entry var wrappedAnimatesEntrance = true
}

/// One Wrapped card. Draws only what it is given: posters are loaded by the
/// host and keyed by item id, so `ImageRenderer` can draw a card too.
struct WrappedCardView: View {
    let card: WrappedCard
    let wrapped: Wrapped
    let theme: WrappedThemeColors
    let posters: [String: UIImage]
    let layout: WrappedLayout
    /// Follows the text size on iPhone, iPad and Mac; Apple TV has none (#943).
    @ScaledMetric(relativeTo: .body) private var chosenScale: CGFloat = 1
    /// Grows with the chosen text size; smaller sizes leave the cards as they are.
    private var textScale: CGFloat { max(chosenScale, 1) }

    init(card: WrappedCard, wrapped: Wrapped, theme: WrappedThemeColors,
         posters: [String: UIImage], layout: WrappedLayout) {
        self.card = card
        self.wrapped = wrapped
        self.theme = theme
        self.posters = posters
        self.layout = layout
    }

    private var isTV: Bool { layout == .tv }

    var body: some View {
        content
            .foregroundStyle(Color(theme.text))
            .frame(maxWidth: isTV ? .infinity : 500, maxHeight: .infinity, alignment: .leading)
            .padding(.horizontal, isTV ? 80 : 28)
            .padding(.top, isTV ? 140 : 72)
            .padding(.bottom, isTV ? 80 : 40)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private var content: some View {
        switch card {
        case .intro: intro
        case .time: time
        case .count: count
        case .showOfYear: showOfYear
        case .topShows: topShows
        case .movieOfYear: movieOfYear
        case .habits: habits
        case .summary: summary
        }
    }

    // MARK: - Type

    private func label(_ text: String) -> some View {
        Text(text)
            .font(.system(size: isTV ? 32 : 15 * textScale, weight: .semibold))
            .foregroundStyle(Color(theme.secondary))
    }

    private func big(_ text: String, size: CGFloat = 56) -> some View {
        Text(text)
            // Big already: at most a fifth larger, so that long names fit.
            .font(.system(size: isTV ? size * 1.7 : size * min(textScale, 1.2), weight: .heavy))
            .lineLimit(3)
            .minimumScaleFactor(0.5)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func line(_ text: String) -> some View {
        Text(text)
            .font(.system(size: isTV ? 38 : 20 * textScale, weight: .medium))
            .foregroundStyle(Color(theme.secondary))
            .lineLimit(textScale > 1.3 ? 3 : 2)
    }

    private func column(spacing: CGFloat = 14, @ViewBuilder _ rows: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: isTV ? spacing * 1.6 : spacing) {
            Spacer(minLength: 0)
            rows()
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Cards 1–3

    private var intro: some View {
        column {
            label(String(localized: "Sashimi Wrapped")).wrappedEntrance(0)
            big(WrappedFormat.introTitle(year: wrapped.year), size: 52).wrappedEntrance(1)
            if let since = wrapped.since.flatMap({ WrappedFormat.since($0) }) {
                line(since).wrappedEntrance(2)
            }
        }
    }

    private var time: some View {
        column {
            label(String(localized: "Time watched")).wrappedEntrance(0)
            big(WrappedFormat.hours(wrapped.totalSeconds), size: 64).wrappedEntrance(1)
            if let days = WrappedFormat.daysLine(wrapped.totalSeconds) {
                line(days).wrappedEntrance(2)
            }
        }
    }

    private var count: some View {
        column {
            label(String(localized: "What you watched")).wrappedEntrance(0)
            big(WrappedFormat.counts(episodes: wrapped.episodes, movies: wrapped.movies), size: 48).wrappedEntrance(1)
        }
    }

    // MARK: - Cards 4 and 6: poster cards

    @ViewBuilder
    private var showOfYear: some View {
        if let show = wrapped.showOfYear {
            posterCard(label: String(localized: "Show of the year"), id: show.id, name: show.name,
                       lines: [WrappedFormat.showDetail(seconds: show.seconds, episodes: show.episodes)])
        }
    }

    @ViewBuilder
    private var movieOfYear: some View {
        if let movie = wrapped.movieOfYear {
            let genre = wrapped.topGenre.flatMap { $0.isEmpty ? nil : String(localized: "Top genre: \($0)") }
            posterCard(label: String(localized: "Movie of the year"), id: movie.id, name: movie.name,
                       lines: [WrappedFormat.plays(movie.plays)] + [genre].compactMap { $0 })
        }
    }

    @ViewBuilder
    private func posterCard(label title: String, id: String?, name: String, lines: [String]) -> some View {
        let poster = WrappedPosterView(id: id, name: name, posters: posters, cornerRadius: isTV ? 20 : 12)
            .shadow(color: .black.opacity(0.35), radius: 16, y: 8)
        if isTV {
            HStack(spacing: 72) {
                poster
                    .frame(maxHeight: 760)
                    .wrappedEntrance(1)
                column(spacing: 16) {
                    label(title).wrappedEntrance(0)
                    big(name, size: 40).wrappedEntrance(2)
                    ForEach(Array(lines.enumerated()), id: \.offset) { offset, text in
                        line(text).wrappedEntrance(3 + offset)
                    }
                }
            }
        } else {
            column {
                label(title).wrappedEntrance(0)
                poster
                    .frame(maxHeight: 320)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .wrappedEntrance(1)
                big(name, size: 32).wrappedEntrance(2)
                ForEach(Array(lines.enumerated()), id: \.offset) { offset, text in
                    line(text).wrappedEntrance(3 + offset)
                }
            }
        }
    }

    // MARK: - Card 5

    private var topShows: some View {
        column(spacing: 18) {
            label(String(localized: "Your top shows")).wrappedEntrance(0)
            ForEach(Array(wrapped.topShows.prefix(5).enumerated()), id: \.offset) { rank, show in
                HStack(spacing: isTV ? 28 : 14) {
                    Text("\(rank + 1)")
                        .font(.system(size: isTV ? 44 : 26, weight: .heavy))
                        .monospacedDigit()
                        .frame(width: isTV ? 48 : 26, alignment: .leading)
                    WrappedPosterView(id: show.id, name: show.name, posters: posters,
                                      cornerRadius: isTV ? 10 : 6, compact: true)
                        .frame(height: isTV ? 120 : 64)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(show.name)
                            .font(.system(size: isTV ? 36 : 18 * textScale, weight: .semibold))
                            .lineLimit(2)
                        Text(WrappedFormat.shortHours(show.seconds))
                            .font(.system(size: isTV ? 28 : 14 * textScale, weight: .medium))
                            .foregroundStyle(Color(theme.secondary))
                    }
                    Spacer(minLength: 0)
                }
                .wrappedEntrance(rank + 1)
            }
        }
    }

    // MARK: - Cards 7 and 8

    private var habits: some View {
        column {
            label(String(localized: "Your viewing habits")).wrappedEntrance(0)
            if let viewer = wrapped.viewer {
                big(viewer.label, size: 56).wrappedEntrance(1)
            }
            ForEach(Array(WrappedCardText.habitLines(for: wrapped).enumerated()), id: \.offset) { offset, text in
                line(text).wrappedEntrance(2 + offset)
            }
        }
    }

    private var summary: some View {
        let tiles = WrappedCardText.summaryTiles(for: wrapped)
        let perRow = isTV ? 3 : 2
        let rows = stride(from: 0, to: tiles.count, by: perRow).map { Array(tiles[$0..<min($0 + perRow, tiles.count)]) }
        return column(spacing: 24) {
            label(String(localized: "Your \(String(wrapped.year)) on Sashimi")).wrappedEntrance(0)
            Grid(alignment: .topLeading, horizontalSpacing: isTV ? 64 : 20, verticalSpacing: isTV ? 40 : 22) {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    GridRow {
                        ForEach(row, id: \.title) { tile in
                            summaryTile(tile)
                        }
                    }
                }
            }
            .wrappedEntrance(1)
        }
    }

    private func summaryTile(_ tile: WrappedCardText.Tile) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            label(tile.title)
            Text(tile.value)
                .font(.system(size: isTV ? 44 : 22 * min(textScale, 1.4), weight: .bold))
                .lineLimit(2)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Entrance

/// Fades and lifts content 16 pt into place, staggered by step. Under Reduce
/// Motion it only fades.
private struct WrappedEntrance: ViewModifier {
    let step: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.wrappedAnimatesEntrance) private var animates
    @State private var shown = false

    func body(content: Content) -> some View {
        let visible = shown || !animates
        content
            .opacity(visible ? 1 : 0)
            .offset(y: visible || reduceMotion ? 0 : 16)
            .onAppear {
                guard animates else { return }
                let animation: SwiftUI.Animation = reduceMotion
                    ? .easeOut(duration: 0.2)
                    : .easeOut(duration: 0.5).delay(0.12 * Double(step))
                withAnimation(animation) { shown = true }
            }
    }
}

private extension View {
    func wrappedEntrance(_ step: Int) -> some View {
        modifier(WrappedEntrance(step: step))
    }
}
