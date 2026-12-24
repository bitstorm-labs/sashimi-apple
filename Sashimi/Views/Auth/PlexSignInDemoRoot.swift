#if DEBUG
import SwiftUI

/// Debug builds only: Sign in with Plex's screens without plex.tv, for a
/// simulator look. `SASHIMI_PLEX_DEMO` = `choice` (first run), `picker`
/// (two canned servers, one shared), `servers` (Settings › Servers) or
/// `accent` (the accent-tinted pieces; pair with `SASHIMI_ACCENT_DEMO=plex`).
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
        case "accent":
            AccentDemoGallery()
        case "servers":
            NavigationStack { ServersSettingsView() }
                .background(SashimiTheme.background.ignoresSafeArea())
        default:
            SignInChoiceView()
        }
    }
}

/// The accent-tinted pieces side by side: focus ring, progress bar, 4K
/// badge, Skip Intro pill (unfocused and focused), a Retry button, a selected
/// chip, a focused keyboard key and a checkmark.
private struct AccentDemoGallery: View {
    private let segment = MediaSegmentDto(id: "intro", type: .intro, startSeconds: 0, endSeconds: 90)

    var body: some View {
        VStack(alignment: .leading, spacing: 48) {
            Text(ServerAccent.activeKind == .plex ? "Plex server active" : "Jellyfin server active")
                .font(Typography.headline)
                .foregroundStyle(SashimiTheme.textPrimary)
            HStack(spacing: 48) {
                RoundedRectangle(cornerRadius: 12)
                    .fill(SashimiTheme.cardBackground)
                    .frame(width: 320, height: 180)
                    .overlay(alignment: .topLeading) {
                        QualityBadge(label: "4K", fontSize: 19, horizontalPadding: 9, verticalPadding: 4)
                            .padding(12)
                    }
                    .overlay(alignment: .bottom) { SashimiProgressBar(progress: 0.4) }
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(SashimiTheme.focus, lineWidth: 4))
                    .shadow(color: SashimiTheme.focusGlow, radius: 15)
                VStack(alignment: .leading, spacing: 24) {
                    SkipSegmentPill(countdown: SkipSegmentCountdown(segment: segment, current: 40),
                                    accent: SashimiTheme.accent, foreground: SashimiTheme.accentForeground, metrics: .tv)
                    SkipSegmentPill(countdown: SkipSegmentCountdown(segment: segment, current: 40),
                                    accent: SashimiTheme.accent, foreground: SashimiTheme.accentForeground, metrics: .tv)
                        .environment(\.skipPillHighlighted, true)
                }
            }
            HStack(spacing: 48) {
                Label("Try Again", systemImage: "arrow.clockwise")
                    .font(Typography.titleSmall)
                    .foregroundStyle(SashimiTheme.accentForeground)
                    .padding(.horizontal, Spacing.md)
                    .padding(.vertical, Spacing.sm)
                    .background(SashimiTheme.accent)
                    .clipShape(RoundedRectangle(cornerRadius: CornerRadius.medium))
                Text("Tonight")
                    .font(.system(size: 21, weight: .semibold))
                    .foregroundStyle(Color.black)
                    .padding(.horizontal, 22).padding(.vertical, 9)
                    .background(Capsule().fill(SashimiTheme.accent))
                Text("A")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(SashimiTheme.accentForeground)
                    .frame(width: 80, height: 62)
                    .background(SashimiTheme.accent, in: RoundedRectangle(cornerRadius: 10))
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 48))
                    .foregroundStyle(SashimiTheme.accent)
            }
        }
        .padding(80)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(SashimiTheme.background.ignoresSafeArea())
    }
}

/// A signed-in Plex account with canned servers; never calls plex.tv.
private final class PlexDemoAccount: PlexAccountProviding {
    private let demo = PlexAccount(uuid: "demo", username: "owner", thumb: nil)

    var account: PlexAccount? { demo }
    func token() -> String? { "demo" }
    func adopt(token: String, isWanted: @MainActor () -> Bool) async -> PlexAccountCheck { .signedIn }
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
