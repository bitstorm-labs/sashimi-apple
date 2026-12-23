import NukeUI
import SwiftUI

/// A title's logo at the top of its page, or its name as text when the logo
/// fails or is slow. VoiceOver reads the name either way.
///
/// The logo's space is held from the start, and a logo that comes after the
/// name takes its place there, so nothing below it moves.
struct DetailLogo: View {
    /// The title the logo is of.
    let id: String
    let url: URL
    let serverID: String?
    /// The space to hold; an infinite width takes what the page offers.
    let maxSize: CGSize
    let title: String
    let font: Font
    let color: Color

    /// How long a logo may take before the name shows. The image session waits
    /// up to two minutes for a server it can't reach.
    private static let patience: Duration = .seconds(3)

    /// The logo the page has waited long enough for.
    @State private var slowURL: URL?

    var body: some View {
        let isSlow = slowURL == url
        return LazyImage(request: SashimiImagePipeline.request(url: url, serverID: serverID)) { state in
            ZStack(alignment: .bottomLeading) {
                if isSlow || state.error != nil {
                    // Not held to the logo's height: a long name at a large text
                    // size pushes the page down instead of spilling over it. It
                    // stays, unseen, behind a late logo to keep that height.
                    Text(title)
                        .font(font)
                        .foregroundStyle(color)
                        .fixedSize(horizontal: false, vertical: true)
                        .opacity(state.image == nil ? 1 : 0)
                        .accessibilityHidden(state.image != nil)
                }
                if let image = state.image {
                    // An exact height: under a mere cap, a scroll view lets the
                    // picture's own size through and it spills.
                    image
                        .resizable().scaledToFit()
                        .frame(height: maxSize.height, alignment: .bottomLeading)
                        .accessibilityElement()
                        .accessibilityLabel(title)
                        .accessibilityAddTraits(.isImage)
                } else if isSlow || state.error == nil {
                    Color.clear
                        .frame(height: maxSize.height)
                        .task(id: url) {
                            guard (try? await Task.sleep(for: Self.patience)) != nil else { return }
                            slowURL = url
                        }
                }
            }
        }
        .frame(maxWidth: maxSize.width, alignment: .leading)
    }
}
