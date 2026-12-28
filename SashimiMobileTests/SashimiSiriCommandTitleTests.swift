import AppIntents
import Foundation
import XCTest
@testable import SashimiMobile

/// #1217: in English, a title that starts with a command ("Play Misty for Me")
/// keeps its first word.
@available(iOS 27.0, *)
@MainActor
final class SashimiSiriCommandTitleTests: XCTestCase {
    private let home = ServerConfig(
        id: "home", name: "home", url: URL(string: "http://home.intents.stub") ?? URL(fileURLWithPath: "/"),
        username: "tester", userId: "u-home"
    )

    private var session: SashimiIntentSessionState {
        SashimiIntentSessionState(
            isAuthenticated: true, isConnected: true, servers: [home], tokens: ["home": "token"],
            activeServerID: "home", defaultServerID: "home"
        )
    }

    override func setUp() async throws {
        try await super.setUp()
        IntentAuditStub.reset()
        JellyfinClient.testURLProtocolClasses = [IntentAuditStub.self]
    }

    override func tearDown() async throws {
        JellyfinClient.testURLProtocolClasses = []
        IntentAuditStub.reset()
        SashimiIntentCoordinator.shared.discardPendingRoute()
        try await super.tearDown()
    }

    /// The stub answers every search with these titles.
    private func library(_ items: KeyValuePairs<String, String>) {
        IntentAuditStub.routes["home.intents.stub /Users/u-home/Items"] = list(items.map { ($0.key, $0.value) })
    }

    private func continueWatching(_ items: KeyValuePairs<String, String>) {
        IntentAuditStub.routes["home.intents.stub /Users/u-home/Items/Resume"] = list(items.map { ($0.key, $0.value) })
    }

    private func list(_ items: [(String, String)]) -> String {
        let entries = items.map { #"{"Id":"\#($0.0)","Name":"\#($0.1)","Type":"Movie"}"# }
        return #"{"Items":[\#(entries.joined(separator: ","))],"TotalRecordCount":\#(entries.count)}"#
    }

    private func played() -> String? {
        guard case .play(let request) = SashimiIntentCoordinator.shared.route else { return nil }
        return request.entity.itemID
    }

    /// What the play action starts for a spoken term, or why it started nothing.
    private func play(_ term: String) async -> String {
        SashimiIntentCoordinator.shared.discardPendingRoute()
        var intent = SashimiPlayVideoIntent()
        intent.term = term
        do {
            _ = try await SashimiIntentSession.$override.withValue(session) { try await intent.perform() }
            return played() ?? "nothing"
        } catch {
            return "error \(error)"
        }
    }

    func testAPickedTitleIsNotReadAsAPhrase() async throws {
        IntentAuditStub.routes["home.intents.stub /Users/u-home/Items/Resume"] =
            #"{"Items":[{"Id":"e1","Name":"Pilot","Type":"Episode","SeriesName":"Play Misty for Me"}],"TotalRecordCount":1}"#
        let target = SashimiMediaEntity(
            id: SashimiMediaEntityIdentifier(serverID: "home", itemID: "show").rawValue, title: "Play Misty for Me",
            serverID: "home", serverName: "home", itemID: "show", mediaType: "Series", year: nil
        )
        _ = try await SashimiIntentSession.$override.withValue(session) {
            try await SashimiEntityPlaybackIntent(target: target, mode: .resume).perform()
        }
        XCTAssertEqual(played(), "e1")
    }

    func testASpokenTitleThatStartsWithACommandIsFound() async {
        for title in ["Play Misty for Me", "Watch on the Rhine", "Start the Revolution Without Me", "Open Range"] {
            library(["film": title])
            let asSaid = await play(title)
            XCTAssertEqual(asSaid, "film", title)
            let commanded = await play("Play \(title) in Sashimi")
            XCTAssertEqual(commanded, "film", "Play \(title)")
        }
    }

    /// The whole phrase wins over a title that is what a cut would leave.
    func testTheWholeTitleWinsOverTheCutOne() async {
        for (title, cut) in [
            ("Play Dead", "Dead"), ("Resume Speed", "Speed"), ("Find Me", "Me"),
            ("Waiting for the Next Episode", "Waiting for")
        ] {
            library(["cut": cut, "whole": title])
            let answer = await play(title)
            XCTAssertEqual(answer, "whole", title)
        }
    }

    func testResumeBeforeATitleThatStartsWithACommandCutsOneWord() async {
        continueWatching(["film": "Play Misty for Me"])
        let answer = await play("Resume Play Misty for Me")
        XCTAssertEqual(answer, "film")
    }

    func testOrdinaryPhrasesPlayAsBefore() async {
        library(["film": "Bewitched"])
        continueWatching(["film": "Bewitched"])
        for phrase in ["Play Bewitched", "Resume Bewitched", "Watch Bewitched in Sashimi", "Bewitched"] {
            let answer = await play(phrase)
            XCTAssertEqual(answer, "film", phrase)
        }
    }

    func testATitleLookupAnswersWithTheWholeTitle() async throws {
        library(["cut": "Me", "whole": "Find Me"])
        let found = try await SashimiIntentSession.$override.withValue(session) {
            try await SashimiMediaEntityQuery().entities(matching: "Find Me")
        }
        XCTAssertEqual(found.map(\.itemID), ["whole"])
    }
}
