import Foundation
import SwiftData
import os

/// Opens the downloads database (SwiftData) without ever stopping the app.
///
/// A store that can't be opened (corrupt, or a schema change that can't
/// migrate) used to end in `fatalError`, so the app crashed at every launch
/// until it was deleted along with every download. Now the bad store is set
/// aside (kept, renamed, for diagnosis) and a fresh one is created; if even
/// that fails the app runs with an in-memory list. The video files stay on
/// disk either way; only the list of them is lost.
enum DownloadStoreLoader {
    enum Recovery: Equatable {
        case none
        case storeSetAside
        case inMemory
    }

    private static let logger = Logger(subsystem: "com.mondominator.sashimi", category: "DownloadStore")

    static func open(_ configuration: ModelConfiguration) throws -> ModelContainer {
        try ModelContainer(for: DownloadedItem.self, DownloadedSubtitle.self, configurations: configuration)
    }

    static func load(
        configuration: ModelConfiguration = ModelConfiguration(),
        open: (ModelConfiguration) throws -> ModelContainer = DownloadStoreLoader.open,
        setAside: (URL) throws -> Void = DownloadStoreLoader.setAside
    ) -> (container: ModelContainer, recovery: Recovery) {
        do {
            return (try open(configuration), .none)
        } catch {
            logger.error("Downloads store failed to open: \(String(describing: error), privacy: .public)")
        }
        do {
            try setAside(configuration.url)
            return (try open(configuration), .storeSetAside)
        } catch {
            logger.error("Downloads store failed after setting it aside: \(String(describing: error), privacy: .public)")
        }
        do {
            return (try open(ModelConfiguration(isStoredInMemoryOnly: true)), .inMemory)
        } catch {
            // An in-memory store has no file to be wrong about; nothing is left to try.
            fatalError("Failed to create even an in-memory downloads store: \(error)")
        }
    }

    /// Renames the store and its SQLite side files to `<name>.broken-<time>`.
    static func setAside(_ url: URL) throws {
        let stamp = Int(Date().timeIntervalSince1970)
        let manager = FileManager.default
        for suffix in ["", "-wal", "-shm"] {
            let file = URL(fileURLWithPath: url.path + suffix)
            guard manager.fileExists(atPath: file.path) else { continue }
            try manager.moveItem(at: file, to: URL(fileURLWithPath: url.path + ".broken-\(stamp)" + suffix))
        }
    }
}
