import NukeUI
import SwiftUI

/// What a channel shows between slots: the station, what is up next and when,
/// with a countdown — the TV break, so every programme can start on the half
/// hour. Covers the picture; the previous programme is over and the next has
/// not begun.
struct UpNextCardView: View {
    let card: PlayerViewModel.UpNext

    #if os(tvOS)
    private let scale: CGFloat = 1
    #else
    private let scale: CGFloat = 0.6
    #endif
    /// Larger with the person's text size, on iPhone and iPad. In percent:
    /// scaled values are rounded to a pixel, and 1 stayed 1 on an iPad until
    /// the accessibility sizes.
    @ScaledMetric(relativeTo: .title) private var textPercent: CGFloat = 100

    private func font(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size * scale * textPercent / 100, weight: weight)
    }

    private func time(_ date: Date) -> String {
        ClockTime.time(date)
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.94).ignoresSafeArea()

            VStack(spacing: 22 * scale) {
                HStack(spacing: 18 * scale) {
                    if let logo = card.logoURL {
                        LazyImage(url: logo) { state in
                            if let image = state.image {
                                image.resizable().aspectRatio(contentMode: .fit)
                            }
                        }
                        .frame(width: 110 * scale, height: 110 * scale)
                    }
                    Text(card.channelName.uppercased())
                        .font(font(40, .heavy))
                        .tracking(2)
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                }

                Text("UP NEXT · \(time(card.startsAt))")
                    .font(font(24, .heavy))
                    .tracking(2)
                    .foregroundStyle(ServerAccent.activeText)
                    .padding(.top, 20 * scale)

                Text(card.title)
                    .font(font(56, .bold))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.6)
                if let detail = card.detail {
                    Text(detail)
                        .font(font(28))
                        .foregroundStyle(.white.opacity(0.75))
                        .lineLimit(1)
                }

                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let left = max(0, Int(card.startsAt.timeIntervalSince(card.clock.time(at: context.date)).rounded(.up)))
                    Text("starts in \(String(format: "%d:%02d", left / 60, left % 60))")
                        .font(font(30, .semibold))
                        .foregroundStyle(.white.opacity(0.85))
                        .monospacedDigit()
                        .padding(.top, 24 * scale)
                }
            }
            .padding(.horizontal, 120 * scale)

            VStack {
                Spacer()
                HStack {
                    Spacer()
                    TimelineView(.periodic(from: .now, by: 30)) { context in
                        Text(time(context.date))
                            .font(font(30, .semibold))
                            .foregroundStyle(.white.opacity(0.7))
                            .monospacedDigit()
                    }
                }
            }
            .padding(.horizontal, 80 * scale)
            .padding(.bottom, 60 * scale)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(SpokenText.breakCard(card))
        .announces(SpokenText.breakCard(card))
        .transition(.opacity)
    }
}
