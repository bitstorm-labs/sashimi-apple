import XCTest
@testable import Sashimi

/// The Resume Threshold setting never asks (#994): the player resumes on its
/// own past the threshold and starts over below it, and 0 resumes from any
/// saved position. The labels say so; the stored values are unchanged.
final class ResumeThresholdLabelTests: XCTestCase {
    func testZeroIsAlwaysResumeAsOnIPhone() {
        XCTAssertEqual(ResumeThresholdSettingsView.label(for: 0), String(localized: "Always resume"))
    }

    func testTheCaptionDoesNotPromiseAPrompt() {
        XCTAssertFalse(ResumeThresholdSettingsView.caption.localizedCaseInsensitiveContains("ask"),
                       "nothing asks: \(ResumeThresholdSettingsView.caption)")
    }

    func testTheStoredValuesAreUnchanged() {
        XCTAssertEqual(ResumeThresholdSettingsView.thresholdOptions.map(\.value), SettingsSync.resumeThresholds)
    }

    func testOtherValuesKeepTheirNames() {
        XCTAssertEqual(ResumeThresholdSettingsView.label(for: 30), String(localized: "30 seconds"))
        XCTAssertEqual(ResumeThresholdSettingsView.label(for: 600), String(localized: "10 minutes"))
    }
}

/// What the player does with the threshold (#1070): what the labels and the
/// caption promise.
@MainActor
final class ResumeThresholdPlaybackTests: XCTestCase {
    func testAlwaysResumeResumesFromAnySavedPosition() async throws {
        let start = try await startPosition(savedAt: 1, threshold: 0)
        XCTAssertEqual(start, 1)
    }

    func testLessThanTheThresholdStartsFromTheBeginning() async throws {
        let start = try await startPosition(savedAt: 29, threshold: 30)
        XCTAssertEqual(start, 0)
    }

    func testMoreThanTheThresholdResumes() async throws {
        let start = try await startPosition(savedAt: 31, threshold: 30)
        XCTAssertEqual(start, 31)
    }

    /// Where the player starts a film saved `savedAt` seconds in.
    private func startPosition(savedAt seconds: Int64, threshold: Int) async throws -> Double? {
        setPlayerEngine(.mpv)
        let saved = PlaybackSettings.shared.resumeThresholdSeconds
        PlaybackSettings.shared.resumeThresholdSeconds = threshold
        addTeardownBlock { @MainActor in PlaybackSettings.shared.resumeThresholdSeconds = saved }
        let movie = try JSONDecoder().decode(BaseItemDto.self, from: Data(#"""
            {"Id":"m","Name":"m","Type":"Movie","RunTimeTicks":72000000000,
             "UserData":{"PlaybackPositionTicks":\#(seconds * 10_000_000)}}
            """#.utf8))
        let source = try JSONDecoder().decode(MediaSourceInfo.self, from: Data(#"""
            {"Id":"m","Container":"mkv","SupportsDirectPlay":true,"MediaStreams":[{"Type":"Video","Index":0,"VideoRangeType":"SDR"}]}
            """#.utf8))
        let client = FakeMediaServerClient(kind: .jellyfin)
        await client.configure {
            $0.items = ["m": movie]
            $0.playbackInfo = PlaybackInfoResponse(mediaSources: [source], playSessionId: "s")
            $0.playbackURL = URL(fileURLWithPath: "/nonexistent/resume-threshold.mkv")
        }
        let engine = FakePlaybackEngine(kind: .mpv)
        let vm = PlayerViewModel(client: client)
        vm.makePlaybackEngine = { _ in engine }
        vm.mpvAvailable = true
        vm.displaySupportsDolbyVision = { false }
        await vm.loadMedia(item: movie)
        await vm.stop()
        return engine.loads.first?.start
    }
}
