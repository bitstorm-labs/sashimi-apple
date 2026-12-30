import SwiftUI

/// A channel that could not be opened. Each try that fails is a new one, so
/// the same message is shown and said again.
struct ChannelTuneFailure: Equatable {
    let id = UUID()
    let channelName: String

    @MainActor var message: String { ChannelTuner.failureMessage(channelName: channelName) }
}

/// "Couldn't tune to Sea TV. Try again." for a few seconds, drawn like Home's
/// other short messages.
struct ChannelTuneFailureToast: View {
    @Binding var failure: ChannelTuneFailure?

    /// As long as on the Apple TV.
    private static let visibleFor: Duration = .seconds(4)

    var body: some View {
        // The group is there without a failure too, so the first one is a change.
        ZStack {
            if let failure {
                toast(failure.message)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .task(id: failure.id) {
                        try? await Task.sleep(for: Announcement.visibleFor(Self.visibleFor))
                        guard !Task.isCancelled else { return }
                        self.failure = nil
                    }
            }
        }
        .motion(.easeInOut, value: failure)
        .onChange(of: failure) { _, failure in
            if let failure { Announcement.post(failure.message) }
        }
    }

    private func toast(_ message: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .accessibilityHidden(true)
            Text(message)
                .font(MobileTypography.body)
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22))
        .frame(maxWidth: 640)
        .padding(.horizontal, MobileSpacing.md)
    }
}

extension View {
    /// Shows a failed tune at the top of a page with channels.
    func channelTuneFailure(_ failure: Binding<ChannelTuneFailure?>) -> some View {
        overlay(alignment: .top) {
            ChannelTuneFailureToast(failure: failure).padding(.top, 60)
        }
    }
}
