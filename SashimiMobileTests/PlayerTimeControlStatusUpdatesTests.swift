import AVFoundation
import XCTest
@testable import SashimiMobile

/// #799 follow-up: the Mac player hides the pointer only while it plays, and
/// learns that from `timeControlStatusUpdates()`. The stream must carry every
/// change, not just the status at the moment iteration began; the Combine
/// KVO publisher's `.values` delivered the initial `.paused` and nothing
/// after, so the pointer never hid on a real Mac.
@MainActor
final class PlayerTimeControlStatusUpdatesTests: XCTestCase {
    /// The stream starts observing when it is made, so both values are waiting
    /// in it by the time the test reads them. It used to give a separate task
    /// two seconds to be scheduled, which a freshly booted simulator missed.
    func testDeliversChangesAfterTheInitialStatus() async throws {
        let player = AVPlayer()
        let updates = player.timeControlStatusUpdates()
        // Ends the stream if a change never comes, so that is a failure and
        // not a hang; a passing run never waits for it.
        let reader = Task { @MainActor in
            var seen: [AVPlayer.TimeControlStatus] = []
            for await status in updates {
                seen.append(status)
                if status != .paused { break }
            }
            return seen
        }
        let guardrail = Task {
            try await Task.sleep(for: .seconds(30))
            reader.cancel()
        }
        defer { guardrail.cancel() }

        player.play()
        let seen = await reader.value

        XCTAssertEqual(seen.first, .paused, "the status at the start")
        XCTAssertNotEqual(seen.last, .paused, "a change away from .paused")
    }
}
