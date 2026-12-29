import SwiftUI
import UIKit

@MainActor
class PlaybackSettings: ObservableObject {
    static let shared = PlaybackSettings()

    /// A saved cap off the shared list (3 Mbps, ...) is mapped to the nearest
    /// option not higher, once, before anything reads it.
    init() {
        BitrateLadder.migrateStored()
    }

    // 0 = Auto (no cap). Must stay the default: before this setting was wired
    // into playback it was cosmetic, so a nonzero default would silently cap
    // users who never opened Video Quality settings.
    @AppStorage("maxBitrate") var maxBitrate = 0
    @AppStorage("autoPlayNextEpisode") var autoPlayNextEpisode = true
    @AppStorage("autoSkipIntro") var autoSkipIntro = false
    @AppStorage("autoSkipCredits") var autoSkipCredits = false
    // Episode navigation controls are opt-in so the native player experience
    // remains unchanged unless the user enables the replacement transport row.
    static let defaultShowEpisodeNavigationControls = false
    @AppStorage("showEpisodeNavigationControls") var showEpisodeNavigationControls = defaultShowEpisodeNavigationControls
    // On by default everywhere except iPhone: a phone theme plays under
    // whatever's in someone's pocket or on a table nearby, which reads as
    // noisy in a way the same feature doesn't on a TV across the room or an
    // iPad usually held with intent. `@AppStorage`'s default only applies
    // when nothing is stored yet, so this only affects a fresh install —
    // an iPhone user who explicitly turns it on keeps that choice.
    @AppStorage("playThemeSongs") var playThemeSongs = PlaybackSettings.defaultPlayThemeSongs()
    // The detail-screen hero trailer (#658). Same per-idiom default as theme
    // songs and for the same reason: off on iPhone, where unrequested video
    // with sound reads as noise (and costs data), on for TV and iPad.
    @AppStorage("playHeroTrailers") var playHeroTrailers = PlaybackSettings.defaultPlayThemeSongs()
    // How a TV library's Shuffle picks (roku#141). Random Episode is what
    // Shuffle always did, so an existing install is unchanged.
    static let defaultTVShuffleMode = TVShuffleMode.randomEpisode
    @AppStorage("tvShuffleMode") var tvShuffleMode = defaultTVShuffleMode
    @AppStorage("resumeThresholdSeconds") var resumeThresholdSeconds = 30
    @AppStorage("preferredAudioLanguage") var preferredAudioLanguage = ""
    @AppStorage("preferredSubtitleLanguage") var preferredSubtitleLanguage = ""
    @AppStorage("subtitlesEnabled") var subtitlesEnabled = false
    @AppStorage("forceDirectPlay") var forceDirectPlay = false
    @AppStorage("use24HourTime") var use24HourTime = false
    /// The iPhone, iPad and Mac toggle: how times are drawn now, which is the
    /// device's own format until it is set (`use24HourTime` would read off on a
    /// 24-hour iPhone).
    var shows24HourTime: Bool {
        get { ClockTime.shows24Hour() }
        set {
            objectWillChange.send()
            UserDefaults.standard.set(newValue, forKey: ClockTime.settingKey)
        }
    }
    @AppStorage("showQualityBadges") var showQualityBadges = true
    @AppStorage("showReviewRatings") var showReviewRatings = true
    // When false (default) the cover review-rating badge shows a TV show's
    // overall rating rather than an individual episode's. Since episode DTOs
    // don't carry the series' overall rating, episode cards suppress the badge
    // unless the user opts into per-episode ratings here.
    @AppStorage("useEpisodeRatings") var useEpisodeRatings = false
    // Which engine plays video. Automatic since the mpv device checks passed
    // (2026-12-16): mpv for most video, Apple's player for Dolby Vision on
    // TVs that support it. Where mpv isn't available (iPhone, iPad, Mac),
    // Automatic plays with Apple's player as before.
    static let defaultPlayerEngine = PlayerEngineSetting.automatic
    @AppStorage("playerEngine") var playerEngine: PlayerEngineSetting = PlaybackSettings.defaultPlayerEngine

    /// Pure idiom -> default mapping, pulled out of the `@AppStorage`
    /// initializer so a test can exercise the logic for every idiom without
    /// needing to fake `UIDevice.current` (which isn't mockable) or spin up
    /// a real `UserDefaults` suite. `.phone` is the only idiom that defaults
    /// off; tvOS's `.tv` and iPad's `.pad` both stay on, matching the
    /// pre-existing (shipped) tvOS default of `true`.
    nonisolated static func defaultPlayThemeSongs(idiom: UIUserInterfaceIdiom) -> Bool {
        idiom != .phone
    }

    /// The no-argument form `@AppStorage` evaluates. Split from the pure
    /// mapping above rather than expressed as a default argument: default
    /// arguments are evaluated in the caller's isolation, and `UIDevice.current`
    /// is main-actor isolated, so a `nonisolated` function cannot name it in
    /// its own signature without an actor-isolation violation.
    @MainActor static func defaultPlayThemeSongs() -> Bool {
        defaultPlayThemeSongs(idiom: UIDevice.current.userInterfaceIdiom)
    }
}
