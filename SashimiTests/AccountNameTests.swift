import XCTest
@testable import Sashimi

/// An account's email address never shows on screen (#1151).
final class AccountNameTests: XCTestCase {
    private let email = "viewer@mail.example"

    func testOnlyThePartBeforeTheAt() {
        XCTAssertEqual(AccountName.shown(email), "viewer")
        XCTAssertEqual(AccountName.shown(" viewer@home "), "viewer")
        XCTAssertEqual(AccountName.shown("viewer"), "viewer")
        XCTAssertEqual(AccountName.shown("@viewer"), "@viewer")
        XCTAssertEqual(AccountName.shown("viewer@"), "viewer@")
        XCTAssertEqual(AccountName.shown("Movies @ Home"), "Movies @ Home")
        XCTAssertEqual(AccountName.shown("  "), "")
    }

    @MainActor func testTextsThatNameAnAccount() {
        let server = ServerConfig(id: "s", name: "Home", url: URL(fileURLWithPath: "/"), username: email, userId: "u", kind: .plex,
                                  plex: PlexServerInfo(machineIdentifier: "m", accountUUID: "u", isOwned: false, sourceTitle: email,
                                                       connections: []))
        let choice = PlexServerChoice(id: "m", name: "Home", isOwned: false, sourceTitle: email, accessToken: "", connections: [])
        let texts = [
            ServerSwitcherText.label(for: server), ServerSwitcherText.label(for: choice), ServerSwitcherText.detail(for: server),
            PlexServerPickerModel.label(for: choice), PlexPickerText.otherAccountUsed(email, "Home"), PlexPickerText.use(server),
            PlexAccountText.signedInAs(email), WatchlistText.connectedAs(email), WatchlistText.keep(email),
            WatchlistText.switchMessage(currentUsername: email), WatchlistText.switchQuestion(newUsername: email),
            SeerrUser(id: 1, email: email).name, SeerrRequestUser(id: 1, displayName: email).name
        ]
        for text in texts {
            XCTAssertTrue(text.contains("viewer"), text)
            XCTAssertFalse(text.contains("@"), text)
        }
        let jellyfin = ServerConfig(id: "j", name: "Home", url: URL(fileURLWithPath: "/"), username: email, userId: "u")
        XCTAssertFalse(ServerListRow.subtitle(for: jellyfin).contains("@"))
    }

    func testWithoutANameTheSentenceLeavesItOut() {
        XCTAssertEqual(PlexAccountText.signedInAs(""), "Signed in to Plex")
        XCTAssertEqual(PlexPickerText.otherAccountUsed(" ", "Home"), "You signed in to Plex, but “Home” uses another account.")
    }

    func testTheFirstNameThatIsNotEmpty() {
        XCTAssertEqual(AccountName.first(of: "", "Kids"), "Kids")
        XCTAssertEqual(AccountName.first(of: nil, " "), "")
    }
}
