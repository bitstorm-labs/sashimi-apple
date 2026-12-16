import Foundation

/// Builds the non-AVPlayer engines. AVPlayer is not built here: its path stays
/// in `PlayerViewModel` behind `engine == nil`.
enum PlaybackEngineFactory {
    /// True only in builds that link libmpv, which is the tvOS app.
    static var isMPVAvailable: Bool {
        #if os(tvOS) && canImport(Libmpv)
        return true
        #else
        return false
        #endif
    }

    /// `nil` for `.avFoundation` and `.vlc`, and for `.mpv` where libmpv is
    /// not linked.
    @MainActor static func makeEngine(_ kind: PlaybackEngineKind) -> (any PlaybackEngine)? {
        switch kind {
        case .mpv:
            #if os(tvOS) && canImport(Libmpv)
            return MPVEngine()
            #else
            return nil
            #endif
        case .avFoundation, .vlc:
            return nil
        }
    }
}
