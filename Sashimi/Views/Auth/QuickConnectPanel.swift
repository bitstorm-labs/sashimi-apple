import SwiftUI

/// The Quick Connect code screen that replaces the login form while a
/// request is running. Cancel holds focus by default; Get New Code / Try
/// Again takes it once the request has ended.
struct QuickConnectPanel: View {
    @ObservedObject var viewModel: QuickConnectViewModel
    var focusedField: FocusState<ServerConnectionField?>.Binding
    var onCancel: () -> Void

    var body: some View {
        VStack(spacing: 40) {
            VStack(spacing: 12) {
                Text("Quick Connect")
                    .font(.title2.bold())
                // Which server the code is for: approving it signs in there.
                if let url = viewModel.serverURL {
                    Text("Sign in to \(ServerConfig.displayAddress(url))")
                        .font(.callout)
                        .foregroundStyle(SashimiTheme.textSecondary)
                        .multilineTextAlignment(.center)
                    if PlainHttpWarning.needsWarning(url) {
                        Label(PlainHttpWarning.title, systemImage: "lock.open")
                            .font(.callout)
                            .foregroundStyle(.yellow)
                    }
                }
            }

            content

            Button("Cancel") {
                onCancel()
            }
            .focused(focusedField, equals: .quickConnectCancel)
        }
        .frame(maxWidth: 900)
        .announces(viewModel.phase.spoken)
    }

    @ViewBuilder
    private var content: some View {
        switch viewModel.phase {
        case .idle, .requesting:
            status(String(localized: "Getting a code…"))
        case .waiting(let code):
            VStack(spacing: 32) {
                Text(QuickConnectViewModel.spaced(code))
                    .font(.system(size: 120, weight: .bold, design: .monospaced))
                    .accessibilityLabel(code.map(String.init).joined(separator: ", "))
                Text("On your phone or computer, open Jellyfin › Profile › Quick Connect and enter this code.")
                    .font(.callout)
                    .foregroundStyle(SashimiTheme.textSecondary)
                    .multilineTextAlignment(.center)
                status(String(localized: "Waiting for approval…"))
            }
        case .signingIn, .signedIn:
            status(String(localized: "Signing in…"))
        case .expired:
            ended(message: String(localized: "Code expired"), color: .yellow, action: String(localized: "Get New Code"))
        case .failed(let message):
            ended(message: message, color: .red, action: String(localized: "Try Again"))
        }
    }

    private func status(_ text: String) -> some View {
        HStack(spacing: 16) {
            ProgressView()
            Text(text)
                .foregroundStyle(SashimiTheme.textSecondary)
        }
    }

    private func ended(message: String, color: Color, action: String) -> some View {
        VStack(spacing: 24) {
            Text(message)
                .font(.headline)
                .foregroundStyle(color)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button(action) {
                viewModel.requestNewCode()
            }
            .focused(focusedField, equals: .quickConnectNewCode)
        }
    }
}
