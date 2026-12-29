import Foundation

/// A subtitle track that was downloaded alongside its media.
///
/// Lives in Shared so `PlayerViewModel` can present downloaded subtitles
/// without depending on the iOS-only download store: the app target builds
/// these from its SwiftData records and injects them into `loadMedia`.
struct OfflineSubtitle: Identifiable, Hashable {
    var id: Int { index }

    /// The stream index this track had on the server, reused as the menu id so
    /// selection behaves the same online and offline.
    let index: Int
    let language: String
    let displayTitle: String
    let fileURL: URL

    /// First line of a file whose text is a track inside the video as well.
    static let fromInsideHeader = "WEBVTT - from inside the video"

    var isFromInsideTheVideo: Bool {
        guard let file = try? FileHandle(forReadingFrom: fileURL) else { return false }
        defer { try? file.close() }
        let header = Data(Self.fromInsideHeader.utf8)
        return (try? file.read(upToCount: header.count)) == header
    }
}
