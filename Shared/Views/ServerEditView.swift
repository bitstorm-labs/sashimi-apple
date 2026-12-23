import SwiftUI

/// Shared saved-server editor used by tvOS, iPhone, and iPad. The view only
/// collects values; SessionManager owns validation, authentication, and the
/// atomic persistence transition.
struct ServerEditView: View {
    let server: ServerConfig

    @EnvironmentObject private var sessionManager: SessionManager
    @Environment(\.dismiss) private var dismiss
    @State private var alias: String
    @State private var serverURL: String
    @State private var username: String
    @State private var password = ""
    @State private var isSaving = false
    @State private var errorMessage: String?
    /// The plain-http address off the local network the warning is open
    /// for, and the one already agreed to (`PlainHttpWarning`).
    @State private var plainHttpWarningURL: URL?
    @State private var plainHttpAcceptedURL: URL?

    init(server: ServerConfig) {
        self.server = server
        _alias = State(initialValue: server.nameOverride ?? "")
        _serverURL = State(initialValue: server.url.absoluteString)
        _username = State(initialValue: server.username)
    }

    var body: some View {
        ZStack {
            Color(red: 0.07, green: 0.07, blue: 0.09)
                .ignoresSafeArea()

            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        #if os(tvOS)
                        // Scrolls with the form, as in the other Settings
                        // pages. tvOS keeps a navigation title at the top of
                        // the screen and the form scrolls through it (#1119).
                        Text("Edit Server")
                            .font(.largeTitle.bold())
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityAddTraits(.isHeader)
                        #endif
                        displayNameSection
                        connectionSection
                        defaultServerSection

                        Button {
                            save()
                        } label: {
                            Group {
                                if isSaving {
                                    ProgressView()
                                } else {
                                    Label("Save Server", systemImage: "checkmark.circle.fill")
                                }
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(isSaving)
                    }
                    .frame(maxWidth: 720)
                    .padding(24)
                    .frame(maxWidth: .infinity)
                }
                #if !os(tvOS)
                .navigationTitle("Edit Server")
                #endif
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") {
                            dismiss()
                        }
                        .disabled(isSaving)
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") {
                            save()
                        }
                        .disabled(isSaving)
                    }
                }
                .alert("Couldn’t Save Server", isPresented: Binding(
                    get: { errorMessage != nil },
                    set: { if !$0 { errorMessage = nil } }
                )) {
                    Button("OK") { errorMessage = nil }
                } message: {
                    Text(errorMessage ?? String(localized: "Please check the server details and try again."))
                }
                .alert(
                    PlainHttpWarning.title,
                    isPresented: Binding(
                        get: { plainHttpWarningURL != nil },
                        set: { if !$0 { plainHttpWarningURL = nil } }
                    ),
                    presenting: plainHttpWarningURL
                ) { url in
                    Button("Cancel", role: .cancel) { plainHttpWarningURL = nil }
                    Button(PlainHttpWarning.confirmLabel) {
                        plainHttpWarningURL = nil
                        plainHttpAcceptedURL = url
                        save()
                    }
                } message: { url in
                    Text(PlainHttpWarning.message(url))
                }
            }
        }
        .interactiveDismissDisabled(isSaving)
        .preferredColorScheme(.dark)
    }

    private var displayNameSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Display Name")
                .font(.headline)

            TextField("Alias (Optional)", text: $alias)
                .textInputAutocapitalization(.words)
                .autocorrectionDisabled()
                .serverEditFieldStyle()

            Text("Leave this blank to use Jellyfin’s name: \(server.name).")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private var connectionSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Connection")
                .font(.headline)

            TextField("Server URL", text: $serverURL)
                .textContentType(.URL)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .serverEditFieldStyle()

            TextField("Username", text: $username)
                .textContentType(.username)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .serverEditFieldStyle()

            SecureField("New Password (Optional)", text: $password)
                .textContentType(.password)
                .serverEditFieldStyle()

            Text("Leave the password blank to keep the current credential. A new password is required when changing the URL or username.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var defaultServerSection: some View {
        if sessionManager.shouldShowSetAsDefault(for: server.id) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Default Server")
                    .font(.headline)

                Button {
                    sessionManager.setDefaultServer(to: server.id)
                } label: {
                    Label("Set as Default", systemImage: "checkmark.circle")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(isSaving)

                Text("Siri, Shortcuts, and actions without a server selection will use this server.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func save() {
        guard let normalizedURL = ServerEditRequest.normalize(serverURL) else {
            errorMessage = SessionError.invalidServerURL.localizedDescription
            return
        }
        guard !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            errorMessage = SessionError.invalidUsername.localizedDescription
            return
        }
        // Only a typed password is sent; asked once per address.
        if !password.isEmpty, PlainHttpWarning.needsWarning(normalizedURL), plainHttpAcceptedURL != normalizedURL {
            plainHttpWarningURL = normalizedURL
            return
        }

        isSaving = true
        errorMessage = nil

        Task {
            do {
                try await sessionManager.updateServer(
                    id: server.id,
                    nameOverride: alias,
                    serverURL: normalizedURL,
                    username: username,
                    password: password
                )
                isSaving = false
                password = ""
                dismiss()
            } catch {
                isSaving = false
                errorMessage = Self.message(for: error)
            }
        }
    }

    static func message(for error: Error) -> String {
        if let sessionError = error as? SessionError {
            return sessionError.localizedDescription
        }
        // Only the sign-in itself throws this: a 403 to anything else can come
        // from a proxy and says nothing about the account (#1134).
        if case JellyfinError.signInNotAllowed = error { return SignInFailure.notAllowed.message }
        return String(localized: "Couldn’t connect to the server. Check the server details and try again.")
    }
}

private extension View {
    func serverEditFieldStyle() -> some View {
        padding(12)
            .background(Color.secondary.opacity(0.14))
            .clipShape(RoundedRectangle(cornerRadius: 10))
    }
}
