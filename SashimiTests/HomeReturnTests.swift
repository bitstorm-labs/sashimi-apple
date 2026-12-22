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
        home.focusMoved(to: other) // the engine's own pick on the way in
        home.railLostFocus(onHome: true)
        XCTAssertEqual(home.requests, 1)
        XCTAssertEqual(home.card, card)
    }

    func testOpeningTheRailWithoutLeavingHomeChangesNothing() {
        let home = HomeReturn()
        home.focusMoved(to: card)
        home.railLostFocus(onHome: true)
        XCTAssertEqual(home.requests, 0)
    }

    func testLeavingBeforeAnyCardHadFocusKeepsTheDefault() {
        let home = HomeReturn()
        home.leftHome()
        home.returnedHome(railHasFocus: false)
        XCTAssertEqual(home.requests, 0)
        home.focusMoved(to: other)
        XCTAssertEqual(home.card, other)
    }

    func testTheViewersMovesCountAgainAfterTheReturn() {
        let home = HomeReturn()
        home.focusMoved(to: card)
        home.leftHome()
        home.returnedHome(railHasFocus: false)
        home.finished()
        home.focusMoved(to: other)
        XCTAssertEqual(home.card, other)
    }

    // MARK: - The real Home

    private final class Rail: ObservableObject {
        @Published var showsHome = true
    }

    private struct Harness: View {
        @ObservedObject var rail: Rail
        let homeReturn: HomeReturn
        let viewModel: HomeViewModel
        @Namespace private var scope

        var body: some View {
            RailSections(showsHome: rail.showsHome, railHasFocus: false, homeReturn: homeReturn) {
                HomeView(focusNamespace: scope, isShown: rail.showsHome, homeReturn: homeReturn, viewModel: viewModel)
            } section: {
                Button("Section") {}
            }
            .focusScope(scope)
        }
    }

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

    func testScrollPositionAndFocusedCardAreKept() async throws {
        let settings = HomeScreenSettings.shared
        let savedRows = UserDefaults.standard.data(forKey: "homeScreenRowOrder")
        let savedConfigs = settings.rowConfigs
        UserDefaults.standard.removeObject(forKey: "homeScreenRowOrder")
        settings.rowConfigs = []
        let viewModel = try await makeHome()
        let rail = Rail()
        let homeReturn = HomeReturn()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        window.rootViewController = UIHostingController(
            rootView: Harness(rail: rail, homeReturn: homeReturn, viewModel: viewModel)
                .environmentObject(SessionManager(restoreOnLaunch: false))
        )
        window.makeKeyAndVisible()
        defer {
            window.rootViewController = nil
            window.isHidden = true
            settings.rowConfigs = savedConfigs
            UserDefaults.standard.set(savedRows, forKey: "homeScreenRowOrder")
        }

        try await wait("Home focuses a Continue Watching card") {
            window.updateFocusIfNeeded()
            return homeReturn.focusedCard?.id.hasPrefix("e") == true
        }
        let row = try XCTUnwrap(homeReturn.focusedCard?.row)
        let rows = try XCTUnwrap(verticalScrollView(in: window), "Home's rows")
        let offset = rows.contentOffset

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
        XCTAssertEqual(rows.contentOffset.y, offset.y, accuracy: 1)
    }

    private func wait(_ what: String, until condition: () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("Timed out: \(what)")
    }

    private func verticalScrollView(in view: UIView) -> UIScrollView? {
        if let scroll = view as? UIScrollView, scroll.contentSize.height > scroll.bounds.height + 1 { return scroll }
        for child in view.subviews {
            if let match = verticalScrollView(in: child) { return match }
        }
        return nil
    }
}
