import SwiftUI

/// One bar per card: done cards full, the current one filling, the rest empty.
struct WrappedProgressBars: View {
    let clock: WrappedStoryClock
    let color: Color
    var layout: WrappedLayout = .phone

    var body: some View {
        HStack(spacing: layout == .tv ? 8 : 4) {
            ForEach(0..<clock.cardCount, id: \.self) { card in
                Capsule()
                    .fill(color.opacity(0.25))
                    .overlay(alignment: .leading) {
                        GeometryReader { bar in
                            Capsule()
                                .fill(color)
                                .frame(width: bar.size.width * clock.fill(for: card))
                        }
                    }
                    .frame(height: layout == .tv ? 6 : 3)
            }
        }
        .accessibilityHidden(true)
    }
}
