import SwiftUI

/// Settings › Requests (mockup A): connect a Seerr account once. Plex
/// sign-in is a code for plex.tv/link, like the Plex app; the Seerr
/// username form is for the server's local accounts.
struct RequestsSettingsView: View {
    @ObservedObject private var session = SeerrSession.shared
    @ObservedObject private var watchlist = WatchlistStore.shared
    /// The switch question just answered: its alert stays down while the
    /// answer runs (the store may ask the same question again if it fails).
    @State private var answeredSwitch: UUID?
    @State private var serverText = ""
    @State private var showingLocalForm = false
    @State private var email = ""
    @State private var password = ""
    /// A sign-in held until the person agrees to the server-set address.
    @State private var pendingSignIn: PendingSeerrSignIn?

    var body: some View {
        ZStack {
            SashimiTheme.background.ignoresSafeArea()
            HStack(alignment: .top, spacing: 60) {
                leftColumn
                    .frame(maxWidth: .infinity, alignment: .top)
                    .focusSection()
                rightPanel
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .focusSection()
            }
            .padding(.horizontal, 80)
            .padding(.vertical, 60)
        }
        .onAppear {
            serverText = session.serverURL?.absoluteString ?? ""
            Task {
                // The server may set (or stop setting) the address at any time.
                await SashimiListsFeatures.shared.refresh()
                serverText = session.serverURL?.absoluteString ?? ""
                await session.refreshPublicSettings()
            }
        }
        .onDisappear {
            session.cancelPlexSignIn()
            watchlist.notice = nil
            // The rail keeps this page alive: don't keep a typed password.
            password = ""
        }
        .alert(WatchlistText.switchQuestion(newUsername: openQuestion?.newUsername),
               isPresented: switchQuestionShown, presenting: openQuestion) { question in
            Button(WatchlistText.switchButton) {
                answeredSwitch = question.id
                Task { _ = await watchlist.confirmSwitch() }
            }
            Button(WatchlistText.keep(question.currentUsername), role: .cancel) {
                answeredSwitch = question.id
                watchlist.declineSwitch()
            }
        } message: { question in
            Text(WatchlistText.switchMessage(currentUsername: question.currentUsername))
        }
        .alert(pendingSignIn.map { SeerrAddressText.title($0.address) } ?? "",
               isPresented: pendingSignInShown, presenting: pendingSignIn) { pending in
            Button("Cancel", role: .cancel) { pendingSignIn = nil }
            Button("Sign In") {
                pendingSignIn = nil
                // Confirms only the address shown. If the server changed it
                // meanwhile, ask about the new one instead of signing in.
                if session.confirmServerAddress(pending.address) {
                    pending.run()
                } else {
                    afterAddressConfirmed(pending.run)
                }
            }
        } message: { pending in
            Text(SeerrAddressText.message(pending.address))
        }
        .onChange(of: watchlist.pendingSwitch) { _, question in
            if question == nil { answeredSwitch = nil }
        }
        .onChange(of: session.state) { _, state in
            if state.user != nil {
                showingLocalForm = false
                password = ""
            }
        }
    }

    // MARK: Left: server and sign-in choices

    private var leftColumn: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Requests")
                .font(Typography.headline)
                .foregroundStyle(SashimiTheme.textPrimary)

            serverRow

            if let user = session.state.user {
                SettingsInfoRow(label: String(localized: "Signed in as"), value: user.name)
                if let notice = watchlist.notice {
                    Label(notice, systemImage: "checkmark")
                        .font(Typography.caption)
                        .foregroundStyle(SashimiTheme.success)
                        .lineLimit(1)
                        .padding(.horizontal, 24)
                }
                if let failure = watchlist.switchFailure {
                    Label(failure, systemImage: "exclamationmark.triangle.fill")
                        .font(Typography.caption)
                        .foregroundStyle(SashimiTheme.warning)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 24)
                }
                SettingsOptionRow(icon: "rectangle.portrait.and.arrow.right", title: String(localized: "Sign Out"), subtitle: String(localized: "Stop requesting from this Apple TV")) {
                    Task { await session.signOut() }
                }
            } else {
                if session.state == .expired {
                    Label("Your \(session.applicationTitle) sign-in has expired. Sign in again to keep requesting.",
                          systemImage: "exclamationmark.triangle.fill")
                        .font(Typography.caption)
                        .foregroundStyle(SashimiTheme.warning)
                }
                SettingsOptionRow(icon: "link", title: String(localized: "Sign in with Plex"), subtitle: String(localized: "Enter a code at plex.tv/link")) {
                    showingLocalForm = false
                    applyServer()
                    afterAddressConfirmed { session.startPlexCodeSignIn() }
                }
                .disabled(!canSignIn)
                if session.localLoginEnabled {
                    SettingsOptionRow(icon: "person.text.rectangle", title: String(localized: "Use a Seerr username instead"), subtitle: String(localized: "For accounts made on \(session.applicationTitle)")) {
                        session.cancelPlexSignIn()
                        applyServer()
                        showingLocalForm = true
                    }
                    .disabled(!canSignIn)
                }
            }

            Text("Requests use your own \(session.applicationTitle) account, the one you sign in to on the website.")
                .font(Typography.caption)
                .foregroundStyle(SashimiTheme.textTertiary)
                .padding(.top, 6)

            if let message = session.errorMessage {
                Label(message, systemImage: "exclamationmark.circle")
                    .font(Typography.caption)
                    .foregroundStyle(SashimiTheme.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var serverRow: some View {
        HStack(spacing: 20) {
            Text(session.isServerAddressManaged ? WatchlistV2Text.requestsServer : String(localized: "Request server"))
                .font(Typography.bodySmall)
                .foregroundStyle(SashimiTheme.textSecondary)
            if session.isServerAddressManaged {
                Spacer()
                Label(WatchlistV2Text.setByYourServer, systemImage: "lock.fill")
                    .font(Typography.bodySmall.weight(.medium))
                    .foregroundStyle(SashimiTheme.textPrimary)
            } else if session.isActive {
                Spacer()
                Text(session.serverURL?.host ?? session.serverURL?.absoluteString ?? "")
                    .font(Typography.bodySmall.weight(.medium))
                    .foregroundStyle(SashimiTheme.textPrimary)
            } else {
                TextField(String(localized: "https://requests.example.com"), text: $serverText)
                    .textContentType(.URL)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .onSubmit {
                        applyServer()
                        Task { await session.refreshPublicSettings() }
                    }
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, session.isActive || session.isServerAddressManaged ? 16 : 4)
        .background(RoundedRectangle(cornerRadius: 12).fill(SashimiTheme.cardBackground))
    }

    /// Sign-in waits for a valid address: there is no default server.
    private var canSignIn: Bool { session.isServerAddressManaged || SeerrSession.canSignIn(serverText: serverText) }

    /// Runs a sign-in at once, or first asks about an address the Jellyfin
    /// server set (the person's Plex token or password would go there).
    private func afterAddressConfirmed(_ signIn: @escaping @MainActor () -> Void) {
        guard session.needsAddressConfirmation, let address = session.serverURL else {
            signIn()
            return
        }
        pendingSignIn = PendingSeerrSignIn(address: address, run: signIn)
    }

    private var pendingSignInShown: Binding<Bool> {
        Binding(get: { pendingSignIn != nil }, set: { if !$0 { pendingSignIn = nil } })
    }

    /// An address that isn't valid goes back to the saved one (or empty).
    private func applyServer() {
        guard !session.isServerAddressManaged else { return }
        if !session.setServerAddress(serverText) {
            serverText = session.serverURL?.absoluteString ?? ""
        }
    }

    /// The store's switch question, unless it was just answered: dismissing the
    /// alert doesn't clear it, because "Switch" needs the question (and its held
    /// token) still there to answer it.
    private var openQuestion: WatchlistStore.PendingSwitch? {
        watchlist.pendingSwitch.flatMap { $0.id == answeredSwitch ? nil : $0 }
    }

    private var switchQuestionShown: Binding<Bool> {
        Binding(
            get: { openQuestion != nil },
            set: { if !$0 { answeredSwitch = watchlist.pendingSwitch?.id } }
        )
    }

    // MARK: Right: Plex code, username form, or nothing

    @ViewBuilder
    private var rightPanel: some View {
        switch session.state {
        case .awaitingPlex(let code):
            plexCodePanel(code)
        case .signingIn:
            panel {
                ProgressView().tint(SashimiTheme.accent).scaleEffect(1.5)
                Text("Signing in…")
                    .font(Typography.body)
                    .foregroundStyle(SashimiTheme.textSecondary)
            }
        case .notConfigured, .expired:
            if showingLocalForm { localForm } else { Color.clear }
        case .signedIn:
            Color.clear
        }
    }

    private func plexCodePanel(_ code: String) -> some View {
        panel {
            PlexCodePanel(code: code)
            ActionButton(title: String(localized: "Cancel"), icon: "xmark") {
                session.cancelPlexSignIn()
            }
            .padding(.top, 10)
        }
    }

    private var localForm: some View {
        panel {
            Text("Sign in to \(session.applicationTitle)")
                .font(Typography.title)
                .foregroundStyle(SashimiTheme.textPrimary)
            TextField("Email", text: $email)
                .textContentType(.username)
                .keyboardType(.emailAddress)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            SecureField("Password", text: $password)
                .textContentType(.password)
            ActionButton(title: String(localized: "Sign In"), icon: "arrow.right", isPrimary: true) {
                applyServer()
                afterAddressConfirmed {
                    Task { await session.signInLocal(email: email, password: password) }
                }
            }
            .disabled(email.isEmpty || password.isEmpty || !canSignIn)
        }
    }

    private func panel<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 20) {
            content()
        }
        .multilineTextAlignment(.center)
        .padding(50)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: CornerRadius.large).fill(SashimiTheme.cardBackground))
    }
}
