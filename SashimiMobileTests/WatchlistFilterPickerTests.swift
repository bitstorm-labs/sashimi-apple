import SwiftUI
import XCTest
@testable import SashimiMobile

/// All | Available over the Watchlist's titles on iPhone, iPad and Mac (#1267).
@MainActor
final class WatchlistFilterPickerTests: XCTestCase {
    private var window: UIWindow?
    private var savedFilter: String?

    override func setUp() async throws {
        XCTAssertTrue(ScreenReader.isOn, "no way to read the page")
        savedFilter = UserDefaults.standard.string(forKey: "watchlistFilter")
        UserDefaults.standard.removeObject(forKey: "watchlistFilter")
        JellyfinRouteStub.reset()
        JellyfinRouteStub.routes["GET /Users/u1/Items"] = (200, #"""
        {"Items":[{"Id":"i1","Name":"Harbour Lights","Type":"Movie","ProductionYear":2024}],"TotalRecordCount":1}
        """#)
        JellyfinClient.testURLProtocolClasses = [JellyfinRouteStub.self]
        await JellyfinClient.shared.remakeSessionsForTesting()
        await JellyfinClient.shared.configure(
            serverURL: try XCTUnwrap(URL(string: "http://filter.stub")), accessToken: "t", userId: "u1")
        WatchlistStore.shared.reset()
    }

    override func tearDown() async throws {
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
        WatchlistStore.shared.reset()
        JellyfinClient.testURLProtocolClasses = []
        await JellyfinClient.shared.clearCredentials()
        await JellyfinClient.shared.remakeSessionsForTesting()
        JellyfinRouteStub.reset()
        UserDefaults.standard.set(savedFilter, forKey: "watchlistFilter")
    }

    func testAvailableLeavesOutWhatTheServerLacksAndIsRemembered() async throws {
        serve([missing("m1", "Paper Moons"), onServer, missing("m2", "Glass Orchard")])
        try await open(size: CGSize(width: 393, height: 852))
        try await waitUntil("the picker is there") { self.picker != nil }
        let picker = try XCTUnwrap(picker)
        XCTAssertEqual((0..<picker.numberOfSegments).map { picker.titleForSegment(at: $0) }, ["All", "Available"])
        XCTAssertEqual(picker.selectedSegmentIndex, 0)
        XCTAssertEqual(selectedPart, "All")
        XCTAssertNotNil(poster("Paper Moons"))
        XCTAssertEqual(heading, "Paper Moons")
        try await keepPicture("watchlist-iphone-all")

        choose(1)
        try await waitUntil("the others are gone") { self.poster("Paper Moons") == nil && self.poster("Glass Orchard") == nil }
        XCTAssertNotNil(poster("Harbour Lights"))
        try await waitUntil("the Spotlight shows a title that is shown") { self.heading == "Harbour Lights" }
        try await waitUntil("Available is read as selected") { self.selectedPart == "Available" }
        try await waitUntil("the count line follows") { self.element("WATCHLIST · 1 OF 3 TITLES") != nil }
        XCTAssertEqual(UserDefaults.standard.string(forKey: "watchlistFilter"), "available")
        try await keepPicture("watchlist-iphone-available")

        try await open(size: CGSize(width: 1180, height: 820))
        try await waitUntil("the next visit is filtered too") { self.poster("Harbour Lights") != nil }
        XCTAssertNil(poster("Paper Moons"))
        try await waitUntil("its picker is on Available") { self.picker?.selectedSegmentIndex == 1 }
        try await keepPicture("watchlist-ipad-available")
    }

    func testWithNothingAvailableThePickerStays() async throws {
        UserDefaults.standard.set("available", forKey: "watchlistFilter")
        serve([missing("m1", "Paper Moons")])
        try await open(size: CGSize(width: 393, height: 852))
        try await waitUntil("it says so") { self.element("Nothing on your Watchlist is on this server yet.") != nil }
        try await waitUntil("the picker is there, on Available") { self.picker?.selectedSegmentIndex == 1 }
        XCTAssertNil(poster("Paper Moons"))
        try await keepPicture("watchlist-iphone-nothing-available")

        choose(0)
        try await waitUntil("everything is back") { self.poster("Paper Moons") != nil }
        try await waitUntil("nothing to tell apart: no picker") { self.picker == nil }
    }

    func testAnEmptyWatchlistHasNoPicker() async throws {
        UserDefaults.standard.set("available", forKey: "watchlistFilter")
        serve([])
        try await open(size: CGSize(width: 393, height: 852))
        try await waitUntil("its own text") {
            self.element("Nothing on your Watchlist yet. Use Add to List on any movie or show.") != nil
        }
        XCTAssertNil(picker)
    }

    // MARK: - Helpers

    private let onServer = #"{"id":"a","type":"Movie","title":"Harbour Lights","year":2024,"tmdbId":"1","itemId":"i1"}"#

    private func missing(_ id: String, _ title: String) -> String {
        #"{"id":"\#(id)","type":"Movie","title":"\#(title)","year":2023}"#
    }

    private func serve(_ entries: [String]) {
        JellyfinRouteStub.routes["GET /SashimiLists/Watchlist"] =
            (200, #"{"cardDismissed":true,"entries":[\#(entries.joined(separator: ","))]}"#)
    }

    private func open(size: CGSize) async throws {
        window?.isHidden = true
        window?.rootViewController = nil
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        self.window = window
        try await ScreenReader.present(NavigationStack { MobileWatchlistView() }.preferredColorScheme(.dark), in: window)
    }

    private var picker: UISegmentedControl? {
        func find(in view: UIView) -> UISegmentedControl? {
            (view as? UISegmentedControl) ?? view.subviews.lazy.compactMap(find).first
        }
        return window.flatMap(find)
    }

    private func choose(_ index: Int) {
        picker?.selectedSegmentIndex = index
        picker?.sendActions(for: .valueChanged)
    }

    /// The part of the picker VoiceOver calls selected.
    private var selectedPart: String? {
        picker.flatMap { ScreenReader.elements(in: $0).first { $0.accessibilityTraits.contains(.selected) }?.accessibilityLabel }
    }

    private func element(_ label: String) -> NSObject? {
        window.flatMap { ScreenReader.elements(in: $0).first { $0.accessibilityLabel == label } }
    }

    /// Posters say what a tap does.
    private func poster(_ title: String) -> NSObject? {
        window.flatMap {
            ScreenReader.elements(in: $0).first { $0.accessibilityHint != nil && $0.accessibilityLabel?.hasPrefix(title) == true }
        }
    }

    /// The Spotlight's title.
    private var heading: String? {
        window.flatMap { ScreenReader.headings(in: $0).first { $0 != WatchlistText.name } }
    }

    private struct NotReached: Error {}

    private func waitUntil(_ what: String, line: UInt = #line, _ condition: () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        let labels = window.map { ScreenReader.elements(in: $0).compactMap(\.accessibilityLabel) } ?? []
        XCTFail("Never happened: \(what). On screen: \(labels)", line: line)
        throw NotReached()
    }

    private func keepPicture(_ name: String) async throws {
        guard let window else { return }
        try await Task.sleep(for: .seconds(1)) // what just changed fades in
        let picture = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let attachment = XCTAttachment(image: picture)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let folder = ProcessInfo.processInfo.environment["SNAPSHOT_DIR"] {
            try? picture.pngData()?.write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(name).png"))
        }
    }
}
