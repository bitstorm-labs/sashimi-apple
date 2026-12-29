import SwiftUI

/// Downloads made before the transcode fix were encoded at 1 kbps. Say
/// so once, above the list, with one tap to replace them all.
struct LowQualityDownloadsBanner: View {
    let count: Int
    let onRedownload: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: MobileSpacing.md) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(MobileTypography.scaled(22))
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                (count == 1 ? Text("1 download was saved at very low quality") : Text("\(count) downloads were saved at very low quality"))
                    .font(MobileTypography.scaled(15, weight: .semibold))
                    .foregroundStyle(MobileColors.textPrimary)
                Text("An earlier version requested the wrong bitrate. Re-download to get a watchable file.")
                    .font(MobileTypography.caption)
                    .foregroundStyle(MobileColors.textSecondary)
            }
            Spacer(minLength: 0)
            Button(count == 1 ? LocalizedStringKey("Re-download") : LocalizedStringKey("Re-download All"), action: onRedownload)
                .font(MobileTypography.scaled(14, weight: .semibold))
                .foregroundStyle(MobileColors.accent)
                .buttonStyle(.plain)
        }
        .padding(MobileSpacing.md)
    }
}
