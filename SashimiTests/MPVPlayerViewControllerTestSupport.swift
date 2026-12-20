import XCTest
@testable import Sashimi

extension MPVPlayerViewController {
    var controlsLevel: MPVControlsState.Level { controls.level }
    var skipPillShows: Bool { skipVC.map { !$0.view.isHidden } ?? false }
}
