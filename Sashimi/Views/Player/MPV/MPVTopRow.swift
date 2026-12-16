import SwiftUI

/// What the mpv top row draws. The host fills it from `PlayerViewModel` and
/// `MPVControlsState`; the buttons only report which tab or row was picked.
@MainActor
final class MPVTopRowModel: ObservableObject {
    /// Drawn with the bar (and while the row has focus).
    @Published var isVisible = false
    /// The row owns focus (`MPVControlsState.Level.topRow`).
    @Published var isActive = false
    @Published var tabs: [MPVMenuTab] = []
    @Published var openTab: MPVMenuTab?
    @Published var rows: [MPVMenuRow] = []
    @Published var status: String?
    /// The Info tab's panel, filled while Info is open.
    @Published var info: MPVInfoContent?

    var onOpen: (MPVMenuTab) -> Void = { _ in }
    var onChoose: (MPVMenuRow) -> Void = { _ in }
    /// Whether focus is now on a tab (false on a menu row or outside the row).
    var onTabFocus: (Bool) -> Void = { _ in }
}

/// The top of mockup 1: Info, Audio, Subtitles, Quality, Speed, Zoom,
/// Episodes, as one focus section; the open tab's `MPVMenuPanel` hangs
/// below it. Focus enters the row only while the host lets it (the row's
/// hosting view takes no focus otherwise), so the row never traps it:
/// down (with no menu open) and Menu go back through the host.
struct MPVTopRow: View {
    @ObservedObject var model: MPVTopRowModel

    enum Focus: Hashable {
        case tab(MPVMenuTab)
        case row(String)
    }

    @FocusState private var focus: Focus?
    /// The tab focus returns to when the row is entered again.
    @State private var lastTab: MPVMenuTab?

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 14) {
                ForEach(model.tabs, id: \.self) { tab in
                    Button { model.onOpen(tab) } label: { Text(tab.title) }
                        .buttonStyle(MPVTabButtonStyle(isOpen: model.openTab == tab))
                        .focused($focus, equals: .tab(tab))
                }
            }
            .focusSection()
            if model.openTab == .info, let info = model.info {
                MPVInfoPanel(content: info)
            } else if let tab = model.openTab, !model.rows.isEmpty {
                MPVMenuPanel(tab: tab, rows: model.rows, status: model.status, focus: $focus, onChoose: model.onChoose)
            }
            Spacer(minLength: 0)
        }
        .padding(.top, 60)
        .padding(.horizontal, 90)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .opacity(model.isVisible ? 1 : 0)
        .animation(.easeInOut(duration: 0.25), value: model.isVisible)
        .accessibilityHidden(!model.isVisible)
        .onChange(of: model.isActive) { _, active in
            guard active else { return }
            let tab = lastTab.flatMap { model.tabs.contains($0) ? $0 : nil } ?? model.tabs.first
            focus = tab.map(Focus.tab)
        }
        .onChange(of: model.openTab) { closed, opened in
            if opened != nil {
                // Into the menu, on the row in force (else the first).
                let row = model.rows.first(where: \.isSelected) ?? model.rows.first
                if let row { focus = .row(row.id) }
            } else if let closed {
                focus = .tab(closed)
            }
        }
        // Focus moving along the row only remembers the tab; menus open
        // and close on select alone.
        .onChange(of: focus) { _, new in
            if case .tab = new { model.onTabFocus(true) } else { model.onTabFocus(false) }
            guard case .tab(let tab) = new else { return }
            lastTab = tab
        }
    }
}

/// A top-row tab: a soft chip, lit when focused, tinted while its menu is open.
private struct MPVTabButtonStyle: ButtonStyle {
    let isOpen: Bool

    func makeBody(configuration: Configuration) -> some View {
        MPVFocusAware { focused in
            configuration.label
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(focused ? Color.black : MPVMenuPanel.ink)
                .padding(.horizontal, 22)
                .padding(.vertical, 10)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(focused ? MPVMenuPanel.ink : MPVMenuPanel.ink.opacity(isOpen ? 0.35 : 0.16))
                )
                .scaleEffect(focused ? 1.06 : 1)
                .animation(.easeOut(duration: 0.15), value: focused)
        }
    }
}

/// Hands its content whether the enclosing button has focus.
struct MPVFocusAware<Content: View>: View {
    @Environment(\.isFocused) private var isFocused
    let content: (Bool) -> Content

    var body: some View { content(isFocused) }
}
