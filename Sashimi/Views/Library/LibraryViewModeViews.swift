import SwiftUI

/// The library header's View pill (#497), next to Sort: picks the layout and
/// remembers it for this library.
struct ViewModeMenuButton: View {
    let current: LibraryViewMode
    let onSelect: (LibraryViewMode) -> Void
    @State private var showingOptions = false
    @FocusState private var isFocused: Bool

    var body: some View {
        Button {
            showingOptions = true
        } label: {
            HStack(spacing: 8) {
                Image(systemName: current.systemImage)
                Text(current.displayName)
                Image(systemName: "chevron.down")
                    .font(.caption)
            }
            .font(.system(size: 20))
            .foregroundStyle(SashimiTheme.textPrimary)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .focusPillHighlight(isFocused)
        }
        .buttonStyle(PlainNoHighlightButtonStyle())
        .focused($isFocused)
        .accessibilityLabel(Text("View"))
        .accessibilityValue(Text(current.displayName))
        .confirmationDialog("View", isPresented: $showingOptions) {
            ForEach(LibraryViewMode.allCases) { mode in
                Button(mode.displayName) { onSelect(mode) }
            }
        }
    }
}

/// A focusable library row for the Info List and List view modes.
struct TVLibraryRowButton: View {
    let item: BaseItemDto
    let mode: LibraryViewMode
    let onSelect: () -> Void
    @FocusState private var isFocused: Bool

    var body: some View {
        Button(action: onSelect) {
            LibraryItemRow(
                item: item,
                mode: mode,
                scale: 1.6,
                titleFont: .system(size: mode == .list ? 26 : 28, weight: .semibold),
                detailFont: .system(size: 22),
                titleColor: SashimiTheme.textPrimary,
                detailColor: SashimiTheme.textSecondary
            )
            .padding(.horizontal, 24)
            .padding(.vertical, mode == .list ? 14 : 18)
            .background(
                RoundedRectangle(cornerRadius: 14)
                    .fill(SashimiTheme.cardBackground.opacity(isFocused ? 1 : 0.55))
            )
            .focusHighlight(isFocused, cornerRadius: 14, lineWidth: 3, scales: false)
        }
        .buttonStyle(PlainNoHighlightButtonStyle())
        .focused($isFocused)
    }
}
