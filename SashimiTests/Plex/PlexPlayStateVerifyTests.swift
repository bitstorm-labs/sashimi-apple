import XCTest
@testable import Sashimi

// Timeline edge cases found on a real server (task 20e, review round 4).
extension PlexProgressTests {
    /// `fixture`'s metadata with fields replaced (nil removes one).
    func metadataBody(_ fixture: String, _ edits: [String: Int?]) throws -> String {
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: PlexFixture.load(fixture)) as? [String: Any])
        var container = try XCTUnwrap(json["MediaContainer"] as? [String: Any])
        var metadata = try XCTUnwrap(container["Metadata"] as? [[String: Any]])
        for (key, value) in edits { metadata[0][key] = value }
        container["Metadata"] = metadata
        json["MediaContainer"] = container
        return try XCTUnwrap(String(bytes: JSONSerialization.data(withJSONObject: json), encoding: .utf8))
    }

    // MARK: Duration 0 (review round 4, I1)

    /// Plex metadata with duration 0 (not analysed yet): the time is sent
    /// as is and no duration goes with it, so the resume point isn't reset.
    func testZeroDurationSendsTheRealTimeAndNoDuration() async throws {
        JellyfinRouteStub.routes["GET /library/metadata/\(movie)"] = (200, try metadataBody("metadata-movie", ["duration": 0]))
        let client = try await makeClient()
        try await client.reportPlaybackStopped(itemId: movie, positionTicks: 24_000_000_000, playSessionId: "session-1")
        let sent = try XCTUnwrap(timelines().last)
        XCTAssertEqual(sent.query["time"], "2400000")
        XCTAssertNil(sent.query["duration"])
    }
}
