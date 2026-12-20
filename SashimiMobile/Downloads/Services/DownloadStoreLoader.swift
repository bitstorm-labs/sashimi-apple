import Foundation
import SwiftData
import os

/// Opens the downloads database (SwiftData) without ever stopping the app.
///
/// A store that can't be opened used to end in `fatalError`, so the app
/// crashed at every launch. Now:
/// - a store that is corrupt, or whose schema can't be migrated, is set
///   aside (renamed, kept for diagnosis) and a fresh one created: it would
///   never open again;
/// - any other failure (launched before first unlock under file protection,
///   disk full, a locked database, an error SwiftData doesn't explain) is
///   treated as transient: the real store is left alone, this launch runs on
///   an in-memory list, and the next launch tries the real store again. The
///   Downloads screen says so (`DownloadManager.storeRecovery`).
/// The video files stay on disk either way.
enum DownloadStoreLoader {
    enum Recovery: Equatable {
        case none
        /// The store was corrupt or unmigratable and was replaced.
        case storeSetAside
        /// The store couldn't be opened this launch; nothing was changed on disk.
        case inMemory
    }

    enum Failure: Equatable {
        /// Corrupt or incompatible: it will never open as it is.
        case unrecoverable
        /// Anything else: try again next launch.
        case transient
    }

    private static let logger = Logger(subsystem: "com.mondominator.sashimi", category: "DownloadStore")

    static func open(_ configuration: ModelConfiguration) throws -> ModelContainer {
        try ModelContainer(for: DownloadedItem.self, DownloadedSubtitle.self, configurations: configuration)
    }

    static func load(
        configuration: ModelConfiguration = ModelConfiguration(),
        open: (ModelConfiguration) throws -> ModelContainer = DownloadStoreLoader.open,
        setAside: (URL) throws -> Void = DownloadStoreLoader.setAside,
        defaults: UserDefaults = .standard
    ) -> (container: ModelContainer, recovery: Recovery) {
        let failure: Failure
        do {
            return (try open(configuration), .none)
        } catch {
            failure = classify(error)
            logger.error("Downloads store failed to open (\(String(describing: failure), privacy: .public)): \(String(describing: error), privacy: .public)")
        }
        if failure == .unrecoverable {
            do {
                try setAside(configuration.url)
                // The old list is gone from here on, whatever happens next:
                // ask for the rebuild now. If the fresh store then fails to
                // open, this launch runs in memory (the rebuild waits for a
                // real store) and the next launch opens an empty store with
                // `.none`; only this flag tells it the list must be rebuilt.
                defaults.set(true, forKey: DownloadLibraryRebuilder.pendingKey)
                return (try open(configuration), .storeSetAside)
            } catch {
                logger.error("Downloads store failed after setting it aside: \(String(describing: error), privacy: .public)")
            }
        }
        do {
            return (try open(ModelConfiguration(isStoredInMemoryOnly: true)), .inMemory)
        } catch {
            // An in-memory store has no file to be wrong about; nothing is left to try.
            fatalError("Failed to create even an in-memory downloads store: \(error)")
        }
    }

    /// Core Data codes (NSCocoaErrorDomain) that mean the file itself is bad.
    private static let unrecoverableCocoaCodes: Set<Int> = [
        259,    // NSFileReadCorruptFileError
        134_020, // NSPersistentStoreIncompatibleSchemaError
        134_100, // NSPersistentStoreIncompatibleVersionHashError
        134_110, // NSMigrationError
        134_130, // NSMigrationMissingSourceModelError
        134_140, // NSMigrationMissingMappingModelError
        134_150, // NSMigrationManagerSourceStoreError
        134_160, // NSMigrationManagerDestinationStoreError
        134_170  // NSEntityMigrationPolicyError
    ]
    /// Core Data's NSDetailedErrorsKey, spelled out: newer SDKs no longer
    /// bring CoreData's constants in with SwiftData.
    private static let detailedErrorsKey = "NSDetailedErrors"
    /// SQLITE_CORRUPT, SQLITE_NOTADB.
    private static let unrecoverableSQLiteCodes: Set<Int> = [11, 26]

    /// Walks the error and everything it wraps. Only a clear corruption or
    /// migration error is unrecoverable; anything unexplained is transient,
    /// because setting a store aside loses the downloads list for good.
    static func classify(_ error: Error) -> Failure {
        var pending: [NSError] = [error as NSError]
        var seen = 0
        while let next = pending.popLast(), seen < 32 {
            seen += 1
            if next.domain == NSCocoaErrorDomain, unrecoverableCocoaCodes.contains(next.code) { return .unrecoverable }
            if next.domain == "NSSQLiteErrorDomain", unrecoverableSQLiteCodes.contains(next.code) { return .unrecoverable }
            if let sqlite = next.userInfo["NSSQLiteErrorDomain"] as? Int, unrecoverableSQLiteCodes.contains(sqlite) {
                return .unrecoverable
            }
            if let underlying = next.userInfo[NSUnderlyingErrorKey] as? NSError { pending.append(underlying) }
            if let detailed = next.userInfo[Self.detailedErrorsKey] as? [NSError] { pending += detailed }
        }
        return .transient
    }
    /// What the Downloads screen says about this launch's store, if anything.
    static func notice(for recovery: Recovery) -> String? {
        switch recovery {
        case .none:
            return nil
        case .storeSetAside:
            return String(localized: "Your downloads list was damaged and has been reset. Downloaded files are still on this device.")
        case .inMemory:
            return String(localized: "Your downloads list couldn't be opened this time. Restart the app to try again; nothing was deleted.")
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
