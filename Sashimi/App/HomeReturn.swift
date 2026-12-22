import SwiftUI

/// Where focus was on Home, so coming back from another rail section lands on
/// the same card (#1019). Home itself stays alive under the section
/// (`RailSections`), which keeps the scroll position; focus has to be handed
/// back, because the hidden cards can't hold it.
///
/// Back out of a section returns with nothing focused: the card takes focus at
/// once. Coming back through the rail, focus is the viewer's until they leave
/// the rail, and only then goes to the card.
@MainActor
final class HomeReturn: ObservableObject {
    struct Card: Hashable {
        let row: String
        let id: String
    }

    /// The card focused last on Home.
    private(set) var card: Card?
    /// The card with focus now; nil while focus is anywhere else.
    private(set) var focusedCard: Card?
    /// Bumped to make Home focus `card`.
    @Published private(set) var requests = 0
    /// Another section was shown since `card` had focus.
    private(set) var isPending = false

    /// Focus moved on Home. Not while a return is due: the card the engine
    /// picks on the way in must not replace the one to go back to.
    func focusMoved(to newCard: Card?) {
        focusedCard = newCard
        guard !isPending, let newCard else { return }
        card = newCard
    }

    func leftHome() {
        isPending = card != nil
    }

    func returnedHome(railHasFocus: Bool) {
        if !railHasFocus { requestIfPending() }
    }

    func railLostFocus(onHome: Bool) {
        if onHome { requestIfPending() }
    }

    /// Home has asked for the card's focus: the viewer's moves count again.
    func finished() {
        isPending = false
    }

    private func requestIfPending() {
        if isPending { requests += 1 }
    }
}

// MARK: - Home under the other sections

/// The content beside the rail: Home, and the section shown instead of it.
/// Home is hidden rather than removed, so its rows and scroll position are as
/// they were. Hidden, it is disabled, which takes its cards out of the focus
/// engine's reach (HomeView also stops its hero and refreshes, see `isShown`).
struct RailSections<Home: View, Section: View>: View {
    let showsHome: Bool
    let railHasFocus: Bool
    let homeReturn: HomeReturn
    @ViewBuilder let home: Home
    @ViewBuilder let section: Section

    var body: some View {
        ZStack(alignment: .topLeading) {
            home
                .opacity(showsHome ? 1 : 0)
                .disabled(!showsHome)
                .accessibilityHidden(!showsHome)
            if !showsHome {
                section
            }
        }
        .onChange(of: showsHome) { _, shows in
            if shows {
                homeReturn.returnedHome(railHasFocus: railHasFocus)
            } else {
                homeReturn.leftHome()
            }
        }
        .onChange(of: railHasFocus) { _, hasFocus in
            if !hasFocus { homeReturn.railLostFocus(onHome: showsHome) }
        }
    }
}

/// The section shown over Home; nothing when that is Home itself.
struct RailSectionView: View {
    let selection: MainTabView.NavID
    let libraries: [JellyfinLibrary]
    let focusNamespace: Namespace.ID
    let onHome: () -> Void

    var body: some View {
        switch selection {
        case .home, .avatar:
            EmptyView()
        case .finTV:
            GuideView(onBackAtRoot: onHome, focusNamespace: focusNamespace)
        case .search:
            SearchView(onBackAtRoot: onHome, focusNamespace: focusNamespace)
        case .lists:
            ListsView(onBackAtRoot: onHome, focusNamespace: focusNamespace)
        case .requests:
            RequestsPageView(onBackAtRoot: onHome, focusNamespace: focusNamespace)
        case .dashboard:
            ServerDashboardView()
        case .watchlist:
            WatchlistPageView(onBackAtRoot: onHome, focusNamespace: focusNamespace)
        case .settings:
            SettingsView(onBackAtRoot: onHome, focusNamespace: focusNamespace)
        case .library(let id):
            if let library = libraries.first(where: { $0.id == id }) {
                LibraryDetailView(library: LibraryView_Model(from: library))
                    .id(id)  // rebuild the grid when switching libraries
            }
        }
    }
}

// MARK: - Card focus

private struct HomeCardFocusKey: EnvironmentKey {
    static var defaultValue: FocusState<HomeReturn.Card?>.Binding? { nil }
}

private struct HomeRowIDKey: EnvironmentKey {
    static let defaultValue = ""
}

extension EnvironmentValues {
    fileprivate var homeCardFocus: FocusState<HomeReturn.Card?>.Binding? {
        get { self[HomeCardFocusKey.self] }
        set { self[HomeCardFocusKey.self] = newValue }
    }

    /// The Home row a card sits in: one title can be in several.
    var homeRowID: String {
        get { self[HomeRowIDKey.self] }
        set { self[HomeRowIDKey.self] = newValue }
    }
}

extension View {
    /// On a card's button: lets Home remember it and give it focus back.
    /// Does nothing outside Home's rows.
    func homeCard(_ id: String) -> some View {
        modifier(HomeCard(id: id))
    }

    /// On Home's rows: keeps `homeReturn` up to date and answers its requests.
    func remembersHomeCard(in homeReturn: HomeReturn) -> some View {
        modifier(HomeCardMemory(homeReturn: homeReturn))
    }
}

private struct HomeCard: ViewModifier {
    let id: String
    @Environment(\.homeCardFocus) private var focus
    @Environment(\.homeRowID) private var row

    func body(content: Content) -> some View {
        if let focus {
            content.focused(focus, equals: HomeReturn.Card(row: row, id: id))
        } else {
            content
        }
    }
}

/// Holds the focus state itself, so a move on Home re-evaluates this and not
/// all of HomeView.
private struct HomeCardMemory: ViewModifier {
    @ObservedObject var homeReturn: HomeReturn
    @FocusState private var focused: HomeReturn.Card?

    func body(content: Content) -> some View {
        content
            .environment(\.homeCardFocus, $focused)
            .onChange(of: focused) { _, card in homeReturn.focusMoved(to: card) }
            .onChange(of: homeReturn.requests) { _, _ in
                // Next pass: this update is the one that enables the cards.
                DispatchQueue.main.async {
                    focused = homeReturn.card
                    homeReturn.finished()
                }
            }
    }
}
