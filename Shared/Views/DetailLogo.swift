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
    /// Whether the item carries a tag for this logo. A 404 for it is then a
    /// passing fault (a proxy answering for a server that restarts), and isn't
    /// remembered.
    var isReported = false
    let serverID: String?
    /// The space to hold; an infinite width takes what the page offers.
    let maxSize: CGSize
    /// Nil when the name is on the page anyway: only the space stands in for
    /// the logo then, and VoiceOver passes over the picture.
    let title: String?
    var font: Font = .title
    var color: Color = .primary
    /// How long a logo may take before the name shows. The image session waits
    /// up to two minutes for a server it can't reach.
    var patience: Duration = .seconds(3)

    /// Asks for every logo again, on open pages too: a metadata refresh may
    /// have brought one.
    static func forgetMissing() { MissingLogos.shared.forget() }

    @ObservedObject private var missing = MissingLogos.shared

    /// The title whose logo is late or failed. Kept while it is asked for
    /// again, as every return to the page does.
    @State private var lateID: String?
    /// The title whose logo's space is held.
    @State private var heldID: String?

    var body: some View {
        let isLate = lateID == id
        let isHeld = heldID == id
        let isAsked = url.map { isReported || !missing.urls.contains($0) } ?? false
        // Nothing at all, or a stack would still put its spacing under it.
        if isAsked || isHeld || title != nil {
            logo(isAsked: isAsked, isLate: isLate, isHeld: isHeld)
                .frame(maxWidth: maxSize.width, alignment: .leading)
                // The full item said there is none: the next visit knows.
                .onChange(of: url) { old, new in
                    if let old, new == nil { missing.insert(old) }
                }
        }
    }

    @ViewBuilder
    private func logo(isAsked: Bool, isLate: Bool, isHeld: Bool) -> some View {
        Group {
            if let url, isAsked {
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
                                .accessibilityLabel(title ?? "")
                                .accessibilityAddTraits([.isImage, .isHeader])
                                .accessibilityHidden(title == nil)
                                // A cached logo is drawn at once: `wait` never ran.
                                .onChange(of: id, initial: true) { heldID = id }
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
                .id(missing.round)
            } else {
                ZStack(alignment: .bottomLeading) {
                    name
                    if isHeld { space }
                }
            }
        }
    }

    /// Not held to the logo's height: a long name at a large text size pushes
    /// the page down instead of spilling over it.
    @ViewBuilder private var name: some View {
        if let title {
            Text(title)
                .font(font)
                .foregroundStyle(color)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
        }
    }

    private var space: some View {
        Color.clear.frame(height: maxSize.height)
    }

    /// Ends early when the logo arrives or the page is covered.
    private func wait() async {
        heldID = id
        guard (try? await Task.sleep(for: patience)) != nil else { return }
        lateID = id
    }

    private func failed(_ url: URL, _ error: Error) {
        lateID = id
        // Only the server's own "not found": one that was away may have it.
        guard case ImagePipeline.Error.dataLoadingFailed(let cause) = error,
              case DataLoader.Error.statusCodeUnacceptable(404) = cause else { return }
        if !isReported { missing.insert(url) }
    }
}

/// Logos the server said it doesn't have, not asked for again this session.
@MainActor
private final class MissingLogos: ObservableObject {
    static let shared = MissingLogos()

    @Published private(set) var urls: Set<URL> = []
    /// Goes up with every `forget`, so a logo that failed loads afresh.
    @Published private(set) var round = 0

    func insert(_ url: URL) { urls.insert(url) }

    func forget() {
        urls = []
        round += 1
    }
}
