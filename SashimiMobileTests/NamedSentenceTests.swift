import XCTest
@testable import SashimiMobile

/// #1127: with a name it is filled in; without one the sentence is another,
/// not the same one with a gap or a fragment.
final class NamedSentenceTests: XCTestCase {
    func testOneName() {
        let sentences: [(String, (String?) -> String)] = [
            ("Checking your server…", NamedSentence.checking),
            ("Couldn't check your server", NamedSentence.couldntCheck),
            ("Couldn't reach your server", NamedSentence.couldntReach),
            ("Couldn't search your server", NamedSentence.couldntSearch),
            ("2 of 5 found on your server", { NamedSentence.pluginsFound(2, of: 5, server: $0) }),
            ("2 of 5 detected on your server", { NamedSentence.pluginsDetected(2, of: 5, server: $0) }),
            ("This server is no longer shared with you.", NamedSentence.noLongerShared),
            ("Take this channel off air?", NamedSentence.takeOffAir),
            ("Delete this channel?", NamedSentence.delete),
            ("Up is the last title on this channel and nothing else feeds it, so the channel will go off air.",
             { NamedSentence.lastTitle("Up", channel: $0) }),
            ("You've watched the latest from this channel.", NamedSentence.watchedLatest),
            ("You've finished this series.", NamedSentence.finished),
            ("Stop this stream?", NamedSentence.stopStream),
            ("Shown on their screen for ten seconds.", NamedSentence.shownForTenSeconds),
            ("Message sent.", NamedSentence.messageSent),
            ("This app doesn't take remote commands, so it can't be stopped or messaged from here.", NamedSentence.takesNoCommands)
        ]
        for (unnamed, sentence) in sentences {
            XCTAssertEqual(sentence(nil), unnamed)
            XCTAssertTrue(sentence("Bob").contains("Bob"), sentence("Bob"))
        }
    }

    func testTwoNames() {
        XCTAssertEqual(NamedSentence.signsTVIn(user: "Ann", server: "Home"), "Signs the TV in as Ann on Home.")
        XCTAssertEqual(NamedSentence.signsTVIn(user: "Ann", server: nil), "Signs the TV in as Ann on this server.")
        XCTAssertEqual(NamedSentence.signsTVIn(user: nil, server: "Home"), "Signs the TV in on Home.")
        XCTAssertEqual(NamedSentence.signsTVIn(user: nil, server: nil), "Signs the TV in on this server.")
        XCTAssertEqual(NamedSentence.stopsPlaying(title: "Up", device: "TV"), "Up stops playing on TV.")
        XCTAssertEqual(NamedSentence.stopsPlaying(title: "Up", device: nil), "Up stops playing.")
        XCTAssertEqual(NamedSentence.stopsPlaying(title: nil, device: "TV"), "This stream stops playing on TV.")
        XCTAssertEqual(NamedSentence.stopsPlaying(title: nil, device: nil), "This stream stops playing.")
    }

    func testTheServerLineLeavesOutWhatIsMissing() {
        func line(_ name: String?, _ version: String?) -> String {
            ServerPluginsReport(isAdministrator: true, serverName: name, serverVersion: version, rows: []).serverLine
        }
        XCTAssertEqual(line("Home", "12.4.0"), "Home · Jellyfin 12.4.0")
        XCTAssertEqual(line("Home", ""), "Home")
        XCTAssertEqual(line(nil, "12.4.0"), "Jellyfin 12.4.0")
    }
}
