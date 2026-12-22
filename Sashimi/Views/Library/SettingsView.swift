import SwiftUI

struct SettingsView: View {
    var showSignOut: Bool = true
    var onBackAtRoot: (() -> Void)?
    /// Supplied by the rail so the first settings row can claim default focus
    /// in the shared main scope — without it, pressing Right from the Settings
    /// rail row has no designated target and focus never enters this screen.
    var focusNamespace: Namespace.ID?
    @EnvironmentObject private var sessionManager: SessionManager
    @State private var showingLogoutConfirmation = false
    @State private var navigationPath = NavigationPath()
    @StateObject private var serverPlugins = ServerPluginsViewModel()
    @ObservedObject private var seerr = SeerrSession.shared
    @StateObject private var plexSettings = PlexSettingsModel()
    /// WORK-106. Never synced itself; turning it on syncs straight away.
    @AppStorage(SettingsSyncService.enabledKey) private var settingsSyncEnabled = true

    var body: some View {
        NavigationStack(path: $navigationPath) {
            ZStack {
                SashimiTheme.background.ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 30) {
                        // Settings content with constrained width
                        VStack(spacing: 24) {
                            SettingsOptionRow(
                                icon: "server.rack",
                                title: String(localized: "Servers"),
                                subtitle: String(localized: "Add or switch Jellyfin and Plex servers")
                            ) {
                                navigationPath.append(SettingsDestination.servers)
                            }
                            .defaultFocus(in: focusNamespace)

                            // Sashimi Wrapped, while the year's window is open.
                            TVWrappedSettingsRow()

                            // Which of the plugins Sashimi uses this server
                            // has; admins also see versions and status. Not
                            // on Plex, which has none of them.
                            if sessionManager.activeCapabilities.dashboard {
                                SettingsOptionRow(
                                    icon: "puzzlepiece.extension",
                                    title: String(localized: "Server Plugins"),
                                    subtitle: serverPlugins.subtitle(for: sessionManager)
                                ) {
                                    navigationPath.append(SettingsDestination.serverPlugins)
                                }
                            }

                            // Seerr: connect an account; the requests themselves
                            // are the side menu's Requests page (#845).
                            SettingsOptionRow(
                                icon: "tray.and.arrow.down",
                                title: String(localized: "Requests"),
                                subtitle: seerr.state.user.map { String(localized: "Signed in as \($0.name)") }
                                    ?? String(localized: "Request movies and shows through \(seerr.applicationTitle)")
                            ) {
                                navigationPath.append(SettingsDestination.requests)
                            }

                            // Settings › Plex: the shared Plex account (signed
                            // in) or the Watchlist's Connect Plex. Hidden when
                            // signed out with no Watchlist plugin; needs
                            // nothing from Requests.
                            PlexSettingsRow(model: plexSettings)

                            // Settings sync is stored on a Jellyfin server.
                            if sessionManager.activeCapabilities.settingsSync {
                                SettingsSection(title: String(localized: "General")) {
                                    SettingsToggleRow(title: String(localized: "Sync Settings Across Devices"), isOn: $settingsSyncEnabled)
                                    Text(SettingsSyncService.toggleFooter)
                                        .font(Typography.captionSmall)
                                        .foregroundStyle(SashimiTheme.textTertiary)
                                        .padding(.horizontal, 8)
                                }
                            }

                            SettingsOptionRow(
                                icon: "house",
                                title: String(localized: "Home & Side Menu"),
                                subtitle: String(localized: "Row order, and what the side menu lists")
                            ) {
                                navigationPath.append(SettingsDestination.homeScreen)
                            }

                            SettingsOptionRow(
                                icon: "play.circle",
                                title: String(localized: "Playback"),
                                subtitle: String(localized: "Quality and behavior")
                            ) {
                                navigationPath.append(SettingsDestination.playback)
                            }

                            SettingsOptionRow(
                                icon: "checkmark.shield",
                                title: String(localized: "Security"),
                                subtitle: String(localized: "Certificate settings")
                            ) {
                                navigationPath.append(SettingsDestination.certificates)
                            }

                            // About section
                            VStack(spacing: 12) {
                                SettingsInfoRow(label: String(localized: "Version"), value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? String(localized: "Unknown"))
                                SettingsInfoRow(label: String(localized: "Build"), value: Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? String(localized: "Unknown"))
                            }
                            .padding(.top, 20)

                            SettingsNavigationRow(title: String(localized: "Licenses")) {
                                LicensesView()
                            }
                            .padding(.top, 8)

                            if showSignOut {
                                SettingsSignOutButton {
                                    showingLogoutConfirmation = true
                                }
                                .padding(.top, 20)
                            }
                        }
                        .frame(maxWidth: 800)
                        .padding(.horizontal, 80)
                        .padding(.top, 40)
                        .padding(.bottom, 60)
                    }
                }
            }
            .navigationDestination(for: SettingsDestination.self) { destination in
                switch destination {
                case .servers:
                    ServersSettingsView()
                case .homeScreen:
                    HomeScreenSettingsView()
                case .playback:
                    PlaybackSettingsView()
                case .certificates:
                    CertificateSettingsView()
                case .serverPlugins:
                    ServerPluginsView(model: serverPlugins)
                case .requests:
                    RequestsSettingsView()
                }
            }
        }
        // Read once when Settings opens (and again on a server switch) for
        // the row's subtitle; the screen itself only adds Refresh.
        .task(id: ServerPluginsViewModel.key(for: sessionManager)) {
            await serverPlugins.loadIfNeeded(for: sessionManager)
        }
        .task(id: ServerPluginsViewModel.key(for: sessionManager)) {
            await plexSettings.load()
        }
        .confirmationDialog(
            "Sign Out",
            isPresented: $showingLogoutConfirmation,
            titleVisibility: .visible
        ) {
            Button("Sign Out", role: .destructive) {
                sessionManager.logout()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Are you sure you want to sign out?")
        }
        .onExitCommand {
            if !navigationPath.isEmpty {
                navigationPath.removeLast()
            } else {
                onBackAtRoot?()
            }
        }
    }
}

enum SettingsDestination: Hashable {
    case servers
    case homeScreen
    case playback
    case certificates
    case serverPlugins
    case requests
}

struct SettingsSignOutButton: View {
    let action: () -> Void
    @FocusState private var isFocused: Bool

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: "rectangle.portrait.and.arrow.right")
                    .font(Typography.titleSmall)
                Text("Sign Out")
                    .font(Typography.titleSmall)
            }
            .foregroundStyle(isFocused ? .white : .red.opacity(0.9))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 20)
            .background(
                RoundedRectangle(cornerRadius: 16)
                    .fill(isFocused ? Color.red : Color.red.opacity(0.15))
            )
            .scaleEffect(isFocused ? 1.02 : 1.0)
            .animation(.spring(response: 0.3, dampingFraction: 0.7), value: isFocused)
        }
        .buttonStyle(PlainNoHighlightButtonStyle())
        .focused($isFocused)
    }
}

private extension View {
    /// Claims default focus only when the rail supplies its shared namespace,
    /// so the rightward beam from the Settings rail row lands here. Callers
    /// without a namespace (previews) are untouched.
    @ViewBuilder
    func defaultFocus(in namespace: Namespace.ID?) -> some View {
        if let namespace {
            prefersDefaultFocus(true, in: namespace)
        } else {
            self
        }
    }
}

#Preview {
    SettingsView()
        .environmentObject(SessionManager.shared)
}
