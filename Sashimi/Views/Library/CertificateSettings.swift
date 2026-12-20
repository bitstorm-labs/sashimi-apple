import SwiftUI

// MARK: - Certificate Settings

struct CertificateSettingsView: View {
    @ObservedObject private var certSettings = CertificateTrustSettings.shared
    @EnvironmentObject private var sessionManager: SessionManager
    @State private var showingWarning = false
    @State private var pendingToggle: (() -> Void)?

    private var isHTTPS: Bool {
        sessionManager.serverURL?.scheme?.lowercased() == "https"
    }

    private var hasValidCert: Bool {
        CertificateStatus.isFullyValid(
            isHTTPS: isHTTPS,
            allowSelfSigned: certSettings.allowSelfSigned,
            allowExpired: certSettings.allowExpiredCerts,
            hostIsPinned: sessionManager.serverURL?.host.map(certSettings.isHostTrusted) ?? false
        )
    }

    var body: some View {
        SettingsContainer {
            VStack(alignment: .leading, spacing: 24) {
                Text("Security Settings")
                    .font(Typography.headline)
                    .foregroundStyle(SashimiTheme.textPrimary)
                    .padding(.bottom, 8)

                // Certificate Validation Section
                SettingsSection(title: String(localized: "Certificate Validation")) {
                    SettingsToggleRow(
                        title: String(localized: "Allow Self-Signed Certificates"),
                        isOn: Binding(
                            get: { certSettings.allowSelfSigned },
                            set: { newValue in
                                if newValue {
                                    pendingToggle = { certSettings.allowSelfSigned = true }
                                    showingWarning = true
                                } else {
                                    certSettings.allowSelfSigned = false
                                }
                            }
                        )
                    )

                    SettingsToggleRow(
                        title: String(localized: "Allow Expired Certificates"),
                        isOn: Binding(
                            get: { certSettings.allowExpiredCerts },
                            set: { newValue in
                                if newValue {
                                    pendingToggle = { certSettings.allowExpiredCerts = true }
                                    showingWarning = true
                                } else {
                                    certSettings.allowExpiredCerts = false
                                }
                            }
                        )
                    )
                }

                Text("These exceptions apply only to the current server, and only to the certificate it presents first. If the server gets a new certificate, turn the exception off and on again. Enabling them reduces security — only do so if you trust your network.")
                    .font(Typography.captionSmall)
                    .foregroundStyle(SashimiTheme.textTertiary)
                    .padding(.horizontal, 8)

                // Trusted Hosts Section
                if !certSettings.trustedHosts.isEmpty {
                    SettingsSection(title: String(localized: "Trusted Hosts")) {
                        ForEach(Array(certSettings.trustedHosts).sorted(), id: \.self) { host in
                            TrustedHostRow(host: host) {
                                certSettings.untrustHost(host)
                            }
                        }
                    }

                    Text("These hosts are pinned to the certificate they presented when first trusted.")
                        .font(Typography.captionSmall)
                        .foregroundStyle(SashimiTheme.textTertiary)
                        .padding(.horizontal, 8)
                }

                // Security Status Section
                SettingsSection(title: String(localized: "Security Status")) {
                    if hasValidCert {
                        SecurityStatusRow(
                            icon: "lock.shield.fill",
                            iconColor: .green,
                            text: "HTTPS"
                        )
                    } else if isHTTPS {
                        SecurityStatusRow(
                            icon: "lock.trianglebadge.exclamationmark",
                            iconColor: .yellow,
                            text: String(localized: "HTTPS (certificate override)")
                        )
                    } else {
                        SecurityStatusRow(
                            icon: "lock.open",
                            iconColor: .red,
                            text: String(localized: "HTTP (not encrypted)")
                        )
                    }

                    SecurityStatusRow(
                        icon: certSettings.allowSelfSigned ? "exclamationmark.triangle" : "checkmark.shield",
                        iconColor: certSettings.allowSelfSigned ? .yellow : .green,
                        text: certSettings.allowSelfSigned ? String(localized: "Self-signed certificates accepted") : String(localized: "Only trusted certificates accepted")
                    )
                }
            }
            .padding(.horizontal, 60)
            .padding(.bottom, 60)
        }
        .confirmationDialog(
            "Security Warning",
            isPresented: $showingWarning,
            titleVisibility: .visible
        ) {
            Button("Enable Anyway", role: .destructive) {
                pendingToggle?()
                pendingToggle = nil
            }
            Button("Cancel", role: .cancel) {
                pendingToggle = nil
            }
        } message: {
            Text("Enabling this setting reduces the security of your connection. Man-in-the-middle attacks become possible.")
        }
    }
}

struct TrustedHostRow: View {
    let host: String
    let onRemove: () -> Void
    @FocusState private var isFocused: Bool

    var body: some View {
        Button(action: onRemove) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(host)
                        .font(Typography.body)
                        .foregroundStyle(SashimiTheme.textPrimary)
                    Text("Tap to remove")
                        .font(Typography.captionSmall)
                        .foregroundStyle(SashimiTheme.textTertiary)
                }

                Spacer()

                Image(systemName: "xmark.circle.fill")
                    .font(Typography.titleSmall)
                    .foregroundStyle(.red.opacity(0.8))
            }
        }
        .buttonStyle(PlainNoHighlightButtonStyle())
        .padding(.horizontal, 24)
        .padding(.vertical, 18)
        .focusHighlight(isFocused, cornerRadius: 14)
        .focused($isFocused)
    }
}

struct SecurityStatusRow: View {
    let icon: String
    let iconColor: Color
    let text: String

    var body: some View {
        HStack(spacing: 16) {
            Image(systemName: icon)
                .font(Typography.titleSmall)
                .foregroundStyle(iconColor)

            Text(text)
                .font(Typography.body)
                .foregroundStyle(SashimiTheme.textPrimary)

            Spacer()
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 18)
        .background(
            RoundedRectangle(cornerRadius: 14)
                .fill(SashimiTheme.cardBackground)
        )
    }
}

/// Whether the server's HTTPS can be shown as plain "HTTPS": a host trusted
/// by hand is pinned to a certificate the system did not vouch for, so it is
/// an override even when both toggles are off.
enum CertificateStatus {
    static func isFullyValid(isHTTPS: Bool, allowSelfSigned: Bool, allowExpired: Bool, hostIsPinned: Bool) -> Bool {
        isHTTPS && !allowSelfSigned && !allowExpired && !hostIsPinned
    }
}
