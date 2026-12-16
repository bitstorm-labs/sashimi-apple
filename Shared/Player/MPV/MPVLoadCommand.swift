import Foundation

/// The `loadfile` command an mpv load sends. Pure, so the per-file options
/// are testable without libmpv.
enum MPVLoadCommand {
    /// `loadfile <url> replace -1 [<options>]`: per-file options go in one
    /// comma-separated argument (mpv 0.38+ syntax, index -1). `sid=no` holds
    /// subtitles off for this file; without it mpv's `sid=auto` can select a
    /// default- or forced-flagged track the viewer turned off.
    static func arguments(url: URL, startPosition: Double, subtitlesOff: Bool) -> [String] {
        var options: [String] = []
        if startPosition > 0 { options.append("start=" + String(format: "%.3f", startPosition)) }
        if subtitlesOff { options.append("sid=no") }
        var args = ["loadfile", url.absoluteString, "replace", "-1"]
        if !options.isEmpty { args.append(options.joined(separator: ",")) }
        return args
    }
}
