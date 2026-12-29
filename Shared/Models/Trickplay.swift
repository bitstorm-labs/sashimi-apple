import Foundation

/// One trickplay resolution the server has for a media source: square
/// sheets of `tileWidth` × `tileHeight` thumbnails, each `width` × `height`
/// pixels, one every `interval` milliseconds. (`Bandwidth` is not used.)
/// Plex sends the pictures one by one: sheets of a single thumbnail.
struct TrickplayInfo: Codable, Equatable {
    let width: Int
    let height: Int
    let tileWidth: Int
    let tileHeight: Int
    let thumbnailCount: Int
    /// Milliseconds between thumbnails.
    let interval: Int

    enum CodingKeys: String, CodingKey {
        case width = "Width"
        case height = "Height"
        case tileWidth = "TileWidth"
        case tileHeight = "TileHeight"
        case thumbnailCount = "ThumbnailCount"
        case interval = "Interval"
    }
}

/// Where one moment's thumbnail sits: which sheet, and which cell in it.
struct TrickplayTile: Equatable {
    let sheetIndex: Int
    let column: Int
    let row: Int

    /// The thumbnail for `seconds`; nil before the start, past the last
    /// thumbnail, or for an info the server filled with zeros.
    static func locate(seconds: Double, info: TrickplayInfo) -> TrickplayTile? {
        let perSheet = info.tileWidth * info.tileHeight
        guard seconds.isFinite, seconds >= 0, info.interval > 0, perSheet > 0 else { return nil }
        // Compared as a Double first: `Int(_:)` traps on a value past Int's
        // range, which a huge (but finite) position would produce.
        let position = seconds * 1_000 / Double(info.interval)
        guard position < Double(info.thumbnailCount) else { return nil }
        let thumb = Int(position)
        let cell = thumb % perSheet
        return TrickplayTile(sheetIndex: thumb / perSheet, column: cell % info.tileWidth, row: cell / info.tileWidth)
    }
}

/// Which of an item's trickplay resolutions the scrub preview uses.
enum TrickplayChoice {
    /// The narrowest width of at least `minWidth` for this media source
    /// (else the widest smaller one); nil when the source has none. A nil
    /// `mediaSourceId` means the item's own id, which is the default
    /// source's id on Jellyfin.
    static func info(for item: BaseItemDto, mediaSourceId: String?, minWidth: Int = 320) -> TrickplayInfo? {
        guard let byWidth = item.trickplay?[mediaSourceId ?? item.id] else { return nil }
        let infos = byWidth.values.filter { $0.width > 0 && $0.height > 0 }
        let wideEnough = infos.filter { $0.width >= minWidth }
        if let narrowest = wideEnough.min(by: { $0.width < $1.width }) { return narrowest }
        return infos.max { $0.width < $1.width }
    }
}

// MARK: - Lenient decoding

/// `BaseItemDto` decodes with the synthesized `init(from:)`, which reads
/// `trickplay` through `decodeIfPresent`. This more specific overload is
/// picked for that one type, so a malformed Trickplay entry drops just that
/// entry (or the whole map, if its shape is wrong) instead of failing the
/// item, which detail, playback and stations all need.
extension KeyedDecodingContainer {
    func decodeIfPresent(
        _ type: [String: [String: TrickplayInfo]].Type, forKey key: Key
    ) throws -> [String: [String: TrickplayInfo]]? {
        guard let raw = try? decodeIfPresent([String: [String: LenientTrickplayInfo]].self, forKey: key) else {
            return nil
        }
        let valid = raw.compactMapValues { widths -> [String: TrickplayInfo]? in
            let infos = widths.compactMapValues(\.info)
            return infos.isEmpty ? nil : infos
        }
        return valid.isEmpty ? nil : valid
    }
}

/// One width's entry, nil when it doesn't decode.
private struct LenientTrickplayInfo: Decodable {
    let info: TrickplayInfo?

    init(from decoder: Decoder) throws {
        info = try? TrickplayInfo(from: decoder)
    }
}
