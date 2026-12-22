import AVFAudio
import XCTest
@testable import Sashimi

/// #1022: mpv sizes its audio output when it opens it, so a surround title has
/// to reopen it when sound moves to another device.
@MainActor
final class MPVAudioRouteMonitorTests: XCTestCase {
    private typealias Output = MPVAudioRouteMonitor.Output
    private let receiver = Output(type: "HDMI", id: "tv")
    private let headphones = Output(type: "BluetoothA2DP", id: "airpods")

    private final class Route {
        var outputs: [MPVAudioRouteMonitor.Output]
        var channels: Int?
        var reloads = 0
        init(_ outputs: [MPVAudioRouteMonitor.Output], channels: Int?) {
            self.outputs = outputs
            self.channels = channels
        }
    }

    private let center = NotificationCenter()

    private func monitor(_ route: Route) -> MPVAudioRouteMonitor {
        MPVAudioRouteMonitor(center: center, outputs: { route.outputs }, sourceChannels: { route.channels },
                             reload: { route.reloads += 1 })
    }

    private func change(_ route: Route, to outputs: [Output]) async throws {
        route.outputs = outputs
        center.post(name: AVAudioSession.routeChangeNotification, object: nil)
        try await Task.sleep(for: .milliseconds(20))
    }

    func testHeadphonesDuringASurroundTitleReopenTheOutput() async throws {
        let route = Route([receiver], channels: 6)
        let monitor = monitor(route)
        try await change(route, to: [])
        XCTAssertEqual(route.reloads, 0, "nowhere to open it yet")
        try await change(route, to: [headphones])
        XCTAssertEqual(route.reloads, 1)
        try await change(route, to: [receiver])
        XCTAssertEqual(route.reloads, 2, "and back to surround")
        withExtendedLifetime(monitor) {}
    }

    /// Opening the output sets the category and channel count, which the
    /// session reports as a route change of its own.
    func testTheReloadDoesNotStartItselfAgain() async throws {
        let route = Route([receiver], channels: 8)
        let monitor = monitor(route)
        try await change(route, to: [headphones])
        try await change(route, to: [headphones])
        XCTAssertEqual(route.reloads, 1)
        withExtendedLifetime(monitor) {}
    }

    func testAStereoTitleIsLeftAlone() async throws {
        let route = Route([receiver], channels: 2)
        let monitor = monitor(route)
        try await change(route, to: [headphones])
        XCTAssertEqual(route.reloads, 0)
        withExtendedLifetime(monitor) {}
    }
}
