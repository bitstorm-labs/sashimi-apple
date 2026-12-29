import AVFoundation

/// The text track inside a downloaded MP4, as the VTT file the player shows
/// for every other download.
enum EmbeddedSubtitles {
    struct Line: Equatable {
        let start: Double
        let end: Double
        let text: String
    }

    #if DEBUG
    /// Tests only: what a video says, without the time it takes to open one.
    @MainActor static var linesForTesting: (@MainActor (URL) async -> [Line])?
    #endif

    /// False if there is nothing to save.
    static func save(_ lines: [Line], to file: URL) throws -> Bool {
        guard !lines.isEmpty else { return false }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(vtt(lines).utf8).write(to: file, options: .atomic)
        return true
    }

    static func lines(in video: URL) async throws -> [Line] {
        #if DEBUG
        if let forTesting = await linesForTesting { return await forTesting(video) }
        #endif
        let asset = AVURLAsset(url: video)
        var tracks = try await asset.loadTracks(withMediaType: .subtitle)
        if tracks.isEmpty { tracks = try await asset.loadTracks(withMediaType: .text) }
        guard let track = tracks.first else { return [] }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        guard reader.canAdd(output) else { return [] }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadUnknown) }
        var lines: [Line] = []
        while let sample = output.copyNextSampleBuffer() {
            let start = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            let duration = CMSampleBufferGetDuration(sample).seconds
            guard let data = try? sample.dataBuffer?.dataBytes(), let text = text(in: data), start.isFinite, duration.isFinite else { continue }
            lines.append(Line(start: max(start, 0), end: start + duration, text: text))
        }
        if reader.status == .failed { throw reader.error ?? CocoaError(.fileReadUnknown) }
        return lines
    }

    /// A sample is the text's length in two bytes, the text, then its styles.
    /// Nil for one without text: the pause between two lines.
    static func text(in sample: Data) -> String? {
        let bytes = [UInt8](sample)
        guard bytes.count > 2 else { return nil }
        let length = Int(bytes[0]) << 8 | Int(bytes[1])
        guard length > 0, bytes.count >= 2 + length else { return nil }
        let text = String(bytes: bytes[2..<(2 + length)], encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return text?.isEmpty == false ? text : nil
    }

    static func vtt(_ lines: [Line]) -> String {
        OfflineSubtitle.fromInsideHeader + "\n\n" + lines.map { line in
            // An empty line would end it early.
            let text = line.text.components(separatedBy: .newlines).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            return "\(time(line.start)) --> \(time(line.end))\n\(text.joined(separator: "\n"))\n"
        }.joined(separator: "\n")
    }

    private static func time(_ seconds: Double) -> String {
        let milliseconds = Int((seconds * 1000).rounded())
        return String(format: "%02d:%02d:%02d.%03d", milliseconds / 3_600_000, milliseconds / 60_000 % 60,
                      milliseconds / 1000 % 60, milliseconds % 1000)
    }
}
