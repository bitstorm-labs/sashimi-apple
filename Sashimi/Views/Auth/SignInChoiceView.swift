import SwiftUI

/// The signed-out first screen: Jellyfin or Plex. Each opens its own sign-in,
/// whose Cancel (or Menu) comes back here.
struct SignInChoiceView: View {
    enum Route { case jellyfin, plex }

    @State private var route: Route?
    @FocusState private var focused: Route?
    /// The button last picked, focused again on the way back.
    @State private var lastChoice: Route = .jellyfin

    /// `initialRoute` opens straight on that sign-in (a Jellyfin session that
    /// expired goes back to its form, as before).
    init(initialRoute: Route? = nil) {
        _route = State(initialValue: initialRoute)
    }

    var body: some View {
        switch route {
        case .jellyfin:
            ServerConnectionView(onCancel: { back(to: .jellyfin) })
                .onExitCommand { back(to: .jellyfin) }
        case .plex:
            PlexSignInFlowView(onCancel: { back(to: .plex) }, onDone: {})
        case nil:
            choices
        }
    }

    private var choices: some View {
        VStack(spacing: 60) {
            VStack(spacing: 16) {
                Text("Sashimi")
                    .font(.system(size: 76, weight: .bold))
                Text("Connect to your media server")
                    .font(.headline)
                    .foregroundStyle(.secondary)
            }

            VStack(spacing: 24) {
                Button {
                    route = .jellyfin
                } label: {
                    Text(PlexPickerText.signInWithJellyfin)
                        .frame(width: 520)
                }
                .focused($focused, equals: .jellyfin)

                Button {
                    route = .plex
                } label: {
                    Text(PlexPickerText.signInWithPlex)
                        .frame(width: 520)
                }
                .focused($focused, equals: .plex)
            }
        }
        .padding(80)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(SashimiTheme.background.ignoresSafeArea())
        .defaultFocus($focused, lastChoice)
    }

    /// Back on the choices, with focus on the button that was picked.
    private func back(to choice: Route) {
        lastChoice = choice
        route = nil
    }
}

/// Settings › Servers › Add Server's choice.
enum ServerKindText {
    static let jellyfinServer = String(localized: "Jellyfin server")
    static let plexServer = String(localized: "Plex server")
}
