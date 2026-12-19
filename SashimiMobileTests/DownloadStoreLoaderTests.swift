import SwiftData
import XCTest
@testable import SashimiMobile

/// A downloads database that can't be opened must never stop the app from
/// launching (it used to end in fatalError, every launch).
@MainActor
final class DownloadStoreLoaderTests: XCTestCase {
    private struct Broken: Error {}

    private func directory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    func testAStoreThatFailsToOpenIsSetAsideAndReplaced() throws {
        let url = try directory().appendingPathComponent("default.store")
        var attempts = 0
        var setAside: [URL] = []

        let result = DownloadStoreLoader.load(
            configuration: ModelConfiguration(url: url),
            open: { configuration in
                attempts += 1
                if attempts == 1 { throw Broken() }
                return try DownloadStoreLoader.open(configuration)
            },
            setAside: { setAside.append($0) }
        )

        XCTAssertEqual(result.recovery, .storeSetAside)
        XCTAssertEqual(setAside, [url])
        XCTAssertEqual(try result.container.mainContext.fetch(FetchDescriptor<DownloadedItem>()).count, 0)
    }

    func testWhenNothingOnDiskOpensTheAppRunsInMemory() throws {
        let url = try directory().appendingPathComponent("default.store")

        let result = DownloadStoreLoader.load(
            configuration: ModelConfiguration(url: url),
            open: { configuration in
                guard configuration.isStoredInMemoryOnly else { throw Broken() }
                return try DownloadStoreLoader.open(configuration)
            },
            setAside: { _ in }
        )

        XCTAssertEqual(result.recovery, .inMemory)
    }

    func testAHealthyStoreOpensAsIs() throws {
        let url = try directory().appendingPathComponent("default.store")
        let result = DownloadStoreLoader.load(configuration: ModelConfiguration(url: url), setAside: { _ in
            XCTFail("a healthy store is never set aside")
        })
        XCTAssertEqual(result.recovery, .none)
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
