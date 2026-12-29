import SwiftData
import SwiftUI
import XCTest
@testable import SashimiMobile

/// #1220: the real Downloads page, read and pressed the way VoiceOver does.
/// The whole class is on the main actor, so its waits can't lose a failure.
@MainActor
final class DownloadFoldPageTests: XCTestCase {
    private var window: UIWindow?
    private var container: ModelContainer!
    /// Of its own for each test, so nothing is folded from another.
    private let server = "srv-\(UUID().uuidString)"

    /// SwiftUI describes its views only to a running assistive technology or
    /// UI test. This is the switch a UI test turns on.
    private static let canRead: Bool = {
        guard let library = dlopen("/usr/lib/libAccessibility.dylib", RTLD_NOW),
              let symbol = dlsym(library, "_AXSSetAutomationEnabled") else { return false }
        unsafeBitCast(symbol, to: (@convention(c) (Int32) -> Void).self)(1)
        return true
    }()

    override func setUp() async throws {
        XCTAssertTrue(Self.canRead, "no way to read the page")
        container = try ModelContainer(
            for: DownloadedItem.self, DownloadedSubtitle.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
    }

    override func tearDown() async throws {
        close()
        container = nil
    }

    // MARK: - The page

    private func finish(
        season: Int?, _ episodes: ClosedRange<Int>, server: String? = nil, name: String = "Tide"
    ) throws {
        for episode in episodes {
            let item = DownloadedItem(
                itemId: "\(name)-\(season ?? -1)-\(episode)", name: "\(name) \(season ?? -1)x\(episode)", itemType: .episode,
                quality: .high, serverID: server ?? self.server, seriesName: "Harbour", seasonNumber: season,
                episodeNumber: episode, runTimeTicks: 30_000_000_000, seriesId: "show"
            )
            item.status = .completed
            item.totalBytes = 500_000_000
            container.mainContext.insert(item)
        }
        try container.mainContext.save()
    }

    private func open() throws {
        close()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        // Tall, so that every row is there to read.
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 2400)
        window.rootViewController = UIHostingController(
            rootView: NavigationStack { DownloadsListView() }.modelContainer(container)
        )
        window.makeKeyAndVisible()
        self.window = window
    }

    private func close() {
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
    }

    private func elements(in object: NSObject) -> [NSObject] {
        if object.isAccessibilityElement { return [object] }
        let children: [Any]
        if let list = object as? UICollectionView {
            // A list describes only its headers itself; its rows are read from their cells.
            children = list.subviews.filter { !$0.isHidden && $0.alpha > 0 }.sorted { $0.frame.minY < $1.frame.minY }
        } else {
            let elements = object.accessibilityElements ?? (0..<max(0, min(object.accessibilityElementCount(), 1000)))
                .compactMap { object.accessibilityElement(at: $0) }
            children = elements.isEmpty ? (object as? UIView)?.subviews ?? [] : elements
        }
        return children.flatMap { ($0 as? NSObject).map(self.elements(in:)) ?? [] }
    }

    private var labels: [String] { window.map { elements(in: $0) }?.compactMap(\.accessibilityLabel) ?? [] }

    /// The episodes on the page, in order: "1x2".
    private func episodes(_ name: String = "Tide") -> [String] {
        labels.compactMap { label in
            guard !label.hasPrefix("Play "), let range = label.range(of: "\(name) ") else { return nil }
            return String(label[range.upperBound...].prefix { !$0.isWhitespace && $0 != "," })
        }
    }

    private func button(_ start: String, at index: Int = 0) -> NSObject? {
        let found = window.map { elements(in: $0) }?.filter {
            $0.accessibilityTraits.contains(.button) && $0.accessibilityLabel?.hasPrefix(start) == true
        } ?? []
        return found.indices.contains(index) ? found[index] : nil
    }

    private func press(_ start: String, at index: Int = 0) async throws {
        try await wait("a \(start) button") { self.button(start, at: index) != nil }
        _ = try XCTUnwrap(button(start, at: index)).accessibilityActivate()
    }

    /// The limit only ends a hang; failing stops the test.
    private func wait(_ what: String, until isTrue: () -> Bool) async throws {
        for _ in 0..<200 where !isTrue() { try await Task.sleep(for: .milliseconds(50)) }
        guard isTrue() else {
            throw NSError(domain: "Downloads", code: 1, userInfo: [NSLocalizedDescriptionKey: "\(what), but the page has \(labels)"])
        }
    }

    // MARK: - Folding

    func testAFoldedSeasonStaysFoldedAndKeepsCounting() async throws {
        try finish(season: 1, 1...2)
        try finish(season: 2, 1...1)
        try open()
        try await wait("everything starts unfolded") { episodes() == ["1x1", "1x2", "2x1"] }

        try await press("Season 1, 2 episodes")
        try await wait("only season 1 is folded") { episodes() == ["2x1"] }
        XCTAssertEqual(button("Season 1")?.accessibilityValue, "Collapsed")
        XCTAssertEqual(button("Season 1")?.accessibilityHint, "Shows the episodes")
        XCTAssertEqual(button("Season 2")?.accessibilityValue, "Expanded")

        try finish(season: 1, 3...3)
        try await wait("the new episode is counted") { button("Season 1, 3 episodes") != nil }
        XCTAssertEqual(episodes(), ["2x1"], "and doesn't unfold the season")

        try open()
        try await wait("it is still folded on the next visit") { button("Season 1, 3 episodes") != nil && episodes() == ["2x1"] }
        try await press("Season 1")
        try await wait("and unfolds") { episodes() == ["1x1", "1x2", "1x3", "2x1"] }
    }

    func testAShowWithOneSeasonFoldsByItsHeader() async throws {
        try finish(season: 1, 1...2)
        try open()
        try await wait("the episodes are there") { episodes() == ["1x1", "1x2"] }
        XCTAssertNil(button("Season 1"), "one season needs no row")

        try await press("Harbour")
        try await wait("the show is folded") { episodes().isEmpty }
        XCTAssertEqual(button("Harbour")?.accessibilityValue, "Collapsed")
        XCTAssertTrue(labels.contains("Harbour, 2 episodes"), "\(labels)")
    }

    /// The same show on two servers is two shows.
    func testFoldingLeavesTheOtherServersShowAlone() async throws {
        try finish(season: 1, 1...1, name: "Tide")
        try finish(season: 1, 1...1, server: "other-\(server)", name: "Ebb")
        try open()
        try await wait("both are there") { episodes("Tide") == ["1x1"] && episodes("Ebb") == ["1x1"] }
        try await press("Harbour")
        try await wait("one is folded") { episodes("Tide").count + episodes("Ebb").count == 1 }
        try await press("Harbour", at: 1)
        try await wait("then the other") { episodes("Tide").isEmpty && episodes("Ebb").isEmpty }
    }

    func testSpecialsAndEpisodesWithoutASeasonComeLast() async throws {
        try finish(season: nil, 1...1)
        try finish(season: 0, 1...1)
        try finish(season: 2, 1...1)
        try open()
        try await wait("in order") { episodes() == ["2x1", "0x1", "-1x1"] }
        XCTAssertNotNil(button("Specials, 1 episode"))
        XCTAssertNotNil(button("Other Episodes, 1 episode"))
    }

    // MARK: - Editing

    /// Nothing hidden may be deleted without showing in the counts.
    func testAFoldedSeasonIsSelectedAsAWholeAndCounted() async throws {
        try finish(season: 1, 1...3)
        try finish(season: 2, 1...1)
        try open()
        try await press("Season 1")
        try await wait("folded") { episodes() == ["2x1"] }

        try await press("Edit")
        try await wait("editing") { button("Done") != nil }
        try await press("Season 1")
        try await wait("all three are chosen") { button("Season 1, 3 of 3 selected") != nil }
        XCTAssertTrue(try XCTUnwrap(button("Season 1, 3 of 3 selected")).accessibilityTraits.contains(.selected))
        XCTAssertNotNil(button("Delete 3 ("), "\(labels)")
        XCTAssertTrue(labels.contains("Harbour, 3 of 4 selected"), "the show says so too: \(labels)")
        XCTAssertEqual(episodes(), ["2x1"], "selecting doesn't unfold")

        // Finished meanwhile, out of sight: not selected, and the row says so.
        try finish(season: 1, 4...4)
        try await wait("the new one isn't chosen") { button("Season 1, 3 of 4 selected") != nil }
        XCTAssertNotNil(button("Delete 3 ("), "\(labels)")

        // Deleted elsewhere: the season and its row go, and so does the choice.
        let gone = try container.mainContext.fetch(FetchDescriptor<DownloadedItem>()).filter { $0.seasonNumber == 1 }
        gone.forEach { container.mainContext.delete($0) }
        try container.mainContext.save()
        try await wait("season 1 is gone") { button("Season 1") == nil && button("Delete 3 (") == nil }
        XCTAssertEqual(episodes(), ["2x1"])
    }

    func testAFoldedSeasonUnfoldsWhileEditing() async throws {
        try finish(season: 1, 1...2)
        try finish(season: 2, 1...1)
        try open()
        try await press("Season 1")
        try await wait("folded") { episodes() == ["2x1"] }
        try await press("Edit")
        // The row itself selects now; the arrow beside it folds.
        try await wait("the arrow is a button of its own") { button("Season 1", at: 1)?.accessibilityValue == "Collapsed" }
        try await press("Season 1", at: 1)
        try await wait("unfolded, nothing chosen") { episodes() == ["1x1", "1x2", "2x1"] && button("Delete 2") == nil }
    }
}
