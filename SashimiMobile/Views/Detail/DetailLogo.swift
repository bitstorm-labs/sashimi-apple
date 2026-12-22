import NukeUI
import SwiftUI

/// A title's logo at the top of its iPad and Mac page, or its name as text
/// when the server has none. VoiceOver reads the name either way.
struct DetailLogo: View {
    let url: URL
    let serverID: String?
    let maxSize: CGSize
    let title: String
    let font: Font
    let color: Color

    var body: some View {
        LazyImage(request: SashimiImagePipeline.request(url: url, serverID: serverID)) { state in
            if let image = state.image {
                image
                    .resizable().scaledToFit()
                    .frame(maxHeight: maxSize.height)
                    .accessibilityElement()
                    .accessibilityLabel(title)
                    .accessibilityAddTraits(.isImage)
            } else if state.error != nil {
                // Not held to the logo's height: a long name at a large text
                // size pushes the page down instead of spilling over it.
                Text(title)
                    .font(font)
                    .foregroundStyle(color)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: maxSize.width, alignment: .leading)
    }
}
