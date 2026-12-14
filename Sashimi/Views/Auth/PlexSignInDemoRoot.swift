#if DEBUG
import SwiftUI

/// Debug builds only: Sign in with Plex's screens without plex.tv, for a
/// simulator look. `SASHIMI_PLEX_DEMO` = `choice` (first run), `picker`
/// (two canned servers, one shared) or `servers` (Settings › Servers).
struct PlexSignInDemoRoot: View {
    static var screen: String? { ProcessInfo.processInfo.environment["SASHIMI_PLEX_DEMO"] }

    let screen: String

    var body: some View {
        switch screen {
        case "picker":
            PlexSignInFlowView(
                model: PlexServerPickerModel(account: PlexDemoAccount(), session: SessionManager(restoreOnLaunch: false)),
                onCancel: {}, onDone: {}
            )
        case "servers":
            NavigationStack { ServersSettingsView() }
                .background(SashimiTheme.background.ignoresSafeArea())
        default:
            SignInChoiceView()
        }
    }
}

/// A signed-in Plex account with canned servers; never calls plex.tv.
private final class PlexDemoAccount: PlexAccountProviding {
    private let demo = PlexAccount(uuid: "demo", username: "owner", thumb: nil)

    var account: PlexAccount? { demo }
    func token() -> String? { "demo" }
    func adopt(token: String) async -> PlexAccountCheck { .signedIn }
    func revalidate() async -> PlexAccountCheck { .signedIn }
    func signOutLocally() {}

    func servers() async throws -> [PlexServerChoice] {
        [
            PlexServerChoice(id: "demo-1", name: "Home", isOwned: true, sourceTitle: nil, accessToken: "demo", connections: []),
            PlexServerChoice(id: "demo-2", name: "Movies", isOwned: false, sourceTitle: "friend", accessToken: "demo", connections: [])
        ]
    }
}
#endif
