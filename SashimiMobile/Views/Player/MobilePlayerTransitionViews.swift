import SwiftUI

/// The way out while there are no player controls to close from.
struct MobilePlayerCornerCloseButton: View {
    let onClose: () -> Void

    var body: some View {
        Button(action: onClose) {
            Image(systemName: "xmark")
                .font(MobileTypography.scaled(16, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 36, height: 36)
                .background(.white.opacity(0.15))
                .clipShape(Circle())
        }
        .accessibilityLabel("Close")
        .padding(20)
    }
}

/// A channel's break. It covers the whole player, so it brings its own way out.
struct MobileBreakCard: View {
    let card: PlayerViewModel.UpNext
    var layout: MobilePlayerOverlayLayout = .current
    let onClose: () -> Void

    var body: some View {
        UpNextCardView(card: card)
            .overlay(alignment: layout.closesOnTheRight() ? .topTrailing : .topLeading) {
                MobilePlayerCornerCloseButton(onClose: onClose)
            }
            // The player waits underneath.
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
    }
}

struct MobilePlayerLoadingView: View {
    @ObservedObject var viewModel: PlayerViewModel
    var layout: MobilePlayerOverlayLayout = .current
    /// Nil when there is nothing to retry against (a local file).
    var onRetry: (() -> Void)?
    let onClose: () -> Void

    var body: some View {
        ZStack(alignment: layout.closesOnTheRight() ? .topTrailing : .topLeading) {
            Color.black
            MobilePlayerCornerCloseButton(onClose: onClose)

            VStack(spacing: 16) {
                if viewModel.isLoading {
                    ProgressView().scaleEffect(1.5).accessibilityHidden(true)
                    Text(viewModel.playbackNotice ?? String(localized: "Loading...")).foregroundStyle(.white)
                } else if let errorMessage = viewModel.errorMessage {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.largeTitle)
                        .foregroundStyle(.yellow)
                    Text(errorMessage)
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .padding()
                    HStack(spacing: 12) {
                        if let onRetry {
                            Button(action: onRetry) { Text("Try Again").onServerTint() }
                                .buttonStyle(.borderedProminent)
                        }
                        Button("Dismiss", action: onClose)
                            .buttonStyle(.bordered)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .ignoresSafeArea()
        .announces(viewModel.isLoading ? nil : viewModel.errorMessage)
    }
}
