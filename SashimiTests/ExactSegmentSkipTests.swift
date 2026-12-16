import AVFoundation
import XCTest
@testable import Sashimi

/// Skip Credits once stopped about 10 s short on a real Apple TV, so the pill
/// came back and needed a second press: AVPlayer's default seek may settle on
/// a nearby keyframe.
@MainActor
final class ExactSegmentSkipTests: XCTestCase {
    private final class SpyPlayer: AVPlayer {
        var exactSeeks: [Double] = []
        var looseSeeks = 0
        override func seek(to time: CMTime) { looseSeeks += 1 }
        override func seek(to time: CMTime, toleranceBefore: CMTime, toleranceAfter: CMTime) {
            if toleranceBefore == .zero, toleranceAfter == .zero { exactSeeks.append(time.seconds) } else { looseSeeks += 1 }
        }
    }

    func testSkippingSeeksExactlyToTheSegmentsEnd() {
        let vm = PlayerViewModel(client: JellyfinClient(), reporter: ChannelPlaybackReporter())
        let player = SpyPlayer()
        vm.player = player
        vm.currentSegment = MediaSegmentDto(id: "credits", type: .outro, startSeconds: 1300, endSeconds: 1360)
        vm.showingSkipButton = true
        vm.skipCurrentSegment()
        XCTAssertEqual(player.exactSeeks, [1360])
        XCTAssertEqual(player.looseSeeks, 0)
        XCTAssertFalse(vm.showingSkipButton)
    }
}
