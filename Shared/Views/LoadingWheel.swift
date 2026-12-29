import SwiftUI

/// A spinning wheel with nothing written beside it. By itself VoiceOver has no
/// name for one (#943).
struct LoadingWheel: View {
    var body: some View {
        ProgressView()
            .accessibilityLabel("Loading...")
    }
}
