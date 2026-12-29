import SwiftUI

/// Sign in with Plex on Apple TV: the plex.tv/link code (skipped with the
/// shared Plex account), then "Choose your Plex servers". With `reauthServer`
/// it signs a saved Plex server back in instead of listing. Menu cancels.
struct PlexSignInFlowView: View {
    let onCancel: () -> Void
    let onDone: () -> Void
    @StateObject private var model: PlexServerPickerModel
    @State private var started = false
    /// The picker's buttons: moving down from the list lands on Add, not
    /// on whichever button sits nearer the row's centre.
    @FocusState private var buttonFocus: PickerButton?

    private enum PickerButton { case add, cancel }

    @MainActor
    init(reauthServer: ServerConfig? = nil, model: PlexServerPickerModel? = nil,
         onCancel: @escaping () -> Void, onDone: @escaping () -> Void) {
        self.onCancel = onCancel
        self.onDone = onDone
        _model = StateObject(wrappedValue: model ?? PlexServerPickerModel(reauthServer: reauthServer))
    }

    var body: some View {
        ZStack {
            SashimiTheme.background.ignoresSafeArea()
            VStack(alignment: .leading, spacing: 40) {
                ChannelScreenHeader(title: title, subtitle: subtitle)
                content
                    .focusSection()
            }
            .frame(maxWidth: 1100, alignment: .leading)
            .padding(.horizontal, 120)
            .padding(.vertical, 80)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .onAppear {
            // Once per visit: a second onAppear would throw away the code on screen.
            guard !started else { return }
            started = true
            if model.state == .idle { Task { await model.start() } }
        }
        .onDisappear { model.cancel() }
        .onChange(of: model.state) { _, state in
            if state == .done { onDone() }
        }
        .onExitCommand { close() }
    }

    private var title: String {
        if case .choosing = model.state { return PlexPickerText.title }
        if let name = model.reauthServerName { return String(localized: "Sign in to \(name)") }
        return PlexPickerText.signInWithPlex
    }

    private var subtitle: String? {
        guard case .choosing = model.state, let name = model.accountName else { return nil }
        return PlexAccountText.signedInAs(name)
    }

    @ViewBuilder
    private var content: some View {
        switch model.state {
        case .awaitingCode(let code):
            card {
                PlexCodePanel(code: code)
                ActionButton(title: String(localized: "Cancel"), icon: "xmark") { close() }
                    .padding(.top, 10)
            }
        // Apple TV signs in with a code, so it never shows Plex's page.
        case .idle, .loadingServers, .adding, .done, .awaitingWebPage:
            card {
                // Focusable, or the cover leaves the remote with nowhere to go.
                ProgressView()
                    .tint(SashimiTheme.accent)
                    .scaleEffect(1.5)
                    .focusable()
                    .focusEffectDisabled()
                    .accessibilityLabel("Loading...")
            }
        case .choosing(let choices):
            picker(choices)
        case .failed(let message):
            card {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(Typography.body)
                    .foregroundStyle(SashimiTheme.warning)
                    .fixedSize(horizontal: false, vertical: true)
                    .announces(message)
                HStack(spacing: 30) {
                    ActionButton(title: String(localized: "Try Again"), icon: "arrow.clockwise", isPrimary: true) {
                        Task { await model.start() }
                    }
                    if let other = model.otherSavedServer {
                        ActionButton(title: PlexPickerText.use(other), icon: "server.rack") {
                            Task { await model.useOtherSavedServer() }
                        }
                    }
                    ActionButton(title: String(localized: "Cancel"), icon: "xmark") { close() }
                }
                .padding(.top, 10)
            }
        }
    }

    private func picker(_ choices: [PlexServerChoice]) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            ScrollView {
                VStack(spacing: 12) {
                    ForEach(choices) { choice in
                        SettingsPickerOptionRow(
                            title: PlexServerPickerModel.label(for: choice),
                            subtitle: choice.isOwned ? PlexPickerText.yourServer : PlexPickerText.shared,
                            isSelected: model.selected.contains(choice.id)
                        ) {
                            model.toggle(choice)
                        }
                    }
                }
                .padding(8)
            }
            .frame(maxHeight: 520)
            .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 30) {
                ActionButton(title: model.addTitle, icon: "plus", isPrimary: true) {
                    Task { await model.add() }
                }
                .disabled(model.selected.isEmpty)
                .focused($buttonFocus, equals: .add)
                ActionButton(title: String(localized: "Cancel"), icon: "xmark") { close() }
                    .focused($buttonFocus, equals: .cancel)
            }
            .padding(.top, 10)
            .onChange(of: buttonFocus) { old, new in
                if old == nil, new == .cancel, !model.selected.isEmpty { buttonFocus = .add }
            }
        }
    }

    private func close() {
        model.cancel()
        onCancel()
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 20) {
            content()
        }
        .multilineTextAlignment(.center)
        .padding(50)
        .frame(maxWidth: .infinity, minHeight: 520)
        .background(RoundedRectangle(cornerRadius: CornerRadius.large).fill(SashimiTheme.cardBackground))
    }
}
