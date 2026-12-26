import SwiftUI

/// Sign in with Plex on iPhone, iPad and Mac: Plex's own sign-in page (skipped
/// with the shared Plex account), then "Choose your Plex servers". With
/// `reauthServer` it signs a saved Plex server back in instead of listing.
/// Always hosted inside a NavigationStack.
struct MobilePlexSignInView: View {
    let onCancel: () -> Void
    let onDone: () -> Void
    @StateObject private var model: PlexServerPickerModel
    @State private var started = false
    @State private var page = PlexSignInPage()

    @MainActor
    init(reauthServer: ServerConfig? = nil, model: PlexServerPickerModel? = nil,
         onCancel: @escaping () -> Void, onDone: @escaping () -> Void = {}) {
        self.onCancel = onCancel
        self.onDone = onDone
        _model = StateObject(wrappedValue: model ?? PlexServerPickerModel(reauthServer: reauthServer, signIn: .webPage))
    }

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(uiColor: .systemGroupedBackground))
            .tint(MobileColors.accent)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .navigationBarBackButtonHidden()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { close() }
                }
            }
            .onAppear {
                // Once per visit: a second onAppear would open a second page.
                guard !started else { return }
                started = true
                if model.state == .idle { Task { await model.start() } }
            }
            .onDisappear { model.cancel() }
            .onChange(of: model.state) { _, state in
                switch state {
                case .awaitingWebPage(let pin): Task { await showPage(for: pin) }
                case .done: onDone()
                default: break
                }
            }
    }

    private var title: String {
        if let name = model.reauthServerName { return String(localized: "Sign in to \(name)") }
        if case .choosing = model.state { return String(localized: "Plex Servers") }
        return PlexPickerText.signInWithPlex
    }

    @ViewBuilder
    private var content: some View {
        switch model.state {
        case .idle, .loadingServers, .adding, .done:
            ProgressView()
                .accessibilityLabel("Loading...")
        case .awaitingWebPage, .awaitingCode:
            ProgressView("Waiting for Plex…")
        case .choosing(let choices):
            picker(choices)
        case .failed(let message):
            ContentUnavailableView {
                Label("Couldn't Sign In to Plex", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
                    .announces(message)
            } actions: {
                Button { Task { await model.start() } } label: { Text("Try Again").onServerTint() }
                    .buttonStyle(.borderedProminent)
                if let other = model.otherSavedServer {
                    Button(PlexPickerText.use(other)) { Task { await model.useOtherSavedServer() } }
                }
            }
        }
    }

    private func picker(_ choices: [PlexServerChoice]) -> some View {
        Form {
            Section {
                ForEach(choices) { choice in
                    row(choice)
                }
            } header: {
                Text(PlexPickerText.title)
            } footer: {
                if let name = model.accountName { Text(PlexAccountText.signedInAs(name)) }
            }
            Section {
                Button {
                    Task { await model.add() }
                } label: {
                    Text(model.addTitle)
                        .font(.headline)
                        .onServerTint()
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(model.selected.isEmpty)
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            }
        }
        .readableSettingsColumn()
    }

    private func row(_ choice: PlexServerChoice) -> some View {
        let isSelected = model.selected.contains(choice.id)
        return Button {
            model.toggle(choice)
        } label: {
            HStack(spacing: MobileSpacing.sm) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                VStack(alignment: .leading, spacing: 2) {
                    Text(MobilePlexPickerText.name(of: choice))
                        .foregroundStyle(MobileColors.textPrimary)
                    Text(MobilePlexPickerText.owner(of: choice))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    /// Plex's page beside the PIN poll. Closed without signing in, it goes
    /// back to where the person came from.
    private func showPage(for pin: PlexPin) async {
        await PlexWebSignIn.run(
            poll: { await model.webPageFinished() },
            showPage: { await page.show(model.webSignInURL(for: pin), sharesCookies: !model.needsAnotherAccount) },
            closePage: { page.close() },
            isWaiting: { model.isAwaitingWebPage },
            cancelWaiting: { model.cancel() },
            checksStarted: { model.pinChecks }
        )
        if model.state == .idle { onCancel() }
    }

    private func close() {
        page.close()
        model.cancel()
        onCancel()
    }
}

/// The server list's two lines.
enum MobilePlexPickerText {
    static func name(of choice: PlexServerChoice) -> String {
        choice.presence ? choice.name : String(localized: "\(choice.name) (offline)")
    }

    static func owner(of choice: PlexServerChoice) -> String {
        if choice.isOwned { return PlexPickerText.yourServer }
        guard let owner = choice.sourceTitle, !owner.isEmpty else { return PlexPickerText.shared }
        return String(localized: "Shared by \(AccountName.shown(owner))")
    }
}
