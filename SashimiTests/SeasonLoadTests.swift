import XCTest
@testable import Sashimi

/// Season tabs pressed faster than the server answers (#1070): only the
/// season still selected may fill the list or report a failure.
@MainActor
final class SeasonLoadTests: XCTestCase {
    private var selected: String?

    private func item(_ id: String, _ type: String) throws -> BaseItemDto {
        try JSONDecoder().decode(BaseItemDto.self, from: Data("{\"Id\":\"\(id)\",\"Name\":\"\(id)\",\"Type\":\"\(type)\"}".utf8))
    }

    private func press(_ seasonID: String, on client: FakeMediaServerClient) async throws -> SeasonLoad {
        selected = seasonID
        return await SeasonLoad.run(
            seriesId: "show", season: try item(seasonID, "Season"), client: client, selectedSeasonID: { self.selected }
        )
    }

    private func waitUntilHolding(_ client: FakeMediaServerClient) async throws {
        for _ in 0..<500 {
            if await client.isHolding("getEpisodes") { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("the first season was never asked for")
    }

    func testTheFirstSeasonAnsweringLastDoesNotFillTheSecondsList() async throws {
        let client = FakeMediaServerClient()
        let first = try item("s1e1", "Episode"), second = try item("s2e1", "Episode")
        await client.configure {
            $0.episodesBySeason = ["s1": [first], "s2": [second]]
            $0.holds = ["getEpisodes"]
        }
        let slow = Task { try await press("s1", on: client) }
        try await waitUntilHolding(client)
        await client.configure { $0.holds = [] }

        let shown = try await press("s2", on: client)
        await client.release("getEpisodes")
        let late = try await slow.value

        XCTAssertEqual(shown, .loaded([second]))
        XCTAssertEqual(late, .superseded, "season 1's episodes under the season 2 tab")
    }

    /// The season left behind failing is no news to the viewer.
    func testAFailureForASeasonNoLongerSelectedSaysNothing() async throws {
        let client = FakeMediaServerClient()
        await client.configure { $0.holds = ["getEpisodes"]; $0.error = FakeMediaServerClient.Failure() }
        let slow = Task { try await press("s1", on: client) }
        try await waitUntilHolding(client)

        selected = "s2"
        await client.release("getEpisodes")

        let late = try await slow.value
        XCTAssertEqual(late, .superseded)
    }

    func testAFailureForTheSelectedSeasonIsReported() async throws {
        let client = FakeMediaServerClient()
        await client.configure { $0.error = FakeMediaServerClient.Failure() }

        let outcome = try await press("s1", on: client)

        XCTAssertEqual(outcome, .failed)
    }
}
