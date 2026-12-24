import SwiftUI

/// One library item as a row (#497). `.infoList`: a small cover, the
/// year · runtime · rating line and two lines of plot. `.list`: the title,
/// its year and a watched tick. Each platform wraps it in its own button.
struct LibraryItemRow: View {
    let item: BaseItemDto
    let mode: LibraryViewMode
    /// Image and spacing scale: 1 on iPhone/iPad, larger on tvOS.
    var scale: CGFloat = 1
    /// iPhone/iPad pass text styles so rows follow Dynamic Type; tvOS passes fixed sizes.
    var titleFont: Font = .headline
    var detailFont: Font = .subheadline
    var titleColor: Color = .white
    var detailColor: Color = Color(white: 0.7)
    var serverURL: URL?
    var serverID: String?

    /// "2016 · 1h 56m · 7.9", leaving out what the item doesn't have.
    static func metadata(for item: BaseItemDto) -> String {
        [
            item.productionYear.map { String($0) },
            DateFormatting.formatRuntime(item.runTimeTicks),
            item.communityRating.map { String(format: "%.1f", $0) }
        ]
        .compactMap { $0 }
        .joined(separator: " · ")
    }

    var body: some View {
        HStack(alignment: mode == .infoList ? .top : .center, spacing: 14 * scale) {
            if mode == .infoList {
                SmartPosterImage(
                    itemIds: [item.id],
                    maxWidth: ImageSizing.pixelWidth(points: 60 * scale),
                    serverURL: serverURL,
                    serverID: serverID,
                    tagSource: item
                )
                .frame(width: 60 * scale, height: 90 * scale)
                .clipShape(RoundedRectangle(cornerRadius: 6 * scale))
                .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 4 * scale) {
                Text(item.name)
                    .font(titleFont)
                    .foregroundStyle(titleColor)
                    .lineLimit(1)
                    .accessibilityLabel(item.spokenTitle(item.name))
                if mode == .infoList {
                    let metadata = Self.metadata(for: item)
                    if !metadata.isEmpty {
                        Text(metadata)
                            .font(detailFont)
                            .foregroundStyle(detailColor)
                            .lineLimit(1)
                    }
                    if let overview = item.overview, !overview.isEmpty {
                        Text(overview)
                            .font(detailFont)
                            .foregroundStyle(detailColor)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Spacer(minLength: 8 * scale)
            if mode == .list, let year = item.productionYear {
                Text(String(year))
                    .font(detailFont)
                    .foregroundStyle(detailColor)
                    .monospacedDigit()
            }
            if item.userData?.played == true {
                Image(systemName: "checkmark.circle.fill")
                    .font(detailFont)
                    .foregroundStyle(.green)
                    .accessibilityLabel(Text("Watched"))
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}
