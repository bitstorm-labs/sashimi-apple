import SwiftUI

struct PhoneTabView: View {
    @ObservedObject private var networkMonitor = NetworkMonitor.shared
    @ObservedObject private var downloadManager = DownloadManager.shared
    @ObservedObject private var sessionManager = SessionManager.shared
    @State private var selectedTab: PhoneTab = .home

    private enum PhoneTab: Hashable {
        case home
        case libraries
        case search
        case downloads
        case settings
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            NavigationStack {
                if networkMonitor.isOnline {
                    PhoneHomeView()
                } else {
                    OfflineHomeView()
                }
            }
            .tint(MobileColors.accent)
            .tabItem {
                Label("Home", systemImage: "house")
            }
            .tag(PhoneTab.home)

            // The tabs stay put offline (a tab bar that rearranges itself as
            // the connection comes and goes loses the viewer's place); what
            // needs the server says so instead.
            NavigationStack {
                if networkMonitor.isOnline {
                    PhoneLibrariesTab()
                } else {
                    OfflineUnavailableView(title: String(localized: "Libraries"))
                }
            }
            .tint(MobileColors.accent)
            .tabItem {
                Label("Libraries", systemImage: "folder")
            }
            .tag(PhoneTab.libraries)

            NavigationStack {
                if networkMonitor.isOnline {
                    MobileSearchView()
                } else {
                    OfflineUnavailableView(title: String(localized: "Search"))
                }
            }
            .tint(MobileColors.accent)
            .tabItem {
                Label("Search", systemImage: "magnifyingglass")
            }
            .tag(PhoneTab.search)

            if RailOrder.showsDownloads(
                capabilities: sessionManager.activeCapabilities, hasSavedDownloads: downloadManager.hasSavedDownloads
            ) {
                NavigationStack {
                    DownloadsListView()
                        .navigationTitle("Downloads")
                }
                .tint(MobileColors.accent)
                .tabItem {
                    Label("Downloads", systemImage: "arrow.down.circle")
                }
                // Tab items only render an image and text, so the iPad's progress
                // ring can't live here; the badge carries the active/queued count
                // and disappears at zero.
                .badge(downloadManager.activitySnapshot.activeCount)
                .tag(PhoneTab.downloads)
            }

            NavigationStack {
                MobileSettingsView()
            }
            .tint(MobileColors.accent)
            .tabItem {
                Label("Settings", systemImage: "gearshape")
            }
            .tag(PhoneTab.settings)
        }
        // The chosen tab's name is small text, so the readable accent (#943). The
        // pages inside keep the plain one: white text sits on it.
        .tint(MobileColors.accentText)
        // The iPad's sidebar has always shown these; the phone had nowhere
        // to say "Will download on Wi-Fi".
        .downloadToast {
            selectedTab = .downloads
        }
    }
}
