import NukeUI
import SwiftUI

/// A title's logo at the top of its iPad and Mac page, or `title` as text when
/// the server has none.
struct DetailLogo<Title: View>: View {
    let url: URL
    let serverID: String?
    let maxSize: CGSize
    @ViewBuilder let title: () -> Title

    var body: some View {
        LazyImage(request: SashimiImagePipeline.request(url: url, serverID: serverID)) { state in
            if let image = state.image {
                image
                    .resizable().scaledToFit()
            } else if state.error != nil {
                // A long name shrinks to the logo's space, not to an ellipsis.
                title()
                    .lineLimit(3)
                    .minimumScaleFactor(0.6)
            }
        }
        .frame(maxHeight: maxSize.height)
        .frame(maxWidth: maxSize.width, alignment: .leading)
    }
}
