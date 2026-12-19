import SwiftUI

/// Which sign-in to open.
enum MobileSignInRoute: Hashable {
    case jellyfin, plex
}

/// What the signed-out app and the re-auth sheet open on: a saved server that
/// needs signing in again gets its own kind of sign-in, never the Jellyfin
/// form for a Plex server; otherwise the choice of Jellyfin or Plex.
enum MobileSignInStart: Equatable {
    case choice(initialRoute: MobileSignInRoute?)
    case reauth(ServerConfig, MobileSignInRoute)

    static func resolve(reauthServer: ServerConfig?, sessionExpired: Bool) -> MobileSignInStart {
        if let reauthServer { return .reauth(reauthServer, route(for: reauthServer)) }
        // An expired Jellyfin session opens on its form, as before.
        return .choice(initialRoute: sessionExpired ? .jellyfin : nil)
    }

    static func route(for server: ServerConfig) -> MobileSignInRoute {
        server.kind == .plex ? .plex : .jellyfin
    }
}

/// The signed-out app.
struct MobileSignedOutRoot: View {
    @EnvironmentObject private var sessionManager: SessionManager

    var body: some View {
        switch MobileSignInStart.resolve(
            reauthServer: sessionManager.reauthServer, sessionExpired: sessionManager.logoutReason == .sessionExpired
        ) {
        case .choice(let route):
            MobileSignInChoiceView(initialRoute: route)
        case .reauth(let server, .jellyfin):
            NavigationStack {
                MobileAuthView(prefillServerURL: server.url, prefillUsername: server.username)
            }
            .id(server.id)
        case .reauth(let server, .plex):
            NavigationStack {
                MobilePlexSignInView(reauthServer: server, onCancel: { sessionManager.reauthServer = nil })
            }
            .id(server.id)
        }
    }
}

/// The first screen: Jellyfin or Plex. Each opens its own sign-in, whose Back
/// or Cancel comes back here.
struct MobileSignInChoiceView: View {
    @State private var path: [MobileSignInRoute]

    init(initialRoute: MobileSignInRoute? = nil) {
        _path = State(initialValue: initialRoute.map { [$0] } ?? [])
    }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(spacing: MobileSpacing.xxl) {
                    VStack(spacing: MobileSpacing.xs) {
                        Image("Logo")
                            .resizable()
                            .scaledToFill()
                            .frame(width: 220, height: 170)
                            .clipped()
                            .accessibilityHidden(true)
                        Text("Sashimi")
                            .font(.largeTitle.bold())
                            .foregroundStyle(MobileColors.textPrimary)
                        Text("Connect to your media server")
                            .foregroundStyle(MobileColors.textSecondary)
                    }
                    VStack(spacing: MobileSpacing.sm) {
                        button(PlexPickerText.signInWithJellyfin, kind: .jellyfin, route: .jellyfin)
                        button(PlexPickerText.signInWithPlex, kind: .plex, route: .plex)
                    }
                }
                .frame(maxWidth: 400)
                .padding(MobileSpacing.xl)
                .containerRelativeFrame([.horizontal, .vertical]) { length, axis in
                    axis == .vertical ? max(length, 480) : length
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .background(MobileColors.background.ignoresSafeArea())
            .navigationDestination(for: MobileSignInRoute.self) { route in
                switch route {
                case .jellyfin: MobileAuthView()
                case .plex: MobilePlexSignInView(onCancel: { path = [] }, onDone: { path = [] })
                }
            }
        }
    }

    private func button(_ title: String, kind: ServerKind, route: MobileSignInRoute) -> some View {
        Button {
            path = [route]
        } label: {
            Text(title)
                .font(.headline)
                .foregroundStyle(ServerAccent.foreground(for: kind))
                .frame(maxWidth: .infinity, minHeight: 50)
                .background(ServerAccent.color(for: kind), in: RoundedRectangle(cornerRadius: MobileCornerRadius.large))
        }
        .buttonStyle(.plain)
    }
}

/// Add Server: Jellyfin or Plex, then that sign-in. Dismisses once the server
/// list grows.
struct MobileAddServerSheet: View {
    @ObservedObject private var sessionManager = SessionManager.shared
    @Environment(\.dismiss) private var dismiss
    @State private var initialCount = 0
    @State private var path: [MobileSignInRoute] = []

    var body: some View {
        NavigationStack(path: $path) {
            Form {
                Section("What kind of server?") {
                    row("Jellyfin server", detail: "Enter its address and sign in", route: .jellyfin)
                    row("Plex server", detail: "Sign in with your Plex account", route: .plex)
                }
            }
            .navigationTitle("Add Server")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .navigationDestination(for: MobileSignInRoute.self) { route in
                switch route {
                case .jellyfin:
                    // onComplete as well as the server count: signing in to
                    // a server already saved adds nothing to count.
                    MobileAuthView(onCancel: { dismiss() }, onComplete: { dismiss() })
                        .navigationBarTitleDisplayMode(.inline)
                case .plex:
                    MobilePlexSignInView(onCancel: { path = [] }, onDone: { dismiss() })
                }
            }
        }
        .onAppear { initialCount = sessionManager.servers.count }
        .onChange(of: sessionManager.servers.count) { _, newCount in
            if newCount > initialCount { dismiss() }
        }
        .onDisappear {
            // The probe repointed the shared client at the candidate server;
            // re-point it at whatever server is active now so the session works.
            Task { await sessionManager.restoreActiveClient() }
        }
    }

    private func row(_ title: LocalizedStringKey, detail: LocalizedStringKey, route: MobileSignInRoute) -> some View {
        NavigationLink(value: route) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// A saved server whose session expired, picked in the switcher.
struct MobileReauthSheet: View {
    let server: ServerConfig
    @EnvironmentObject private var sessionManager: SessionManager

    var body: some View {
        NavigationStack {
            switch MobileSignInStart.route(for: server) {
            case .plex:
                MobilePlexSignInView(reauthServer: server, onCancel: finish, onDone: finish)
            case .jellyfin:
                MobileAuthView(
                    onCancel: finish,
                    onComplete: finish,
                    prefillServerURL: server.url,
                    prefillUsername: server.username
                )
                .navigationBarTitleDisplayMode(.inline)
                .onDisappear {
                    Task { await sessionManager.restoreActiveClient() }
                }
            }
        }
    }

    private func finish() { sessionManager.reauthServer = nil }
}
