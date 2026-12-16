import Foundation

/// The mpv properties for each `VideoViewMode`. Pure, so the mapping is
/// testable without libmpv. Every mode sets both properties: a mode left
/// half-applied by the previous one (Stretch's `keepaspect=no` under Zoom)
/// would draw the wrong picture.
enum MPVViewModeOptions {
    static func properties(for mode: VideoViewMode) -> [(String, String)] {
        switch mode {
        // The whole picture, bars where the aspect differs.
        case .normal: return [("panscan", "0"), ("keepaspect", "yes")]
        // Scaled until the bars are gone; the edges crop.
        case .zoom: return [("panscan", "1"), ("keepaspect", "yes")]
        // Fills the screen each way, distorted.
        case .stretch: return [("panscan", "0"), ("keepaspect", "no")]
        }
    }
}
