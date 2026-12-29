import SwiftUI

/// The Play button of a title's page. It holds the width of the widest title
/// it may get, so the buttons after it stay where they are.
struct MobilePlayButton: View {
    let title: String
    var possibleTitles: [String] = []
    /// Never wider than `possibleTitles`, with less room at its sides: a
    /// longer title is drawn a little smaller.
    var isTight = false
    let action: () -> Void
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        // Large text wraps instead of being drawn smaller.
        let isTight = self.isTight && !textSize.isAccessibilitySize
        Button(action: action) {
            Label {
                ZStack {
                    ForEach(possibleTitles, id: \.self) { Text($0).hidden() }
                    if !isTight { Text(title) }
                }
                .overlay {
                    if isTight { Text(title).lineLimit(1).minimumScaleFactor(0.7) }
                }
                // Or "E4" would be wider than "E1".
                .monospacedDigit()
            } icon: {
                Image(systemName: "play.fill")
            }
            .font(MobileTypography.scaled(14, weight: .semibold))
            .wholeUntilLargeText()
            .padding(.horizontal, isTight ? -Self.tightening : 0)
            .onServerTint()
        }
        .buttonStyle(.borderedProminent)
        .layoutPriority(1)
    }

    /// Points taken off each side of a tight button.
    static let tightening: CGFloat = 3

    /// A movie's or an episode's: a row can be behind on what was watched.
    static var possibleItemTitles: [String] { [String(localized: "Play"), String(localized: "Resume")] }

    /// Most series' titles are no wider than these.
    static var possibleSeriesTitles: [String] {
        [String(localized: "Play S\(String(1)):E\(String(1))"), String(localized: "Resume S\(String(1)):E\(String(1))")]
    }

    /// The same for the page of season `number`.
    static func possibleSeasonTitles(number: Int?) -> [String] {
        let season = number ?? 1
        return [String(localized: "Play S\(season)\u{00B7}E\(1)"), String(localized: "Resume S\(season)\u{00B7}E\(1)")]
    }

    /// "Play S1:E1", "Resume" and so on; "Play" until the episode is known.
    /// The numbers go in as text: YouTube seasons are years, "S2,024" otherwise.
    static func title(for item: BaseItemDto?, isSeries: Bool, hasProgress: Bool) -> String {
        if isSeries, let season = item?.parentIndexNumber, let number = item?.indexNumber {
            return hasProgress ? String(localized: "Resume S\(String(season)):E\(String(number))")
                : String(localized: "Play S\(String(season)):E\(String(number))")
        }
        return hasProgress ? String(localized: "Resume") : String(localized: "Play")
    }
}
