import SwiftUI

/// The Play button of a title's page. It holds the width of the title to come,
/// so the buttons after it stay where they are.
struct MobilePlayButton: View {
    let title: String
    var expectedTitle: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label {
                ZStack {
                    if let expectedTitle { Text(expectedTitle).hidden() }
                    Text(title)
                }
            } icon: {
                Image(systemName: "play.fill")
            }
            .font(MobileTypography.scaled(14, weight: .semibold))
            .fixedSize()
            .onServerTint()
        }
        .buttonStyle(.borderedProminent)
        .layoutPriority(1)
    }

    /// Most series' titles are this wide.
    static var expectedSeriesTitle: String { String(localized: "Play S\(String(1)):E\(String(1))") }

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
