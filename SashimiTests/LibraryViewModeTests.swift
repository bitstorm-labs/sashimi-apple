import XCTest
@testable import Sashimi

/// #497: library view modes, remembered per library on this device.
final class LibraryViewModeTests: XCTestCase {
    private let suite = "LibraryViewModeTests"
    private lazy var defaults = UserDefaults(suiteName: suite) ?? .standard

    override func setUp() {
        super.setUp()
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    func testEveryLibraryStartsAsPosterAndRemembersItsOwnMode() {
        XCTAssertEqual(LibraryViewModeStore.mode(for: "movies", defaults: defaults), .poster)
        LibraryViewModeStore.set(.infoList, for: "movies", defaults: defaults)
        LibraryViewModeStore.set(.thumbnails, for: "shows", defaults: defaults)
        XCTAssertEqual(LibraryViewModeStore.mode(for: "movies", defaults: defaults), .infoList)
        XCTAssertEqual(LibraryViewModeStore.mode(for: "shows", defaults: defaults), .thumbnails)
        XCTAssertEqual(LibraryViewModeStore.mode(for: "music", defaults: defaults), .poster)
    }

    func testAnUnknownStoredModeFallsBackToPoster() {
        defaults.set("banner", forKey: LibraryViewModeStore.key(libraryID: "movies"))
        XCTAssertEqual(LibraryViewModeStore.mode(for: "movies", defaults: defaults), .poster)
    }

    func testOnlyTheListModesAreRows() {
        XCTAssertEqual(LibraryViewMode.allCases.filter(\.isList), [.infoList, .list])
        XCTAssertEqual(Set(LibraryViewMode.allCases.map(\.systemImage)).count, 4, "each mode has its own icon")
    }

    func testTheInfoLineLeavesOutWhatTheItemDoesNotHave() throws {
        func item(_ json: String) throws -> BaseItemDto {
            try JSONDecoder().decode(BaseItemDto.self, from: Data(json.utf8))
        }
        let full = try item(#"{"Id":"m","Name":"Arrival","Type":"Movie","ProductionYear":2016,"RunTimeTicks":69600000000,"CommunityRating":7.94}"#)
        let line = LibraryItemRow.metadata(for: full)
        XCTAssertTrue(line.hasPrefix("2016 · "), line)
        XCTAssertTrue(line.hasSuffix(" · 7.9"), line)
        XCTAssertEqual(LibraryItemRow.metadata(for: try item(#"{"Id":"x","Name":"X","Type":"Movie"}"#)), "")
        XCTAssertEqual(LibraryItemRow.metadata(for: try item(#"{"Id":"y","Name":"Y","Type":"Movie","ProductionYear":1999}"#)), "1999")
    }
}
