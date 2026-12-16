import XCTest
@testable import Sashimi

extension XCTestCase {
    /// Stores `setting` as the Player choice, restoring it after the test.
    @MainActor
    func setPlayerEngine(_ setting: PlayerEngineSetting) {
        let saved = PlaybackSettings.shared.playerEngine
        PlaybackSettings.shared.playerEngine = setting
        addTeardownBlock { @MainActor in PlaybackSettings.shared.playerEngine = saved }
    }
}
