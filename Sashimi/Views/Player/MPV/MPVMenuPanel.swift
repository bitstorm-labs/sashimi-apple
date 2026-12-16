import SwiftUI

/// An open button's menu, popping up above the button row as Apple's
/// player shows its menus: the menu's name, then its rows, ✓ on the row in
/// force. Rows are buttons in their own focus section; picking one
/// reports it to the host, which closes the menu and performs the pick.
struct MPVMenuPanel: View {
    static let ink = Color(red: 0xF1 / 255, green: 0xEF / 255, blue: 0xE8 / 255)
    static let fill = Color(red: 0x44 / 255, green: 0x44 / 255, blue: 0x41 / 255).opacity(0.96)

    let tab: MPVMenuTab
    let rows: [MPVMenuRow]
    let status: String?
    var focus: FocusState<MPVTopRow.Focus?>.Binding
    let onChoose: (MPVMenuRow) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(tab.title)
                .font(.system(size: 26, weight: .semibold))
                .padding(.horizontal, 24)
                .padding(.bottom, status == nil ? 8 : 2)
            if let status {
                Text(status)
                    .font(.system(size: 22, weight: .medium))
                    .opacity(0.6)
                    .padding(.horizontal, 24)
                    .padding(.bottom, 8)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(rows) { row in
                        if let section = MPVMenuContent.sectionTitle(before: row, in: tab) {
                            sectionBreak(section)
                        }
                        Button { onChoose(row) } label: { label(for: row) }
                            .buttonStyle(MPVMenuRowStyle())
                            .focused(focus, equals: .row(row.id))
                    }
                }
                .padding(.vertical, 6)
            }
            .frame(maxHeight: 560)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 16)
        .padding(.horizontal, 8)
        .frame(width: 640, alignment: .leading)
        .foregroundStyle(Self.ink)
        .background(RoundedRectangle(cornerRadius: 28, style: .continuous).fill(Self.fill))
        .focusSection()
    }

    private func label(for row: MPVMenuRow) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(row.isSelected ? "✓" : " ")
                .frame(width: 30, alignment: .leading)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.title)
                    .lineLimit(1)
                if let subtitle = row.subtitle {
                    Text(subtitle)
                        .font(.system(size: 22, weight: .medium))
                        .opacity(0.6)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .font(.system(size: 28, weight: .medium))
        .accessibilityAddTraits(row.isSelected ? .isSelected : [])
    }

    @ViewBuilder private func sectionBreak(_ title: String) -> some View {
        if title.isEmpty {
            Divider().overlay(Self.ink.opacity(0.2)).padding(.vertical, 8).padding(.horizontal, 16)
        } else {
            Text(title)
                .font(.system(size: 22, weight: .semibold))
                .opacity(0.6)
                .padding(.horizontal, 24)
                .padding(.top, 14)
                .padding(.bottom, 4)
        }
    }
}

/// A menu row: flat, lit when focused.
private struct MPVMenuRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        MPVFocusAware { focused in
            configuration.label
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(MPVMenuPanel.ink.opacity(focused ? 0.22 : 0))
                )
                .animation(.easeOut(duration: 0.12), value: focused)
        }
    }
}
