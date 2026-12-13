import Foundation

/// Loads a recorded, scrubbed Plex response from `SashimiTests/Fixtures/Plex`
/// (recorded by `scripts/plex-record-fixtures`).
enum PlexFixture {
    private final class BundleToken {}

    struct Missing: Error, CustomStringConvertible {
        let name: String
        var description: String { "Plex fixture \(name).json is not in the test bundle" }
    }

    static func load(_ name: String) throws -> Data {
        guard let url = Bundle(for: BundleToken.self).url(forResource: name, withExtension: "json") else {
            throw Missing(name: name)
        }
        return try Data(contentsOf: url)
    }
}
