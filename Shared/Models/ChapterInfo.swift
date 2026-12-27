import Foundation

struct ChapterInfo: Codable, Equatable {
    let startPositionTicks: Int64
    let name: String?
    let imageTag: String?

    enum CodingKeys: String, CodingKey {
        case startPositionTicks = "StartPositionTicks"
        case name = "Name"
        case imageTag = "ImageTag"
    }

    var startSeconds: Double {
        Double(startPositionTicks) / 10_000_000.0
    }
}

extension EngineChapter {
    /// Whether it starts before the end of a title this long; it does if that
    /// isn't known.
    func isWithin(seconds: Double?) -> Bool {
        guard let seconds, seconds.isFinite, seconds > 0 else { return true }
        return startSeconds < seconds
    }
}

extension BaseItemDto {
    /// The server's chapters in playing order, for a player that has no list
    /// of its own. A single chapter is the whole title, so it is none. Nor is
    /// one past the end: going there would end the title.
    var playerChapters: [EngineChapter] {
        guard let chapters, chapters.count > 1 else { return [] }
        return chapters
            .map { EngineChapter(title: $0.name, startSeconds: $0.startSeconds) }
            .filter { $0.isWithin(seconds: runTimeTicks.map { Double($0) / 10_000_000 }) }
            .sorted { $0.startSeconds < $1.startSeconds }
    }
}
