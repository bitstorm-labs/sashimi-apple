import SwiftUI
import UIKit
import XCTest
@testable import Sashimi

/// #1019: another rail section and back leaves Home where it was.
@MainActor
final class HomeReturnTests: XCTestCase {
    private let card = HomeReturn.Card(row: "cw", id: "e4")
    private let other = HomeReturn.Card(row: "movies", id: "m1")

    // MARK: - When focus goes back

    func testBackFromASectionAsksForTheCardAtOnce() {
        let home = HomeReturn()
        home.focusMoved(to: card)
        home.leftHome()
        home.returnedHome(railHasFocus: false)
        XCTAssertEqual(home.requests, 1)
        XCTAssertEqual(home.card, card)
    }

    /// Roaming the rail over Home must not pull focus out of the rail.
    func testComingBackThroughTheRailWaitsUntilTheRailIsLeft() {
        let home = HomeReturn()
        home.focusMoved(to: card)
        home.leftHome()
        home.returnedHome(railHasFocus: true)
        XCTAssertEqual(home.requests, 0)
        home.railFocusChanged(false)
        home.focusMoved(to: other) // the engine's own pick on the way in
        XCTAssertEqual(home.requests, 1)
        XCTAssertEqual(home.card, card)
        home.focusMoved(to: card)
        XCTAssertFalse(home.isPending)
    }

    /// After Back the rail can win focus over the request: the return stays
    /// due, and is made when the viewer leaves the rail.
    func testTheRailTakingFocusAfterTheRequestDoesNotLoseTheCard() {
        let home = HomeReturn()
        home.focusMoved(to: card)
        home.leftHome()
        home.returnedHome(railHasFocus: false)
        home.railFocusChanged(true)
        home.tryEnded(1)
        XCTAssertTrue(home.isPending)
        XCTAssertEqual(home.requests, 1, "focus is not pulled out of the rail")

        home.railFocusChanged(false)
        home.focusMoved(to: other)
        XCTAssertEqual(home.requests, 2)
        home.focusMoved(to: card)
        XCTAssertFalse(home.isPending)
        XCTAssertEqual(home.card, card)
    }

    /// The card left Home meanwhile: one more try, then focus stays where it is.
    func testACardThatIsGoneIsGivenUpAfterASecondTry() {
        let home = HomeReturn()
        home.focusMoved(to: card)
        home.leftHome()
        home.returnedHome(railHasFocus: false)
        home.focusMoved(to: other)
        home.tryEnded(1)
        XCTAssertEqual(home.requests, 2)
        XCTAssertTrue(home.isPending)
        home.tryEnded(2)
        XCTAssertEqual(home.requests, 2)
        XCTAssertFalse(home.isPending)
        XCTAssertEqual(home.card, other)
    }

    /// Between the server switcher closing and the avatar getting focus back,
    /// neither the rail nor Home has it.
    func testAGapWithNothingFocusedIsNotLeavingTheRail() {
        let home = HomeReturn()
        home.focusMoved(to: card)
        home.leftHome()
        home.returnedHome(railHasFocus: true)
        home.focusMoved(to: nil)
        home.railFocusChanged(false)
        home.railFocusChanged(true)
        XCTAssertEqual(home.requests, 0)
        XCTAssertTrue(home.isPending)
    }

    /// Only the remembered row may take focus on the way back: a card the
    /// engine picks in another row scrolls Home away from where it was.
    func testBackKeepsFocusToTheRememberedRowUntilItLands() {
        let home = HomeReturn()
        home.focusMoved(to: card)
        XCTAssertNil(home.onlyRow)
        home.leftHome()
        XCTAssertEqual(home.onlyRow, card.row, "in force before Home's cards are enabled")
        home.railFocusChanged(false) // Back pressed in the section, not the rail
        home.returnedHome(railHasFocus: false)
        XCTAssertEqual(home.onlyRow, card.row)
        home.focusMoved(to: card)
        XCTAssertNil(home.onlyRow)
    }

    func testTheOtherRowsTakeFocusAgainWhenTheReturnCannotLand() {
        let home = HomeReturn()
        home.focusMoved(to: card)
        home.leftHome()
        home.returnedHome(railHasFocus: false)
        home.tryEnded(1) // the card has gone, and nothing else in its row took focus
        XCTAssertNil(home.onlyRow)

        home.leftHome()
        home.railFocusChanged(true)
        home.returnedHome(railHasFocus: true)
        XCTAssertNil(home.onlyRow, "every row can be entered from the rail")
    }

    func testOpeningTheRailWithoutLeavingHomeChangesNothing() {
        let home = HomeReturn()
        home.focusMoved(to: card)
        home.railFocusChanged(true)
        home.railFocusChanged(false)
        home.focusMoved(to: other)
        XCTAssertEqual(home.requests, 0)
        XCTAssertEqual(home.card, other)
    }

    func testLeavingBeforeAnyCardHadFocusKeepsTheDefault() {
        let home = HomeReturn()
        home.leftHome()
        home.returnedHome(railHasFocus: false)
        XCTAssertEqual(home.requests, 0)
        home.focusMoved(to: other)
        XCTAssertEqual(home.card, other)
    }

    // MARK: - The real Home

    /// Continue Watching with six episodes; library rows give Home its height.
    private func makeHome() async throws -> HomeViewModel {
        let fake = FakeMediaServerClient(kind: .jellyfin, serverURL: URL(string: "https://home.example"), userId: "user-home")
        let decoder = JSONDecoder()
        let episodes = try (1...6).map {
            try decoder.decode(BaseItemDto.self, from: Data("{\"Id\":\"e\($0)\",\"Name\":\"E\($0)\",\"Type\":\"Movie\"}".utf8))
        }
        let libraries = try (1...4).map {
            try decoder.decode(JellyfinLibrary.self, from: Data("{\"Id\":\"l\($0)\",\"Name\":\"Library \($0)\"}".utf8))
        }
        await fake.configure {
            $0.continueWatching = episodes
            $0.libraryViews = libraries
        }
        return HomeViewModel(client: fake)
    }

    private func showHome(rail: HomeHarnessRail, homeReturn: HomeReturn, viewModel: HomeViewModel) throws -> UIWindow {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        window.rootViewController = UIHostingController(
            rootView: HomeHarness(rail: rail, homeReturn: homeReturn, viewModel: viewModel)
                .environmentObject(SessionManager(restoreOnLaunch: false))
        )
        window.makeKeyAndVisible()
        return window
    }

    func testScrollPositionAndFocusedCardAreKept() async throws {
        let settings = HomeScreenSettings.shared
        let savedRows = UserDefaults.standard.data(forKey: "homeScreenRowOrder")
        let savedConfigs = settings.rowConfigs
        UserDefaults.standard.removeObject(forKey: "homeScreenRowOrder")
        settings.rowConfigs = []
        let viewModel = try await makeHome()
        let rail = HomeHarnessRail()
        let homeReturn = HomeReturn()
        let window = try showHome(rail: rail, homeReturn: homeReturn, viewModel: viewModel)
        defer {
            window.rootViewController = nil
            window.isHidden = true
            settings.rowConfigs = savedConfigs
            UserDefaults.standard.set(savedRows, forKey: "homeScreenRowOrder")
        }

        try await wait("Home focuses a Continue Watching card") {
            self.askForFocus(on: homeReturn, in: window)
            return homeReturn.focusedCard?.id.hasPrefix("e") == true
        }
        let row = try XCTUnwrap(homeReturn.focusedCard?.row)
        let rows = try XCTUnwrap(verticalScrollView(in: window), "Home's rows")
        // Focusing the card scrolls Home to fit it: measure once that is over.
        let offset = try await settledOffset(of: rows)

        // As if the viewer had moved along the row before leaving.
        homeReturn.focusMoved(to: HomeReturn.Card(row: row, id: "e3"))
        rail.showsHome = false
        try await wait("focus leaves Home's cards") {
            window.updateFocusIfNeeded()
            return homeReturn.focusedCard == nil
        }

        rail.showsHome = true
        try await wait("focus returns to the card it left") {
            window.updateFocusIfNeeded()
            return homeReturn.focusedCard == HomeReturn.Card(row: row, id: "e3")
        }
        XCTAssertTrue(verticalScrollView(in: window) === rows, "Home was rebuilt")
        let returned = try await settledOffset(of: rows)
        XCTAssertEqual(returned, offset, accuracy: 1)
    }

    /// On an Apple TV a section shown over Home was missing from the focus
    /// tree: Right in the rail couldn't enter it and fell back to the rail.
    func testRightInTheRailEntersTheSectionShownOverHome() async throws {
        let settings = HomeScreenSettings.shared
        let savedRows = UserDefaults.standard.data(forKey: "homeScreenRowOrder")
        let savedConfigs = settings.rowConfigs
        let viewModel = try await makeHome()
        let rail = HomeHarnessRail()
        let homeReturn = HomeReturn()
        let window = try showHome(rail: rail, homeReturn: homeReturn, viewModel: viewModel)
        defer {
            window.rootViewController = nil
            window.isHidden = true
            settings.rowConfigs = savedConfigs
            UserDefaults.standard.set(savedRows, forKey: "homeScreenRowOrder")
        }
        try await wait("Home has focus") {
            self.askForFocus(on: homeReturn, in: window)
            return homeReturn.focusedCard != nil
        }
        rail.showsRail = true
        try await Task.sleep(for: .milliseconds(200))
        rail.railFocusRequests += 1
        try await wait("the rail has focus") {
            window.updateFocusIfNeeded()
            return rail.railHasFocus
        }

        rail.showsHome = false
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertTrue(rail.railHasFocus, "showing a section leaves focus in the rail")
        rail.rightPresses += 1
        try await wait("focus enters the section") {
            window.updateFocusIfNeeded()
            return rail.sectionHasFocus
        }
        XCTAssertFalse(rail.railHasFocus)
    }

    /// Rows Home owns used to reload because Home was rebuilt on every return;
    /// and a Settings change must not reload Home while it can't be seen.
    func testAReturnReloadsRequestsAndSettingsChangesWaitForIt() async throws {
        SeerrStubServer.reset()
        SeerrClient.testURLProtocolClasses = [SeerrStubServer.self]
        defer { SeerrClient.testURLProtocolClasses = [] }
        let session = SeerrSession(defaults: SeerrFixtures.defaults(), credentials: InMemorySeerrCredentials(),
                                   pollInterval: .zero, plexAccount: FakePlexAccount())
        _ = session.setServerAddress(SeerrFixtures.server.absoluteString)
        SeerrStubServer.on("POST", "/api/v1/auth/local", body: SeerrFixtures.user(), headers: ["Set-Cookie": SeerrFixtures.setCookie])
        await session.signInLocal(email: "mom@example.com", password: "pw")
        SeerrStubServer.reset()
        SeerrStubServer.on("GET", "/api/v1/request", body: "{\"results\":[]}")
        func loads() -> Int { SeerrStubServer.requests("GET", "/api/v1/request").count }

        let savedRows = UserDefaults.standard.data(forKey: "homeScreenRowOrder")
        let settings = HomeScreenSettings.shared
        let savedConfigs = settings.rowConfigs
        let viewModel = try await makeHome()
        let rail = HomeHarnessRail()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080))
        window.rootViewController = UIHostingController(
            rootView: HomeHarness(rail: rail, homeReturn: HomeReturn(), viewModel: viewModel, requests: SeerrRequestsModel(session: session))
                .environmentObject(SessionManager(restoreOnLaunch: false))
        )
        window.makeKeyAndVisible()
        defer {
            window.rootViewController = nil
            window.isHidden = true
            settings.needsRefresh = false
            settings.rowConfigs = savedConfigs
            UserDefaults.standard.set(savedRows, forKey: "homeScreenRowOrder")
        }
        try await wait("the first load") { loads() == 1 && viewModel.lastLoadedAt != nil && !viewModel.isLoading }

        rail.showsHome = false
        try await Task.sleep(for: .milliseconds(200))
        let revision = viewModel.contentRevision
        settings.needsRefresh = true
        try await wait("the change is noted") { !settings.needsRefresh }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertNil(viewModel.lastLoadedAt, "stale, so it reloads on the way back")
        XCTAssertEqual(viewModel.contentRevision, revision, "hidden Home does not reload")
        XCTAssertEqual(loads(), 1)

        rail.showsHome = true
        try await wait("requests load again") { loads() == 2 }
        try await wait("Home reloads") { viewModel.lastLoadedAt != nil }
    }

    /// What MainTabView does at launch, and nothing on this screen: with nothing
    /// focused, the engine doesn't always pick a card that has just loaded.
    private func askForFocus(on homeReturn: HomeReturn, in window: UIWindow) {
        if homeReturn.hasCards, homeReturn.focusedCard == nil { window.setNeedsFocusUpdate() }
        window.updateFocusIfNeeded()
    }

    private func wait(_ what: String, until condition: () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("Timed out: \(what)")
    }

    /// The vertical offset once it has stayed put for half a second.
    private func settledOffset(of scroll: UIScrollView) async throws -> CGFloat {
        var last = scroll.contentOffset.y
        var unchanged = 0
        for _ in 0..<100 where unchanged < 10 {
            try await Task.sleep(for: .milliseconds(50))
            unchanged = abs(scroll.contentOffset.y - last) < 0.1 ? unchanged + 1 : 0
            last = scroll.contentOffset.y
        }
        XCTAssertEqual(unchanged, 10, "Home kept scrolling")
        return last
    }

    private func verticalScrollView(in view: UIView) -> UIScrollView? {
        if let scroll = view as? UIScrollView, scroll.contentSize.height > scroll.bounds.height + 1 { return scroll }
        for child in view.subviews {
            if let match = verticalScrollView(in: child) { return match }
        }
        return nil
    }
}

// MARK: - The real Home beside a rail

private final class HomeHarnessRail: ObservableObject {
    @Published var showsHome = true
    /// Off until Home has focus: the rail would take it while Home loads
    /// (MainTabView hands it back once the hero is ready).
    @Published var showsRail = false
    /// Bumped to do what a Right press in the rail does.
    @Published var rightPresses = 0
    @Published var railFocusRequests = 0
    var railHasFocus = false
    var sectionHasFocus = false
}

/// MainTabView's layout: the sections and a rail in one focus scope.
private struct HomeHarness: View {
    @ObservedObject var rail: HomeHarnessRail
    let homeReturn: HomeReturn
    let viewModel: HomeViewModel
    var requests: SeerrRequestsModel?
    @Namespace private var scope
    @Environment(\.resetFocus) private var resetFocus
    @FocusState private var railFocused: Bool
    @FocusState private var sectionFocused: Bool

    var body: some View {
        ZStack(alignment: .topLeading) {
            RailSections(showsHome: rail.showsHome, railHasFocus: false, homeReturn: homeReturn,
                         focusScope: scope, height: 1080, railWidth: 120) {
                HomeView(focusNamespace: scope, isShown: rail.showsHome, homeReturn: homeReturn, seerrRequests: requests, viewModel: viewModel)
            } section: {
                // A library: a scrolling page with no default focus of its own.
                ScrollView {
                    LazyVStack {
                        ForEach(0..<20, id: \.self) { Button("Title \($0)") {}.focused($sectionFocused) }
                    }
                }
            }
            if rail.showsRail {
                Button("Rail") {}
                    .frame(width: 120)
                    .focused($railFocused)
                    .focusSection()
            }
        }
        .focusScope(scope)
        .onChange(of: rail.railFocusRequests) { railFocused = true }
        .onChange(of: rail.rightPresses) { resetFocus(in: scope) }
        .onChange(of: railFocused) { _, focused in rail.railHasFocus = focused }
        .onChange(of: sectionFocused) { _, focused in rail.sectionHasFocus = focused }
    }
}
