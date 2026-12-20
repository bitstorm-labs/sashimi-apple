import SwiftData
import XCTest
@testable import SashimiMobile

/// A downloads database that can't be opened must never stop the app from
/// launching (it used to end in fatalError, every launch), and must never be
/// thrown away for a failure that would pass by the next launch.
@MainActor
final class DownloadStoreLoaderTests: XCTestCase {
    private struct Opaque: Error {}

    private func directory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    /// A private defaults suite: the loader writes the rebuild request, and
    /// the test host's own defaults must never see it.
    private func testDefaults() throws -> UserDefaults {
        let name = "DownloadStoreLoaderTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return defaults
    }

    private func cocoa(_ code: Int, underlying: NSError? = nil) -> NSError {
        NSError(domain: NSCocoaErrorDomain, code: code, userInfo: underlying.map { [NSUnderlyingErrorKey: $0] } ?? [:])
    }

    func testOnlyCorruptionOrAnUnmigratableSchemaIsUnrecoverable() {
        XCTAssertEqual(DownloadStoreLoader.classify(cocoa(134_110)), .unrecoverable, "migration error")
        XCTAssertEqual(DownloadStoreLoader.classify(cocoa(134_100)), .unrecoverable, "incompatible model")
        XCTAssertEqual(DownloadStoreLoader.classify(cocoa(259)), .unrecoverable, "corrupt file")
        XCTAssertEqual(DownloadStoreLoader.classify(NSError(domain: "NSSQLiteErrorDomain", code: 11)), .unrecoverable)
        XCTAssertEqual(DownloadStoreLoader.classify(NSError(domain: NSCocoaErrorDomain, code: 134_180,
                                                            userInfo: ["NSSQLiteErrorDomain": 26])), .unrecoverable, "not a database")
        // Wrapped, as SwiftData reports it.
        XCTAssertEqual(DownloadStoreLoader.classify(NSError(domain: "SwiftData.SwiftDataError", code: 1,
                                                            userInfo: [NSUnderlyingErrorKey: cocoa(134_130)])), .unrecoverable)
        XCTAssertEqual(DownloadStoreLoader.classify(NSError(domain: NSCocoaErrorDomain, code: 134_060,
                                                            userInfo: ["NSDetailedErrors": [cocoa(134_140)]])), .unrecoverable)

        XCTAssertEqual(DownloadStoreLoader.classify(cocoa(257)), .transient, "no permission: file protection before first unlock")
        XCTAssertEqual(DownloadStoreLoader.classify(cocoa(640)), .transient, "disk full")
        XCTAssertEqual(DownloadStoreLoader.classify(NSError(domain: "NSSQLiteErrorDomain", code: 5)), .transient, "busy")
        XCTAssertEqual(DownloadStoreLoader.classify(NSError(domain: NSCocoaErrorDomain, code: 134_180,
                                                            userInfo: ["NSSQLiteErrorDomain": 6])), .transient, "locked")
        XCTAssertEqual(DownloadStoreLoader.classify(Opaque()), .transient, "unexplained: never thrown away")
    }

    func testACorruptStoreIsSetAsideAndReplaced() throws {
        let url = try directory().appendingPathComponent("default.store")
        var attempts = 0
        var setAside: [URL] = []
        let defaults = try testDefaults()

        let result = DownloadStoreLoader.load(
            configuration: ModelConfiguration(url: url),
            open: { configuration in
                attempts += 1
                if attempts == 1 { throw self.cocoa(134_110) }
                return try DownloadStoreLoader.open(configuration)
            },
            setAside: { setAside.append($0) },
            defaults: defaults
        )

        XCTAssertEqual(result.recovery, .storeSetAside)
        XCTAssertTrue(defaults.bool(forKey: DownloadLibraryRebuilder.pendingKey), "the list is rebuilt from the files")
        XCTAssertEqual(setAside, [url])
        XCTAssertEqual(try result.container.mainContext.fetch(FetchDescriptor<DownloadedItem>()).count, 0)
    }

    /// Launched before first unlock, disk full, a locked database: the real
    /// store is left alone, this launch runs in memory, the next one retries.
    func testATransientFailureRunsInMemoryAndKeepsTheStore() throws {
        let url = try directory().appendingPathComponent("default.store")
        var onDiskAttempts = 0

        let result = DownloadStoreLoader.load(
            configuration: ModelConfiguration(url: url),
            open: { configuration in
                guard configuration.isStoredInMemoryOnly else {
                    onDiskAttempts += 1
                    throw self.cocoa(257)
                }
                return try DownloadStoreLoader.open(configuration)
            },
            setAside: { _ in XCTFail("a transient failure never sets the store aside") },
            defaults: try testDefaults()
        )

        XCTAssertEqual(result.recovery, .inMemory)
        XCTAssertEqual(onDiskAttempts, 1)
        XCTAssertNotNil(DownloadStoreLoader.notice(for: .inMemory), "the viewer is told")
    }

    func testWhenEvenTheReplacementFailsTheAppRunsInMemory() throws {
        let url = try directory().appendingPathComponent("default.store")

        let result = DownloadStoreLoader.load(
            configuration: ModelConfiguration(url: url),
            open: { configuration in
                guard configuration.isStoredInMemoryOnly else { throw self.cocoa(259) }
                return try DownloadStoreLoader.open(configuration)
            },
            setAside: { _ in },
            defaults: try testDefaults()
        )

        XCTAssertEqual(result.recovery, .inMemory)
    }

    /// #989 review: the store is set aside, then the fresh store also fails
    /// to open, so this launch runs in memory. The next launch opens an empty
    /// store with no recovery at all; the request written at set-aside time
    /// is the only thing that makes it rebuild the list from the files.
    func testASetAsideWhoseReopenFailsStillRebuildsOnTheNextLaunch() throws {
        let dir = try directory()
        let url = dir.appendingPathComponent("default.store")
        let root = dir.appendingPathComponent("Downloads", isDirectory: true)
        let video = root.appendingPathComponent("server-srv/ep1/video.mp4")
        try FileManager.default.createDirectory(at: video.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 7, count: 100).write(to: video)
        let defaults = try testDefaults()

        // Launch 1: corrupt; set aside; the reopen fails for a transient reason.
        var setAside: [URL] = []
        let first = DownloadStoreLoader.load(
            configuration: ModelConfiguration(url: url),
            open: { configuration in
                guard configuration.isStoredInMemoryOnly else {
                    throw setAside.isEmpty ? self.cocoa(259) : self.cocoa(257)
                }
                return try DownloadStoreLoader.open(configuration)
            },
            setAside: { setAside.append($0) },
            defaults: defaults
        )
        XCTAssertEqual(first.recovery, .inMemory)
        XCTAssertEqual(setAside, [url])
        XCTAssertTrue(defaults.bool(forKey: DownloadLibraryRebuilder.pendingKey), "asked for as soon as the store was set aside")
        XCTAssertFalse(DownloadLibraryRebuilder.shouldRebuild(recovery: first.recovery, defaults: defaults),
                       "never into an in-memory store")

        // Launch 2: a fresh, empty store opens normally.
        let second = DownloadStoreLoader.load(configuration: ModelConfiguration(url: url), setAside: { _ in
            XCTFail("a healthy store is never set aside")
        }, defaults: defaults)
        XCTAssertEqual(second.recovery, .none)
        XCTAssertTrue(DownloadLibraryRebuilder.shouldRebuild(recovery: second.recovery, defaults: defaults))
        let created = DownloadLibraryRebuilder.rebuild(
            root: root, knownServerIDs: ["srv"], in: second.container.mainContext, defaults: defaults
        )
        XCTAssertEqual(created, ["srv:ep1"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: video.path), "the file stays where it was")
    }

    func testAHealthyStoreOpensAsIs() throws {
        let url = try directory().appendingPathComponent("default.store")
        let result = DownloadStoreLoader.load(configuration: ModelConfiguration(url: url), setAside: { _ in
            XCTFail("a healthy store is never set aside")
        }, defaults: try testDefaults())
        XCTAssertEqual(result.recovery, .none)
        XCTAssertNil(DownloadStoreLoader.notice(for: .none))
    }

    func testSettingAsideRenamesTheStoreAndItsSideFiles() throws {
        let dir = try directory()
        let url = dir.appendingPathComponent("default.store")
        for suffix in ["", "-wal", "-shm"] {
            XCTAssertTrue(FileManager.default.createFile(atPath: url.path + suffix, contents: Data("x".utf8)))
        }

        try DownloadStoreLoader.setAside(url)

        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        XCTAssertFalse(names.contains("default.store"))
        XCTAssertEqual(names.filter { $0.hasPrefix("default.store.broken-") }.count, 3)
    }
}
