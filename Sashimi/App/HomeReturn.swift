import Combine
import SwiftUI

/// Where focus was on Home, so coming back from another rail section lands on
/// the same card (#1019). Home itself stays alive under the section
/// (`RailSections`), which keeps the scroll position; focus has to be handed
/// back, because the hidden cards can't hold it.
///
/// Back out of a section returns with nothing focused: the card takes focus at
/// once. Coming back through the rail, focus is the viewer's until they leave
/// the rail; the first card they land on hands it to the remembered one.
@MainActor
final class HomeReturn: ObservableObject {
    struct Card: Hashable {
        let row: String
        let id: String
    }

    /// How often a card that doesn't take focus is asked for: it may have left
    /// Home meanwhile (watched to the end, removed).
    static let maximumTries = 2

    /// The card focused last on Home.
    private(set) var card: Card?
    /// The card with focus now; nil while focus is anywhere else.
    private(set) var focusedCard: Card?
    /// How often a card has got focus.
    private(set) var cardFocuses = 0
    /// Home has a card to focus. A row that is still loading has none.
    var hasCards: Bool { cardsOnScreen > 0 }
    /// Sent when `hasCards` turns true.
    let firstCardAppeared = PassthroughSubject<Void, Never>()
    private var cardsOnScreen = 0
    /// Bumped to make Home focus `card`.
    @Published private(set) var requests = 0
    /// Another section was shown since `card` had focus, and it hasn't got it
    /// back yet.
    private(set) var isPending = false

    /// While a return by Back is due: the only row that may take focus. The
    /// engine picks a card itself as Home comes back, and one in another row
    /// would scroll Home away from where it was left.
    @Published private(set) var onlyRow: String?

    private var isHomeShown = true
    private var railHasFocus = false
    /// A request is out and its outcome isn't known.
    private var isAsking = false
    private var tries = 0

    /// Focus moved on Home. While a return is due, only the remembered card
    /// ends it; the card the engine picks on the way in must not replace it.
    func focusMoved(to newCard: Card?) {
        focusedCard = newCard
        if newCard != nil { cardFocuses += 1 }
        guard isPending else {
            if let newCard { card = newCard }
            return
        }
        if newCard == card {
            isPending = false
            isAsking = false
            onlyRow = nil
        } else {
            askOnceOnHome()
        }
    }

    func cardAppeared() {
        cardsOnScreen += 1
        if cardsOnScreen == 1 { firstCardAppeared.send() }
    }

    func cardDisappeared() {
        cardsOnScreen -= 1
    }

    func leftHome() {
        isHomeShown = false
        isPending = card != nil
        onlyRow = card?.row
        isAsking = false
        tries = 0
    }

    func returnedHome(railHasFocus: Bool) {
        isHomeShown = true
        self.railHasFocus = railHasFocus
        if railHasFocus { onlyRow = nil }
        if isPending, !railHasFocus { ask() }
    }

    /// The rail can also take focus by itself just after Back. The return then
    /// stays due until the viewer leaves the rail.
    func railFocusChanged(_ hasFocus: Bool) {
        railHasFocus = hasFocus
        if hasFocus {
            if isHomeShown { onlyRow = nil }
            isAsking = false
            tries = 0
        } else {
            askOnceOnHome()
        }
    }

    /// The engine has had time to act on `request`. If the card didn't take
    /// focus, ask once more, then settle for where focus is.
    func tryEnded(_ request: Int) {
        guard isPending, isAsking, request == requests else { return }
        isAsking = false
        onlyRow = nil
        if tries < Self.maximumTries {
            ask()
        } else {
            isPending = false
            if let focusedCard { card = focusedCard }
        }
    }

    /// Waits for a card to have focus: while one of the rail's dialogs closes,
    /// nothing has, and the rail is about to get it back.
    private func askOnceOnHome() {
        if isPending, isHomeShown, !railHasFocus, !isAsking, focusedCard != nil { ask() }
    }

    private func ask() {
        isAsking = true
        tries += 1
        requests += 1
    }
}

// MARK: - Home under the other sections

/// The content beside the rail: Home, and the section shown instead of it.
/// Home is hidden rather than removed, so its rows and scroll position are as
/// they were. Hidden, it is disabled, which takes its cards out of the focus
/// engine's reach (HomeView also stops its hero and refreshes, see `isShown`).
///
/// The two are separate children of MainTabView's own ZStack, and each has its
/// own default-focus preference. Don't put them in a stack of their own under
/// one `prefersDefaultFocus`: on Apple TV a section added to such a stack
/// later never joins the focus tree. Right from the rail then found nothing
/// to enter, and the rail's `resetFocus` landed on its Home row instead.
struct RailSections<Home: View, Section: View>: View {
    let showsHome: Bool
    let railHasFocus: Bool
    let homeReturn: HomeReturn
    /// MainTabView's scope, in which the shown content wins default focus.
    let focusScope: Namespace.ID
    let height: CGFloat
    let railWidth: CGFloat
    @ViewBuilder let home: Home
    @ViewBuilder let section: Section

    @ViewBuilder var body: some View {
        home
            .opacity(showsHome ? 1 : 0)
            .disabled(!showsHome)
            .accessibilityHidden(!showsHome)
            .railSectionFrame(height: height)
            .padding(.leading, railWidth)
            .prefersDefaultFocus(showsHome, in: focusScope)
            .onChange(of: showsHome) { _, shows in
                if shows {
                    homeReturn.returnedHome(railHasFocus: railHasFocus)
                } else {
                    homeReturn.leftHome()
                }
            }
            .onChange(of: railHasFocus) { _, hasFocus in
                homeReturn.railFocusChanged(hasFocus)
            }
        if !showsHome {
            section
                .railSectionFrame(height: height)
                .padding(.leading, railWidth)
                .prefersDefaultFocus(true, in: focusScope)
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

private struct HomeCardOwnerKey: EnvironmentKey {
    static var defaultValue: HomeReturn? { nil }
}

private struct HomeRowIDKey: EnvironmentKey {
    static let defaultValue = ""
}

extension EnvironmentValues {
    fileprivate var homeCardFocus: FocusState<HomeReturn.Card?>.Binding? {
        get { self[HomeCardFocusKey.self] }
        set { self[HomeCardFocusKey.self] = newValue }
    }

    fileprivate var homeCardOwner: HomeReturn? {
        get { self[HomeCardOwnerKey.self] }
        set { self[HomeCardOwnerKey.self] = newValue }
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
    @Environment(\.homeCardOwner) private var owner
    @Environment(\.homeRowID) private var row

    func body(content: Content) -> some View {
        if let focus {
            content
                .focused(focus, equals: HomeReturn.Card(row: row, id: id))
                .onAppear { owner?.cardAppeared() }
                .onDisappear { owner?.cardDisappeared() }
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
            .environment(\.homeCardOwner, homeReturn)
            .onChange(of: focused) { _, card in homeReturn.focusMoved(to: card) }
            .onChange(of: homeReturn.requests) { _, request in
                // Next pass: this update is the one that enables the cards.
                DispatchQueue.main.async { focused = homeReturn.card }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { homeReturn.tryEnded(request) }
            }
    }
}
