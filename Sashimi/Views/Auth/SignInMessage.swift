import SwiftUI

/// Why a sign-in failed, under the form. Always shown whole: the end of these
/// messages says what to check, and a plain Text is cut to one line when the
/// form fills the screen (#1115). Wider than the form, so even the longest
/// translation takes two or three lines and the buttons below stay on screen.
struct SignInMessage: View {
    /// How far it reaches past the form on each side.
    static let overhang: CGFloat = 200

    let text: String
    var font: Font = .callout

    var body: some View {
        Text(text)
            .font(font)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, -Self.overhang)
    }
}
