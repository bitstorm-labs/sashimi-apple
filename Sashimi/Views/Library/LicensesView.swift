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

/// The full licence text of one component, one focusable paragraph at a
/// time: on tvOS the remote scrolls by moving focus, so one focusable text
/// taller than the screen could never be read past its first page.
struct LicenseTextView: View {
    let component: OpenSourceComponent
    @FocusState private var focusedBlock: Int?

    var body: some View {
        SettingsContainer {
            LazyVStack(alignment: .leading, spacing: 16) {
                Text(component.name)
                    .font(Typography.headline)
                    .foregroundStyle(SashimiTheme.textPrimary)
                ForEach(Array(Self.paragraphs(of: Self.text(for: component)).enumerated()), id: \.offset) { index, paragraph in
                    Text(paragraph)
                        .font(Typography.captionSmall)
                        .foregroundStyle(focusedBlock == index ? SashimiTheme.textPrimary : SashimiTheme.textSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                        .focusable()
                        .focused($focusedBlock, equals: index)
                        .focusHighlight(focusedBlock == index, cornerRadius: 14)
                }
            }
            .padding(.horizontal, 60)
            .padding(.bottom, 60)
        }
    }

    /// The most source lines one focusable block holds, so even a long
    /// paragraph (glslang's licence list) fits on the screen.
    static let maxLinesPerBlock = 20

    /// The text's blank-line-separated paragraphs, trimmed, empty ones
    /// dropped, each at most `maxLinesPerBlock` lines (a longer one is cut
    /// into consecutive blocks). Line breaks inside a paragraph are kept.
    static func paragraphs(of text: String) -> [String] {
        var paragraphs: [String] = []
        var current: [Substring] = []
        func flush() {
            for start in stride(from: 0, to: current.count, by: maxLinesPerBlock) {
                let block = current[start..<min(start + maxLinesPerBlock, current.count)]
                let paragraph = block.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                if !paragraph.isEmpty { paragraphs.append(paragraph) }
            }
            current = []
        }
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        for line in normalized.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                flush()
            } else {
                current.append(line)
            }
        }
        flush()
        return paragraphs
    }

    private static func text(for component: OpenSourceComponent) -> String {
        guard let url = Bundle.main.url(forResource: component.resource, withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else {
            return String(localized: "The licence text could not be loaded.")
        }
        return text
    }
}
