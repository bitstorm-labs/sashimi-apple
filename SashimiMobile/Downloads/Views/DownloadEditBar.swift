import SwiftUI

/// Edit mode's bar at the bottom of Downloads. The count and size cover what
/// is folded away too.
struct DownloadEditBar: View {
    let selectedCount: Int
    let selectedSize: String
    let allSelected: Bool
    /// True to select everything, false to select nothing.
    let onSelectAll: (Bool) -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack {
            Button(allSelected ? LocalizedStringKey("Deselect All") : LocalizedStringKey("Select All")) {
                onSelectAll(!allSelected)
            }
            .font(MobileTypography.scaled(15, weight: .medium))
            .foregroundStyle(MobileColors.accent)

            Spacer()

            Button(role: .destructive, action: onDelete) {
                Text(selectedCount == 0 ? LocalizedStringKey("Delete") : LocalizedStringKey("Delete \(selectedCount) (\(selectedSize))"))
                    .font(MobileTypography.scaled(15, weight: .semibold))
                    .foregroundStyle(selectedCount == 0 ? MobileColors.textTertiary : .white)
                    .padding(.horizontal, MobileSpacing.md)
                    .padding(.vertical, 10)
                    .background(selectedCount == 0 ? MobileColors.cardBackground : MobileColors.error, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(selectedCount == 0)
        }
        .padding(.horizontal, MobileSpacing.md)
        .padding(.vertical, MobileSpacing.sm)
        .frame(maxWidth: 700)
        .frame(maxWidth: .infinity)
        .background(MobileColors.cardBackground.opacity(0.97).ignoresSafeArea(edges: .bottom))
        .overlay(alignment: .top) {
            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 0.5)
        }
    }
}
