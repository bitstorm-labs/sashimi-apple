import Foundation

/// A download's chapters and scrubbing pictures (#1223), as files in its
/// folder: `timeline.json` and `pictures/<n>.jpg`. They go with the folder.
struct DownloadTimeline: Codable, Equatable {
    /// Several times what a long film takes with a picture every ten seconds.
    /// A server set to make far more keeps them to itself.
    static let maxPictureBytes: Int64 = 40_000_000
    private static let maxSheets = 1_000

    var chapters: [ChapterInfo]
    /// How the pictures are laid out; nil when the server has none.
    var pictures: TrickplayInfo?
    /// False while some of them are still to come.
    var hasAllPictures = false

    static func file(in folder: URL) -> URL { folder.appendingPathComponent("timeline.json") }
    static func picturesFolder(in folder: URL) -> URL { folder.appendingPathComponent("pictures", isDirectory: true) }

    static func read(in folder: URL) -> DownloadTimeline? {
        (try? Data(contentsOf: file(in: folder))).flatMap { try? JSONDecoder().decode(DownloadTimeline.self, from: $0) }
    }

    func write(in folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: Self.file(in: folder), options: .atomic)
    }

    /// How many sheets hold all the pictures; nil for a layout that makes no
    /// sense, or one with far too many.
    static func sheetCount(_ info: TrickplayInfo) -> Int? {
        guard (1...100).contains(info.tileWidth), (1...100).contains(info.tileHeight),
              info.interval > 0, (1...1_000_000).contains(info.thumbnailCount) else { return nil }
        let perSheet = info.tileWidth * info.tileHeight
        let sheets = (info.thumbnailCount + perSheet - 1) / perSheet
        return sheets <= maxSheets ? sheets : nil
    }
}

/// What a server has for a title's timeline.
struct DownloadTimelineOffer: Sendable {
    enum Pictures: Sendable {
        /// Jellyfin: one request a sheet, in order.
        case sheets([URLRequest])
        /// Plex: all of them in one file (`PlexPictureIndex`).
        case index(URLRequest)
    }

    let chapters: [ChapterInfo]
    var layout: TrickplayInfo?
    var pictures: Pictures?
}

/// Downloads whose timeline is settled, by record ID: chapters and pictures
/// are on disk, or the server has none and won't be asked again.
enum DownloadTimelineCompletion {
    static let defaultsKey = "downloadTimelineCompleteRecordIDs"
    /// A server makes the pictures of a new title later, often at night. This
    /// long after the download was added it is asked again, once a launch.
    static let patience: TimeInterval = 7 * 24 * 60 * 60

    static func completed(defaults: UserDefaults = .standard) -> Set<String> {
        Set(defaults.stringArray(forKey: defaultsKey) ?? [])
    }

    static func set(_ isComplete: Bool, recordID: String, defaults: UserDefaults = .standard) {
        let ids = completed(defaults: defaults)
        guard ids.contains(recordID) != isComplete else { return }
        defaults.set(Array(isComplete ? ids.union([recordID]) : ids.subtracting([recordID])), forKey: defaultsKey)
    }

    static func clearAll(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: defaultsKey)
    }
}

/// Saves a title's timeline in its download's folder. What was fetched before
/// an interruption is not fetched again.
///
/// The folder goes when the download is deleted, which cancels the task this
/// runs in, on the main thread: nothing is written after an `await` without
/// looking.
@MainActor
struct DownloadTimelineSaver {
    enum Outcome {
        /// All that is of use here is saved.
        case complete
        /// The server has no pictures, or none yet.
        case noPictures
        /// The server refused, or has a fault of its own.
        case refused
        /// Not now (`mayFetch`).
        case later
    }

    let fetcher: DownloadAssetFetcher
    let folder: URL
    /// Whether this is still the time for another request.
    let mayFetch: () -> Bool
    /// Puts the same rules on a request.
    let prepared: (URLRequest) -> URLRequest
    var maxBytes = DownloadTimeline.maxPictureBytes

    private var picturesFolder: URL { DownloadTimeline.picturesFolder(in: folder) }

    /// Throws when the server can't be reached, or the disk is full.
    func save(_ offer: DownloadTimelineOffer) async throws -> Outcome {
        let saved = DownloadTimeline.read(in: folder)
        // None now, a library being scanned say, takes away none saved before.
        let chapters = offer.chapters.isEmpty ? saved?.chapters ?? [] : offer.chapters
        if var saved, saved.hasAllPictures {
            saved.chapters = chapters
            try saved.write(in: folder)
            return .complete
        }
        // Those of another layout would be shown at the wrong moments.
        if saved?.pictures != offer.layout { try? FileManager.default.removeItem(at: picturesFolder) }
        // The chapters count from now on, whatever becomes of the pictures.
        var timeline = DownloadTimeline(chapters: chapters, pictures: offer.layout)
        try timeline.write(in: folder)
        guard let layout = offer.layout, let pictures = offer.pictures else { return .noPictures }
        do {
            switch pictures {
            case .sheets(let requests):
                guard try await saveSheets(requests) else { return .later }
            case .index(let request):
                guard mayFetch() else { return .later }
                timeline.pictures = try await saveIndex(request, layout: layout)
            }
            try Task.checkCancellation()
        } catch {
            guard !Task.isCancelled else { throw CancellationError() }
            let outcome: Outcome
            switch error {
            case DownloadAssetFetcher.FetchError.tooLarge: outcome = .complete
            case DownloadAssetFetcher.FetchError.badStatus(let status):
                guard DownloadArtworkCompletion.isMissing(httpStatus: status) else { return .refused }
                outcome = .noPictures
            // Perhaps still being written.
            case is PlexPictureIndex.Unreadable: outcome = .noPictures
            default: throw error
            }
            try? FileManager.default.removeItem(at: picturesFolder)
            timeline.pictures = nil
            try timeline.write(in: folder)
            return outcome
        }
        timeline.hasAllPictures = true
        try timeline.write(in: folder)
        return .complete
    }

    /// False if `mayFetch` stopped it.
    private func saveSheets(_ requests: [URLRequest]) async throws -> Bool {
        var bytes = DownloadFileManager.directorySize(at: picturesFolder)
        for (index, request) in requests.enumerated() {
            let file = OfflinePictures.file(index, in: picturesFolder)
            guard !DownloadFileManager.fileExists(at: file) else { continue }
            guard mayFetch() else { return false }
            try await fetcher.fetch(prepared(request), to: file, limit: maxBytes - bytes)
            bytes += Self.size(of: file)
        }
        return true
    }

    private static func size(of file: URL) -> Int64 {
        Int64((try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
    }

    /// Plex makes a picture every second or two; only those the player asks
    /// for are kept. Returns their layout.
    private func saveIndex(_ request: URLRequest, layout: TrickplayInfo) async throws -> TrickplayInfo {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("pictures-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let index = work.appendingPathComponent("index.bif")
        try await fetcher.fetch(prepared(request), to: index, limit: maxBytes)
        let unpacked = work.appendingPathComponent("pictures", isDirectory: true)
        let count = try await Self.unpack(index, into: unpacked, every: layout.interval, maxBytes: maxBytes)
        try DownloadAssetFetcher.place(unpacked, at: picturesFolder)
        return TrickplayInfo(
            width: layout.width, height: layout.height, tileWidth: 1, tileHeight: 1, thumbnailCount: count, interval: layout.interval)
    }

    /// Off the main thread.
    nonisolated private static func unpack(_ index: URL, into folder: URL, every interval: Int, maxBytes: Int64) async throws -> Int {
        let data = try Data(contentsOf: index, options: .alwaysMapped)
        let pictures = try PlexPictureIndex.pictures(in: data, every: interval)
        guard pictures.reduce(0, { $0 + Int64($1.count) }) <= maxBytes else { throw DownloadAssetFetcher.FetchError.tooLarge }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (number, range) in pictures.enumerated() {
            try data.subdata(in: range).write(to: OfflinePictures.file(number, in: folder))
        }
        return pictures.count
    }
}

/// The file a Plex server keeps a video's pictures in: BIF, as Roku defined
/// it. A header of 64 bytes, then for each picture its time and where it
/// starts, one more entry for where the last one ends, and the JPEGs.
enum PlexPictureIndex {
    struct Unreadable: Error {}

    private static let magic: [UInt8] = [0x89, 0x42, 0x49, 0x46, 0x0D, 0x0A, 0x1A, 0x0A]
    private static let headerSize = 64

    /// Where the picture for each moment is, `interval` milliseconds apart
    /// from the start to the last one: the newest that is not later.
    static func pictures(in data: Data, every interval: Int) throws -> [Range<Int>] {
        guard data.count >= headerSize, data.prefix(magic.count).elementsEqual(magic), interval > 0 else { throw Unreadable() }
        let count = number(at: 12, in: data)
        // 0 stands for a second.
        let unit = number(at: 16, in: data) == 0 ? 1_000 : number(at: 16, in: data)
        guard (1...200_000).contains(count), unit <= 1_000_000, headerSize + (count + 1) * 8 <= data.count else { throw Unreadable() }
        let entries = (0...count).map { index -> (time: Int, start: Int) in
            let place = headerSize + index * 8
            return (number(at: place, in: data) * unit, number(at: place + 4, in: data))
        }
        let lastTime = entries[count - 1].time
        guard lastTime / interval <= 100_000 else { throw Unreadable() }
        var found: [Range<Int>] = []
        var current = 0
        for moment in stride(from: 0, through: lastTime, by: interval) {
            while current + 1 < count, entries[current + 1].time <= moment { current += 1 }
            let (start, end) = (entries[current].start, entries[current + 1].start)
            guard start < end, end <= data.count else { throw Unreadable() }
            found.append(start..<end)
        }
        return found
    }

    /// Four bytes, the lowest first.
    private static func number(at place: Int, in data: Data) -> Int {
        (0..<4).reduce(0) { $0 | Int(data[data.startIndex + place + $1]) << (8 * $1) }
    }
}
