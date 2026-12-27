import SwiftUI

struct MobileAuthView: View {
    /// Provided when shown as the Add Server sheet — renders a Cancel button so
    /// there's always an obvious way back. nil for the root login (nothing to
    /// cancel to).
    var onCancel: (() -> Void)?
    /// Called after a successful sign-in — lets a presenting sheet dismiss even
    /// when no new server was added (e.g. re-authenticating an existing one).
    var onComplete: (() -> Void)?
    /// Pre-fills and jumps straight to the password step for this server (used
    /// to re-authenticate a saved server whose session expired).
    var prefillServerURL: URL?
    var prefillUsername: String?
    var localNetwork = LocalNetwork.live

    @EnvironmentObject var sessionManager: SessionManager
    @State private var serverURL = ""
    @State private var username = ""
    @State private var password = ""
    @State private var isConnecting = false
    @State private var errorMessage: String?
    @State private var showLogin = false
    @State private var normalizedServerURL: URL?
    /// The sign-in attempt in flight, so the user can cancel it (#476).
    @State private var signInTask: Task<Void, Never>?
    /// A plain-http address off the local network the warning is open for,
    /// and those the person already said yes to (`PlainHttpWarning`).
    @State private var plainHttpQuestion: PlainHttpQuestion?
    @State private var plainHttpAccepted: Set<PlainHttpQuestion> = []
    /// Quick Connect sign-in (#901), offered only when the server has it on.
    @StateObject private var quickConnect = QuickConnectViewModel()
    @StateObject private var serverFinder = LocalServerFinder()
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        // No NavigationStack here on purpose: this view is always hosted inside
        // one (the root login wraps it; the Add Server sheet wraps it with a
        // Cancel toolbar). A nested stack here would shadow that Cancel button.
        Form {
            if !showLogin {
                serverEntrySection
            } else if quickConnect.isActive {
                MobileQuickConnectSections(viewModel: quickConnect) {
                    quickConnect.cancel()
                }
            } else {
                loginSection
            }
        }
        // A Mac window is far wider than a sign-in form needs: keep the
        // fields a readable width, centred, rather than 1000pt text fields.
        .frame(maxWidth: MacPlatform.isMac ? 560 : .infinity)
        .frame(maxWidth: .infinity)
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle(navigationTitle)
        .toolbar {
            if let onCancel {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { onCancel() }
                }
            }
        }
        .alert("Error", isPresented: .constant(errorMessage != nil)) {
            Button("OK") { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
        .onAppear {
            quickConnect.onSignedIn = { onComplete?() }
        }
        .alert(
            PlainHttpWarning.title,
            isPresented: Binding(
                get: { plainHttpQuestion != nil },
                set: { if !$0 { plainHttpQuestion = nil } }
            ),
            presenting: plainHttpQuestion
        ) { question in
            Button("Cancel", role: .cancel) { plainHttpQuestion = nil }
            Button(PlainHttpWarning.confirmLabel) {
                plainHttpQuestion = nil
                plainHttpAccepted.insert(question)
                if question.isForQuickConnect { startQuickConnect() } else { signIn() }
            }
        } message: { question in
            Text(question.message)
        }
        // Leaving the screen (signed in, sheet dismissed) stops any poll or
        // sign-in under way and drops the typed password: a server must not
        // be added, and switched to, after the user has left.
        .onDisappear {
            quickConnect.cancel()
            cancelSignIn()
            serverFinder.stop()
            password = ""
        }
        .onChange(of: scenePhase) { _, phase in
            serverFinder.appIsInFront(phase == .active, on: localNetwork)
        }
        .onChange(of: showLogin) { _, isPastTheAddress in
            if isPastTheAddress { serverFinder.stop() }
        }
        // Ask the connected server whether it accepts Quick Connect.
        .task(id: showLogin ? normalizedServerURL : nil) {
            await quickConnect.refreshAvailability(for: showLogin ? normalizedServerURL : nil)
        }
        .task {
            guard let prefillServerURL, !showLogin else { return }
            serverURL = prefillServerURL.absoluteString
            normalizedServerURL = prefillServerURL
            if let prefillUsername {
                username = prefillUsername
            }
            showLogin = true
        }
    }

    private var navigationTitle: String {
        if !showLogin { return String(localized: "Connect to Server") }
        return quickConnect.isActive ? String(localized: "Quick Connect") : String(localized: "Sign In")
    }

    private var serverEntrySection: some View {
        Group {
            Section {
                TextField("Server URL", text: $serverURL)
                    .textContentType(.URL)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            } header: {
                Text("Enter your Jellyfin server address")
            } footer: {
                // Not the literal itself: SwiftUI makes a link of the address in it.
                Text(String(localized: "Example: https://jellyfin.example.com"))
            }

            Section {
                Button {
                    connectToServer()
                } label: {
                    if isConnecting {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                    } else {
                        Text("Connect")
                            .frame(maxWidth: .infinity)
                    }
                }
                .disabled(serverURL.isEmpty || isConnecting)
            }

            FindServersSection(finder: serverFinder, network: localNetwork, saved: sessionManager.servers, serverURL: $serverURL)
        }
    }

    private var loginSection: some View {
        Group {
            Section {
                TextField("Username", text: $username)
                    .textContentType(.username)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()

                SecureField("Password", text: $password)
                    .textContentType(.password)
            } header: {
                Text("Enter your credentials")
            }

            Section {
                Button {
                    signIn()
                } label: {
                    if isConnecting {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                    } else {
                        Text("Sign In")
                            .frame(maxWidth: .infinity)
                    }
                }
                .disabled(username.isEmpty || isConnecting)
                .spansRowSeparator()

                if isConnecting {
                    Button("Cancel", role: .cancel) {
                        cancelSignIn()
                    }
                    .frame(maxWidth: .infinity)
                    .spansRowSeparator()
                }

                if MobileQuickConnect.offersButton(
                    isAvailable: quickConnect.isAvailable,
                    serverURL: normalizedServerURL,
                    isSigningIn: isConnecting
                ) {
                    Button {
                        startQuickConnect()
                    } label: {
                        Label("Use Quick Connect", systemImage: "qrcode")
                            .frame(maxWidth: .infinity)
                    }
                    .spansRowSeparator()
                } else if !isConnecting, let reason = quickConnect.unavailableReason {
                    // The server couldn't be asked (#999): say why rather
                    // than leave the button silently missing.
                    Text(reason)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .spansRowSeparator()
                }

                Button {
                    quickConnect.cancel()
                    showLogin = false
                    serverURL = ""
                    normalizedServerURL = nil
                } label: {
                    Text("Use Different Server")
                        .frame(maxWidth: .infinity)
                }
                .spansRowSeparator()
            }
        }
    }

    private func connectToServer() {
        guard !serverURL.isEmpty else { return }

        isConnecting = true
        errorMessage = nil

        Task {
            guard let url = ServerEditRequest.normalize(serverURL) else {
                await MainActor.run {
                    isConnecting = false
                    errorMessage = String(localized: "Invalid server URL")
                }
                return
            }

            do {
                try await MobileServerCheck.verify(url)

                await MainActor.run {
                    isConnecting = false
                    normalizedServerURL = url
                    showLogin = true
                }
            } catch {
                await MainActor.run {
                    isConnecting = false
                    errorMessage = SignInFailure.message(for: error)
                        ?? String(localized: "Connection failed: \(error.localizedDescription)")
                }
            }
        }
    }

    private func startQuickConnect() {
        guard let url = normalizedServerURL else { return }
        let question = PlainHttpQuestion(url: url, isForQuickConnect: true)
        if PlainHttpWarning.needsWarning(url), !plainHttpAccepted.contains(question) {
            plainHttpQuestion = question
            return
        }
        quickConnect.start(serverURL: url)
    }

    private func signIn() {
        guard !username.isEmpty, let url = normalizedServerURL else { return }
        // Asked once per address and way in; the alert's "Sign In Anyway" comes back here.
        let question = PlainHttpQuestion(url: url)
        if PlainHttpWarning.needsWarning(url), !plainHttpAccepted.contains(question) {
            plainHttpQuestion = question
            return
        }

        isConnecting = true
        errorMessage = nil

        signInTask = Task { @MainActor in
            do {
                try await sessionManager.login(serverURL: url, username: username, password: password)
                guard !Task.isCancelled else { return }
                isConnecting = false
                signInTask = nil
                password = ""
                onComplete?()
            } catch {
                // A cancelled attempt has already reset the form.
                guard !Task.isCancelled else { return }
                isConnecting = false
                signInTask = nil
                errorMessage = SignInFailure.message(for: error)
                    ?? String(localized: "Sign in failed: \(error.localizedDescription)")
            }
        }
    }

    /// Abandons the attempt in flight and returns the form to idle, with no
    /// error: the user chose to stop, nothing failed.
    private func cancelSignIn() {
        signInTask?.cancel()
        signInTask = nil
        isConnecting = false
        errorMessage = nil
    }
}

/// Connect's check of a typed address, before the sign-in step.
enum MobileServerCheck {
    struct NotJellyfin: LocalizedError {
        var errorDescription: String? { String(localized: "That address isn't a Jellyfin server.") }
    }

    /// Pointing the client at the address can't fail, so a wrong address used
    /// to go on to the password step and fail only at sign-in. Ask the server
    /// itself, unauthenticated, before that step. On a client of its own:
    /// this is Add Server's first step too, with a session live.
    static func verify(_ url: URL, client: JellyfinClient = JellyfinClient()) async throws {
        defer { Task { await client.close() } }
        await client.configure(serverURL: url, deviceId: JellyfinClient.installDeviceId())
        do {
            _ = try await client.getPublicSystemInfo()
        } catch is DecodingError {
            // It answered, but with a web page (a router, a captive portal).
            throw NotJellyfin()
        }
    }
}

extension View {
    /// A centred button's row separator otherwise starts where its title
    /// starts, partway across (#809); this starts it at the row's leading
    /// edge, like the separator between Username and Password.
    func spansRowSeparator() -> some View {
        alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
    }
}
