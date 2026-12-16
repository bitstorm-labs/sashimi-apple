import XCTest
@testable import Sashimi

extension XCTestCase {
    /// Stores `setting` as the Player choice and offers (or hides) its row,
    /// restoring both after the test. Playback obeys the stored choice only
    /// while the row is offered (`PlaybackSettings.effectivePlayerEngine`).
    @MainActor
    func setPlayerEngine(_ setting: PlayerEngineSetting, offered: Bool = true) {
        let key = PlaybackSettings.playerEngineSettingKey
        let savedEngine = PlaybackSettings.shared.playerEngine
        let savedGate = UserDefaults.standard.object(forKey: key)
        PlaybackSettings.shared.playerEngine = setting
        UserDefaults.standard.set(offered, forKey: key)
        addTeardownBlock { @MainActor in
            PlaybackSettings.shared.playerEngine = savedEngine
            UserDefaults.standard.set(savedGate, forKey: key)
        }
    }
}
