import SwiftUI
import XCTest
@testable import SashimiMobile

/// What the player on screen does when Picture in Picture ends while the app
/// is in the background (#1070). `MobileAuditFixesTests` covers the rule; this
/// is the real player following it.
@MainActor
final class PictureInPictureEndTests: XCTestCase {
    func testOnlyClosingPictureInPictureInTheBackgroundClosesThePlayer() async throws {
        let pictureInPicture = PictureInPictureModel()
        var timesAsked = 0
        pictureInPicture.appIsInBackground = {
            timesAsked += 1
            return true
        }
        let shown = Shown()
        let item = try JSONDecoder().decode(BaseItemDto.self, from: Data(#"{"Id":"pip","Name":"Movie","Type":"Movie"}"#.utf8))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(
            rootView: Presenter(shown: shown, item: item, pictureInPicture: pictureInPicture)
        )
        window.makeKeyAndVisible()
        hideOnceUncovered(window) { shown.isPresented = false }
        shown.isPresented = true
        try await wait("the player is up") {
            let player = window.rootViewController?.presentedViewController
            return player != nil && player?.isBeingPresented == false
        }

        // Back to the app from Picture in Picture: the player carries on.
        try await wait("the end is looked at") {
            timesAsked > 0 || Self.end(pictureInPicture, byRestore: true, active: pictureInPicture.isActive)
        }
        XCTAssertTrue(shown.isPresented, "restored, and closed all the same")

        // Its X: nothing would bring this player back.
        try await wait("the player closes") {
            !shown.isPresented || Self.end(pictureInPicture, byRestore: false, active: pictureInPicture.isActive)
        }
    }

    /// Starts Picture in Picture, or ends it if it is on: a step per look, so
    /// that the player sees each. False, for `wait` to go on.
    private static func end(_ model: PictureInPictureModel, byRestore: Bool, active: Bool) -> Bool {
        if active {
            if byRestore { model.pictureInPictureWillRestore() }
            model.pictureInPictureDidStop()
        } else {
            model.pictureInPictureWillStart()
        }
        return false
    }

    // XCTestCase offers its methods to Objective-C, which can't take this one.
    @nonobjc private func wait(_ what: String, until done: () -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(15)
        while ContinuousClock.now < end {
            if done() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("never: \(what)")
    }

    private final class Shown: ObservableObject { @Published var isPresented = false }

    private struct Presenter: View {
        @ObservedObject var shown: Shown
        let item: BaseItemDto
        let pictureInPicture: PictureInPictureModel
        var body: some View {
            Text("under").fullScreenCover(isPresented: $shown.isPresented) {
                MobilePlayerView(item: item, pictureInPicture: pictureInPicture)
            }
        }
    }
}
