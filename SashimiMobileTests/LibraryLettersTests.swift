import XCTest
@testable import SashimiMobile

/// Foundation has one too.
private typealias SortOrder = SashimiMobile.SortOrder

/// #1008: a library's sort direction, and the letters beside a library sorted
/// by name.
final class LibraryLettersTests: XCTestCase {
    /// Sort titles in the server's order; the name is not what it files by.
    private func items(_ sortNames: [String]) throws -> [BaseItemDto] {
        try sortNames.enumerated().map { index, sortName in
            let json = ["Id": "\(index)", "Name": "The Name", "SortName": sortName, "Type": "Movie"]
            return try JSONDecoder().decode(BaseItemDto.self, from: JSONEncoder().encode(json))
        }
    }

    private func place(_ letter: String, _ sortNames: [String], _ order: SortOrder = .ascending, all: Bool = true) throws -> String? {
        let target = LibraryLetters.target(for: letter, in: try items(sortNames), order: order, isAllLoaded: all)
        return target.map { sortNames[Int($0.id) ?? 0] }
    }

    // MARK: Direction

    func testTheNewestAndTheBestComeFirst() {
        var sort = LibrarySortChoice()
        XCTAssertEqual(sort.order, .ascending, "names from A")
        for (option, order) in [(LibrarySortOption.dateAdded, SortOrder.descending), (.releaseDate, .descending),
                                (.rating, .descending), (.runtime, .ascending), (.name, .ascending)] {
            sort.option = option
            XCTAssertEqual(sort.order, order, option.rawValue)
        }
    }

    func testAChosenDirectionStaysWhenTheFieldChanges() {
        var sort = LibrarySortChoice()
        sort.option = .dateAdded
        sort.toggleOrder()
        XCTAssertEqual(sort.order, .ascending, "the oldest first, as chosen")
        sort.option = .rating
        XCTAssertEqual(sort.order, .ascending)
        sort.toggleOrder()
        sort.option = .name
        XCTAssertEqual(sort.order, .descending)
    }

    // MARK: Where a letter goes

    private let library = ["0000002001 odyssey", "[rec]", "abyss", "batman", "écran", "toy story", "ultimate gift", "яма"]

    func testALetterGoesToItsFirstTitle() throws {
        XCTAssertEqual(try place("A", library), "abyss")
        XCTAssertEqual(try place("E", library), "écran")
        XCTAssertEqual(try place("U", library), "ultimate gift")
        XCTAssertEqual(try place("#", library), "0000002001 odyssey")
    }

    func testALetterWithoutTitlesGoesToTheNextOne() throws {
        XCTAssertEqual(try place("C", library), "écran")
        XCTAssertEqual(try place("Z", library), "яма")
        XCTAssertEqual(try place("Z", ["abyss", "batman"]), "batman", "past the end: the last title")
    }

    func testFromZToAItGoesTheOtherWay() throws {
        let reversed = Array(library.reversed())
        XCTAssertEqual(LibraryLetters.shown(.descending).first, "Z")
        XCTAssertEqual(try place("U", reversed, .descending), "ultimate gift")
        XCTAssertEqual(try place("Z", reversed, .descending), "ultimate gift", "not what comes before Z")
        XCTAssertEqual(try place("C", reversed, .descending), "batman")
        XCTAssertEqual(try place("#", reversed, .descending), "[rec]")
    }

    func testALetterFurtherDownThanWhatIsLoadedNeedsTheRest() throws {
        XCTAssertNil(try place("T", ["abyss", "batman"], all: false))
        XCTAssertEqual(try place("B", ["abyss", "carol"], all: false), "carol", "B would have come before it")
        XCTAssertNil(try place("T", ["¿qué?", "abyss"], all: false), "a sign is no letter past T")
        // Folders come first in a mixed library.
        XCTAssertEqual(try place("D", ["kids", "abyss", "dune"], all: false), "dune")
        XCTAssertEqual(try place("C", ["zoo", "abyss", "dune"]), "dune", "not the folder at the top")
    }

    func testTheLettersAreOnlyBesideALongListInNameOrder() {
        var sort = LibrarySortChoice()
        XCTAssertTrue(LibraryLetters.isOffered(sort, searchText: "", totalCount: 50))
        XCTAssertFalse(LibraryLetters.isOffered(sort, searchText: "", totalCount: 49))
        XCTAssertFalse(LibraryLetters.isOffered(sort, searchText: "a", totalCount: 500))
        sort.option = .dateAdded
        XCTAssertFalse(LibraryLetters.isOffered(sort, searchText: "", totalCount: 500))
    }

    // MARK: The strip

    @MainActor
    func testTheLetterUnderTheFingerIsTheOneDrawnThere() {
        XCTAssertEqual(LetterIndex.index(at: 13, height: 270, count: 27), 1)
        XCTAssertEqual(LetterIndex.index(at: -40, height: 270, count: 27), 0)
        XCTAssertEqual(LetterIndex.index(at: 900, height: 270, count: 27), 26)
    }

    /// An iPhone on its side has no room for 27 letters.
    @MainActor
    func testALowStripWritesOutOnlySomeLetters() {
        XCTAssertEqual(LetterIndex.labelStep(height: 594, count: 27), 1)
        let step = LetterIndex.labelStep(height: 250, count: 27)
        XCTAssertEqual(step, 2)
        let written = (0..<27).filter { LetterIndex.isLabel($0, step: step, count: 27) }
        XCTAssertEqual(written.first, 0)
        XCTAssertEqual(written.last, 26)
        XCTAssertTrue(zip(written, written.dropFirst()).allSatisfy { $1 - $0 >= step })
    }
}
