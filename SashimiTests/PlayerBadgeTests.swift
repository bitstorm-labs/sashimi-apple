import XCTest
@testable import Sashimi

/// The two players' screens look the same; the badge under the clock says
/// which one is playing, in the Player setting's own words.
@MainActor
final class PlayerBadgeTests: XCTestCase {
    func testBadgeNamesThePlayer() {
        XCTAssertEqual(PlayerInfoText.playerBadge(engineKind: .mpv), "mpv")
        XCTAssertEqual(PlayerInfoText.playerBadge(engineKind: .vlc), "VLC")
        XCTAssertEqual(PlayerInfoText.playerBadge(engineKind: .avFoundation), "Apple")
    }

    /// AVPlayer plays with no engine object at all.
    func testNoEngineIsApple() {
        XCTAssertEqual(PlayerInfoText.playerBadge(engineKind: nil), "Apple")
    }

    func testTheBadgeFollowsTheViewModelsEngine() {
        let vm = PlayerViewModel()
        XCTAssertEqual(PlayerInfoText.playerBadge(engineKind: vm.engine?.kind), "Apple")
        vm.engine = FakePlaybackEngine(kind: .mpv)
        XCTAssertEqual(PlayerInfoText.playerBadge(engineKind: vm.engine?.kind), "mpv")
    }
}
