import SwiftUI

/// What a sashimi:// deep link (Top Shelf play/display actions) presents over
/// the app. Split out of SashimiApp.swift so ContentView stays within the
/// length the linter allows.
struct TVDeepLinkDestinationView: View {
    let destination: DeepLinkDestination

    var body: some View {
        switch destination {
        case .play(let item, let serverID):
            PlayerView(item: item, serverID: serverID, startFromBeginning: false)
        case .detail(let item):
            TVItemPage(item: item)
        case .library(let library):
            LibraryDetailView(library: LibraryView_Model(from: library))
                .background(SashimiTheme.background.ignoresSafeArea())
                .toastOverlay()
        case .notice:
            EmptyView()
        }
    }
}
