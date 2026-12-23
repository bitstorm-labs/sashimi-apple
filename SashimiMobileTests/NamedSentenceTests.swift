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
            ("Remove Server?", NamedSentence.remove),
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
            for noName in [nil, "", "  "] { XCTAssertEqual(sentence(noName), unnamed) }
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

    /// With neither a name nor a series, `displayTitle` is "", not nil.
    func testAnUnnamedStream() {
        let item = DashboardNowPlaying(
            id: "item", name: nil, type: "Movie", seriesName: nil, seriesId: nil, parentIndexNumber: nil,
            indexNumber: nil, runTimeTicks: nil, container: nil, mediaStreams: []
        )
        XCTAssertEqual(
            NamedSentence.stopsPlaying(title: item.displayTitle, device: "Living Room"),
            "This stream stops playing on Living Room."
        )
        XCTAssertEqual(NamedSentence.stream(title: item.displayTitle), "This stream")
        XCTAssertEqual(NamedSentence.stream(title: ServerDashboardLogic.cardTitle(item).title), "This stream")
        XCTAssertEqual(NamedSentence.stream(title: "Up"), "Up")
    }

    func testTwoBlankNames() {
        for noName in ["", "  "] {
            XCTAssertEqual(NamedSentence.signsTVIn(user: noName, server: noName), "Signs the TV in on this server.")
            XCTAssertEqual(NamedSentence.stopsPlaying(title: noName, device: noName), "This stream stops playing.")
        }
    }

    /// Seerr may not say who asked; that is no reason to blame "Unknown".
    @MainActor
    func testARequestNobodyIsKnownToHaveMade() throws {
        func requester(_ requestedBy: String) throws -> String? {
            let json = #"{"id":8,"status":1,"type":"movie","media":{"tmdbId":5,"mediaType":"movie","status":2}\#(requestedBy)}"#
            let request = try JSONDecoder().decode(SeerrRequest.self, from: Data(json.utf8))
            return try XCTUnwrap(SeerrRequestRow(request, titles: SeerrTitleCache())).requesterName
        }
        let nobody = try requester("")
        XCTAssertEqual(NamedSentence.requested(title: "Up", by: nobody), "Up")
        XCTAssertNil(NamedSentence.requested(by: nobody))
        let ann = try requester(#","requestedBy":{"id":3,"displayName":"Ann"}"#)
        XCTAssertEqual(NamedSentence.requested(title: "Up", by: ann), "Up, requested by Ann.")
        XCTAssertEqual(NamedSentence.requested(by: ann), "requested by Ann")
    }

    func testTheServerLineLeavesOutWhatIsMissing() {
        func line(_ name: String?, _ version: String?) -> String {
            ServerPluginsReport(isAdministrator: true, serverName: name, serverVersion: version, rows: []).serverLine
        }
        XCTAssertEqual(line("Home", "12.4.0"), "Home · Jellyfin 12.4.0")
        XCTAssertEqual(line("Home", ""), "Home")
        XCTAssertEqual(line(nil, "12.4.0"), "Jellyfin 12.4.0")
        XCTAssertEqual(line("", "12.4.0"), "Jellyfin 12.4.0")
    }
}
