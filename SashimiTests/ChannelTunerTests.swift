import XCTest
@testable import Sashimi

/// Tuning a SashimiTV channel from Home or the Guide (#994): one tune at a
/// time, and a programme that can't be fetched says so.
@MainActor
final class ChannelTunerTests: XCTestCase {
    @MainActor
    private final class Counter {
        var count = 0
    }

    private let context = ChannelPlaybackContext(channelID: "c1", startPositionSeconds: 30,
                                                 endsAt: Date(timeIntervalSince1970: 2_000_000_000), nextItemID: nil)

    private func item(_ id: String) throws -> BaseItemDto {
        try JSONDecoder().decode(BaseItemDto.self, from: Data("{\"Id\":\"\(id)\",\"Name\":\"\(id)\",\"Type\":\"Episode\"}".utf8))
    }

    func testASecondPressWhileTuningIsIgnored() async throws {
        let tuner = ChannelTuner()
        let show = try item("show")
        let resolves = Counter()
        let first = Task {
            await tuner.tune(channelID: "c1", resolve: {
                resolves.count += 1
                try? await Task.sleep(for: .milliseconds(200))
                return (itemID: "show", context: self.context)
            }, item: { _ in show })
        }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(tuner.tuningChannelID, "c1", "the card shows its spinner")

        let second = await tuner.tune(channelID: "c1", resolve: {
            resolves.count += 1
            return (itemID: "show", context: self.context)
        }, item: { _ in show })

        XCTAssertEqual(second, .busy)
        let firstOutcome = await first.value
        XCTAssertEqual(firstOutcome, .tuned(TunedChannel(item: show, context: context)))
        XCTAssertEqual(resolves.count, 1, "the second press started nothing")
        XCTAssertNil(tuner.tuningChannelID, "free again once the first tune ends")
    }

    func testAProgrammeThatCannotBeFetchedFails() async {
        struct Failure: Error {}
        let tuner = ChannelTuner()
        let outcome = await tuner.tune(channelID: "c1", resolve: { (itemID: "show", context: self.context) },
                                       item: { _ in throw Failure() })
        XCTAssertEqual(outcome, .failed)
        XCTAssertNil(tuner.tuningChannelID)
    }

    func testAnOffAirChannelSaysSo() async {
        let tuner = ChannelTuner()
        let outcome = await tuner.tune(channelID: "c1", resolve: { nil }, item: { _ in throw CancellationError() })
        XCTAssertEqual(outcome, .offAir)
    }
}
