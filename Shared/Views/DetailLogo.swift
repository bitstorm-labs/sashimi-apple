import Nuke
import NukeUI
import SwiftUI

/// A title's logo at the top of its page, or its name as text when there is no
/// logo or it is slow. VoiceOver reads the name either way.
///
/// The logo's space is held from the moment it is asked for, whatever comes of
/// it, so nothing below it moves.
struct DetailLogo: View {
    /// The title the logo is of. The wait goes by this, not by the address: the
    /// full item brings the logo's tag, and so a new address for the same logo.
    let id: String
    /// Nil when the title is known to have no logo: the name shows at once.
    let url: URL?
    let serverID: String?
    /// The space to hold; an infinite width takes what the page offers.
    let maxSize: CGSize
    let title: String
    let font: Font
    let color: Color

    /// How long a logo may take before the name shows. The image session waits
    /// up to two minutes for a server it can't reach.
    private static let patience: Duration = .seconds(3)

    /// Logos the server said it doesn't have, not asked for again this session.
    private static var missing: Set<URL> = []

    /// Asks for every logo again: a metadata refresh may have brought one.
    static func forgetMissing() { missing = [] }

    /// The title whose logo is late or failed. Kept while it is asked for
    /// again, as every return to the page does.
    @State private var lateID: String?
    /// The title whose logo's space is held.
    @State private var heldID: String?
    /// Redraws the page without the logo once it is known to be missing.
    @State private var missingURL: URL?

    var body: some View {
        let isLate = lateID == id
        let isHeld = heldID == id
        Group {
            if let url, url != missingURL, !Self.missing.contains(url) {
                LazyImage(request: SashimiImagePipeline.request(url: url, serverID: serverID)) { state in
                    ZStack(alignment: .bottomLeading) {
                        if isLate || state.error != nil {
                            // Stays, unseen, behind a late logo to keep its height.
                            name
                                .opacity(state.image == nil ? 1 : 0)
                                .accessibilityHidden(state.image != nil)
                        }
                        if let image = state.image {
                            // An exact height: under a mere cap, a scroll view lets
                            // the picture's own size through and it spills.
                            image
                                .resizable().scaledToFit()
                                .frame(height: maxSize.height, alignment: .bottomLeading)
                                .accessibilityElement()
                                .accessibilityLabel(title)
                                .accessibilityAddTraits(.isImage)
                        } else {
                            space.task(id: id) { await wait() }
                        }
                        if let error = state.error {
                            Color.clear
                                .frame(width: 0, height: 0)
                                .onAppear { failed(url, error) }
                        }
                    }
                }
            } else {
                ZStack(alignment: .bottomLeading) {
                    name
                    if isHeld { space }
                }
            }
        }
        .frame(maxWidth: maxSize.width, alignment: .leading)
    }

    /// Not held to the logo's height: a long name at a large text size pushes
    /// the page down instead of spilling over it.
    private var name: some View {
        Text(title)
            .font(font)
            .foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var space: some View {
        Color.clear.frame(height: maxSize.height)
    }

    /// Ends early when the logo arrives or the page is covered.
    private func wait() async {
        heldID = id
        guard (try? await Task.sleep(for: Self.patience)) != nil else { return }
        lateID = id
    }

    private func failed(_ url: URL, _ error: Error) {
        lateID = id
        // Only the server's own "not found": one that was away may have it.
        guard case ImagePipeline.Error.dataLoadingFailed(let cause) = error,
              case DataLoader.Error.statusCodeUnacceptable(404) = cause else { return }
        Self.missing.insert(url)
        missingURL = url
    }
}
