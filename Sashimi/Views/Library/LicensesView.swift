import SwiftUI

/// Settings > Licenses: the open-source libraries bundled with the app, each
/// with its full licence text, and how to relink the LGPL ones.
struct LicensesView: View {
    static let sourceURL = "https://github.com/bitstorm-labs/sashimi-apple"

    static var relinkNotice: String {
        String(localized: "Sashimi's source code is available at https://github.com/bitstorm-labs/sashimi-apple. The libraries below that are licensed under the LGPL (including mpv, FFmpeg, libplacebo, GnuTLS, Nettle and GMP) are statically linked into the app. You can replace any of them by rebuilding the app from that source with a modified MPVKit or libmpv; see docs/LICENSES-mpv.md in the repository. Nettle and GMP are offered under the LGPL v3 or the GPL v2; Sashimi uses them under the LGPL v3.")
    }

    var body: some View {
        SettingsContainer {
            VStack(alignment: .leading, spacing: 16) {
                Text("Licenses")
                    .font(Typography.headline)
                    .foregroundStyle(SashimiTheme.textPrimary)
                    .padding(.bottom, 8)

                Text(Self.relinkNotice)
                    .font(Typography.caption)
                    .foregroundStyle(SashimiTheme.textSecondary)
                    .padding(.bottom, 16)

                ForEach(OpenSourceComponent.bundled) { component in
                    SettingsNavigationRow(title: component.name, subtitle: component.licence) {
                        LicenseTextView(component: component)
                    }
                }
            }
            .padding(.horizontal, 60)
            .padding(.bottom, 60)
        }
    }
}

/// The full licence text of one component.
struct LicenseTextView: View {
    let component: OpenSourceComponent

    var body: some View {
        SettingsContainer {
            VStack(alignment: .leading, spacing: 16) {
                Text(component.name)
                    .font(Typography.headline)
                    .foregroundStyle(SashimiTheme.textPrimary)
                Text(Self.text(for: component))
                    .font(Typography.captionSmall)
                    .foregroundStyle(SashimiTheme.textSecondary)
                    .focusable()
            }
            .padding(.horizontal, 60)
            .padding(.bottom, 60)
        }
    }

    private static func text(for component: OpenSourceComponent) -> String {
        guard let url = Bundle.main.url(forResource: component.resource, withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else {
            return String(localized: "The licence text could not be loaded.")
        }
        return text
    }
}
