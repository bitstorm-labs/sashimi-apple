import SwiftUI

// MARK: - Empty State View

struct EmptyStateView: View {
    let icon: String
    let title: String
    var message: String?
    var actionTitle: String?
    var action: (() -> Void)?

    @FocusState private var isButtonFocused: Bool

    var body: some View {
        VStack(spacing: Spacing.md) {
            Image(systemName: icon)
                .font(.system(size: 64))
                .foregroundStyle(SashimiTheme.textTertiary)

            Text(title)
                .font(Typography.headline)
                .foregroundStyle(SashimiTheme.textPrimary)
                .multilineTextAlignment(.center)

            if let message = message {
                Text(message)
                    .font(Typography.body)
                    .foregroundStyle(SashimiTheme.textSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 500)
            }

            if let actionTitle = actionTitle, let action = action {
                Button(action: action) {
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.clockwise")
                        Text(actionTitle)
                    }
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(isButtonFocused ? .black : .white)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 12)
                    .background(isButtonFocused ? Color.white : SashimiTheme.cardBackground)
                    .clipShape(Capsule())
                    .overlay(
                        Capsule()
                            .stroke(isButtonFocused ? SashimiTheme.accent : .clear, lineWidth: 3)
                    )
                    .shadow(color: isButtonFocused ? SashimiTheme.focusGlow : .clear, radius: 12)
                    .scaleEffect(isButtonFocused ? 1.05 : 1.0)
                    .motion(.spring(response: 0.3), value: isButtonFocused)
                }
                .buttonStyle(PlainNoHighlightButtonStyle())
                .focused($isButtonFocused)
                .padding(.top, Spacing.sm)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(Spacing.xl)
    }
}

// MARK: - Error State View

struct ErrorStateView: View {
    let title: String
    var message: String?
    var retryAction: (() -> Void)?

    var body: some View {
        VStack(spacing: Spacing.md) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 64))
                .foregroundStyle(SashimiTheme.warning)

            Text(title)
                .font(Typography.headline)
                .foregroundStyle(SashimiTheme.textPrimary)
                .multilineTextAlignment(.center)

            if let message = message {
                Text(message)
                    .font(Typography.body)
                    .foregroundStyle(SashimiTheme.textSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 500)
            }

            if let retryAction = retryAction {
                Button(action: retryAction) {
                    HStack(spacing: Spacing.xs) {
                        Image(systemName: "arrow.clockwise")
                        Text("Try Again")
                    }
                    .font(Typography.titleSmall)
                    .foregroundStyle(SashimiTheme.accentForeground)
                    .padding(.horizontal, Spacing.md)
                    .padding(.vertical, Spacing.sm)
                    .background(SashimiTheme.accent)
                    .clipShape(RoundedRectangle(cornerRadius: CornerRadius.medium))
                }
                .buttonStyle(.plain)
                .padding(.top, Spacing.sm)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(Spacing.xl)
    }
}

// MARK: - Loading State View

struct LoadingStateView: View {
    var message: String?

    var body: some View {
        VStack(spacing: Spacing.md) {
            LoadingWheel()
                .scaleEffect(1.5)
                .accessibilityHidden(message != nil)

            if let message = message {
                Text(message)
                    .font(Typography.body)
                    .foregroundStyle(SashimiTheme.textSecondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Offline State View

struct OfflineStateView: View {
    var retryAction: (() -> Void)?

    var body: some View {
        VStack(spacing: Spacing.md) {
            Image(systemName: "wifi.slash")
                .font(.system(size: 64))
                .foregroundStyle(SashimiTheme.textTertiary)

            Text("No Connection")
                .font(Typography.headline)
                .foregroundStyle(SashimiTheme.textPrimary)

            Text("Check your internet connection and try again")
                .font(Typography.body)
                .foregroundStyle(SashimiTheme.textSecondary)
                .multilineTextAlignment(.center)

            if let retryAction = retryAction {
                Button(action: retryAction) {
                    HStack(spacing: Spacing.xs) {
                        Image(systemName: "arrow.clockwise")
                        Text("Retry")
                    }
                    .font(Typography.titleSmall)
                    .foregroundStyle(SashimiTheme.accentForeground)
                    .padding(.horizontal, Spacing.md)
                    .padding(.vertical, Spacing.sm)
                    .background(SashimiTheme.accent)
                    .clipShape(RoundedRectangle(cornerRadius: CornerRadius.medium))
                }
                .buttonStyle(.plain)
                .padding(.top, Spacing.sm)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(Spacing.xl)
    }
}

// MARK: - Progress Bar

struct SashimiProgressBar: View {
    let progress: Double
    var height: CGFloat = 4
    var showBackground: Bool = true
    var useGradient: Bool = false
    var accessibilityLabelPrefix: String = String(localized: "Progress")

    private var accessibilityText: String {
        let percent = Int(min(max(progress, 0), 1) * 100)
        return String(localized: "\(accessibilityLabelPrefix): \(percent) percent")
    }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                if showBackground {
                    RoundedRectangle(cornerRadius: height / 2)
                        .fill(ServerAccent.activeProgressTrack)
                }

                RoundedRectangle(cornerRadius: height / 2)
                    .fill(progressFill)
                    .frame(width: geo.size.width * min(max(progress, 0), 1))
            }
        }
        .frame(height: height)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
        .accessibilityValue("\(Int(progress * 100)) percent")
    }

    private var progressFill: AnyShapeStyle {
        // Faded, the purple is too close to the track to tell apart (#943).
        if useGradient, ServerAccent.activeKind != .jellyfin {
            return AnyShapeStyle(
                LinearGradient(
                    colors: [SashimiTheme.accent, SashimiTheme.accent.opacity(0.7)],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            )
        } else {
            return AnyShapeStyle(SashimiTheme.accent)
        }
    }
}

// MARK: - Loading Overlay
struct LoadingOverlay: View {
    @State private var rotation: Double = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            SashimiTheme.background.opacity(0.9)
                .ignoresSafeArea()

            VStack(spacing: 24) {
                ZStack {
                    Circle()
                        .stroke(SashimiTheme.textTertiary.opacity(0.3), lineWidth: 4)
                        .frame(width: 60, height: 60)

                    Circle()
                        .trim(from: 0, to: 0.3)
                        .stroke(SashimiTheme.accent, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                        .frame(width: 60, height: 60)
                        .rotationEffect(.degrees(rotation))
                        .onAppear {
                            guard !reduceMotion else { return }     // a still arc (#943)
                            withAnimation(.linear(duration: 1).repeatForever(autoreverses: false)) {
                                rotation = 360
                            }
                        }
                }

                Text("Loading your library...")
                    .font(.headline)
                    .foregroundStyle(SashimiTheme.textSecondary)
            }
        }
    }
}
