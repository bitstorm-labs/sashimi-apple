import SwiftUI
import XCTest
@testable import Sashimi

/// #1115: the end of a sign-in error, which says what to check, was cut off.
@MainActor
final class SignInMessageTests: XCTestCase {
    private static let languages = ["en", "de", "es", "fr", "ja", "pt-BR"]
    private static let failures: [SignInFailure] = [
        .unreachable, .connectionRefused, .certificateRejected, .timedOut, .wrongCredentials, .notAllowed
    ]
    private static let formWidth: CGFloat = 600

    /// In a form with no height left to give, in every language.
    func testEveryFailureIsShownWholeWhenTheFormIsFull() throws {
        for language in Self.languages {
            for failure in Self.failures {
                let text = try translated(failure.message, language)
                let needed = height(Text(text).font(.callout).multilineTextAlignment(.center)
                    .frame(width: Self.formWidth + 2 * SignInMessage.overhang))
                XCTAssertEqual(heightInFullForm(SignInMessage(text: text)), needed, accuracy: 1, "\(language): \(text)")
                XCTAssertLessThanOrEqual(needed, height(Text("X\nX\nX").font(.callout)) + 1, "\(language): \(text)")
            }
        }
    }

    /// The fault itself: without `SignInMessage` the same form cuts the text.
    func testAPlainTextIsCutInThatForm() throws {
        let text = try translated(SignInFailure.timedOut.message, "de")
        let needed = height(Text(text).font(.callout).frame(width: Self.formWidth))
        XCTAssertLessThan(heightInFullForm(Text(text).font(.callout)), needed - 1)
    }

    private func translated(_ english: String, _ language: String) throws -> String {
        let path = try XCTUnwrap(Bundle.main.path(forResource: language, ofType: "lproj"), language)
        let text = try XCTUnwrap(Bundle(path: path)).localizedString(forKey: english, value: "", table: nil)
        XCTAssertFalse(text.isEmpty, "\(language): \(english)")
        return text
    }

    private func height(_ view: some View) -> CGFloat {
        UIHostingController(rootView: view.fixedSize()).sizeThatFits(in: CGSize(width: 4000, height: 4000)).height
    }

    /// The height `message` gets between rows that leave it one line.
    private func heightInFullForm(_ message: some View) -> CGFloat {
        var measured: CGFloat = 0
        let form = VStack(spacing: 0) {
            Color.clear.frame(height: 300)
            message.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { measured = $0 }
            Color.clear.frame(height: 300)
        }
        .frame(width: Self.formWidth, height: 640)
        let host = UIHostingController(rootView: form)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080))
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        host.view.layoutIfNeeded()
        for _ in 0..<20 where measured == 0 { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        return measured
    }
}
