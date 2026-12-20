import XCTest
@testable import Sashimi

final class ActiveServerSearchTermTests: XCTestCase {
    /// The on-screen keyboard appends a space key; "Spider-Man " must search
    /// for "Spider-Man", punctuation intact.
    func testTheSearchTermIsTrimmedButKeepsPunctuation() {
        XCTAssertEqual(ActiveServerSearch.term(from: "Schitt's Creek "), "Schitt's Creek")
        XCTAssertEqual(ActiveServerSearch.term(from: " Spider-Man"), "Spider-Man")
        XCTAssertEqual(ActiveServerSearch.term(from: "Mission: Impossible"), "Mission: Impossible")
        XCTAssertEqual(ActiveServerSearch.term(from: "   "), "")
    }
}
