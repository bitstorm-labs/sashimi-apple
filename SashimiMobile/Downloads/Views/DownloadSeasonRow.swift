import SwiftUI

/// One season of a show's finished episodes. Specials are season 0; episodes
/// the server gave no season number have a group of their own.
struct DownloadSeason: Identifiable {
    let number: Int?
    let items: [DownloadedItem]
    var id: String { number.map { "season-\($0)" } ?? "none" }

    var title: String {
        switch number {
        case 0: String(localized: "Specials")
        case let number?: String(localized: "Season \(number)")
        case nil: String(localized: "Other Episodes")
        }
    }

    /// Regular seasons, then specials, then what has no number.
    static func rank(_ number: Int?) -> (Int, Int) {
        switch number {
        case 0: (1, 0)
        case let number?: (0, number)
        case nil: (2, 0)
        }
    }
}

extension DownloadGroup {
    /// In the order of `items`, which has each season's episodes together.
    var seasons: [DownloadSeason] {
        Dictionary(grouping: items, by: \.seasonNumber)
            .map { DownloadSeason(number: $0.key, items: $0.value) }
            .sorted { DownloadSeason.rank($0.number) < DownloadSeason.rank($1.number) }
    }
}

enum DownloadSelectionText {
    /// "3 of 8 selected".
    static func count(_ selected: Int, of total: Int) -> String {
        String(localized: "\(selected) of \(total) selected", comment: "downloads chosen in a season or show")
    }
}

/// A season under its show's header: folds and unfolds its episodes, and in
/// Edit mode selects them all, folded or not.
struct DownloadSeasonRow: View {
    let season: DownloadSeason
    let watchedCount: Int
    let selectedCount: Int
    let isFolded: Bool
    let isEditing: Bool
    let onFold: () -> Void
    let onSelect: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            // A button, not a tap: the Mac's keyboard reaches it.
            Button(action: isEditing ? onSelect : onFold) {
                HStack(spacing: MobileSpacing.md) {
                    if isEditing {
                        DownloadSelectionMark(isSelected: isAllSelected, isPartial: selectedCount > 0)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(season.title)
                            .font(MobileTypography.scaled(15, weight: .semibold))
                            .foregroundStyle(MobileColors.textPrimary)
                        Text(detail)
                            .font(MobileTypography.scaled(12))
                            .foregroundStyle(MobileColors.textSecondary)
                    }
                    .multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                    if !isEditing {
                        DownloadFoldChevron(isFolded: isFolded)
                    }
                }
                .padding(.leading, MobileSpacing.md)
                .padding(.trailing, isEditing ? 0 : MobileSpacing.md)
                .padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(season.title), \(detail)")
            .accessibilityAddTraits(isEditing && isAllSelected ? .isSelected : [])
            .modifier(DownloadFoldSpeech(isFolded: isFolded, folds: !isEditing))

            if isEditing {
                DownloadFoldButton(name: season.title, isFolded: isFolded, action: onFold)
                    .padding(.trailing, MobileSpacing.md)
            }
        }
    }

    private var isAllSelected: Bool { selectedCount == season.items.count }

    /// "8 episodes · 3 watched · 4.2 GB"; how many are chosen, once any are.
    private var detail: String {
        if isEditing, selectedCount > 0 {
            return DownloadSelectionText.count(selectedCount, of: season.items.count)
        }
        let count = season.items.count
        let size = DownloadWatchPolicy.totalBytes(season.items.map(\.watchCandidate))
        return [
            count == 1 ? String(localized: "1 episode") : String(localized: "\(count) episodes"),
            watchedCount > 0 ? String(localized: "\(watchedCount) watched", comment: "how many episodes") : nil,
            ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
        ].compactMap { $0 }.joined(separator: " · ")
    }
}

/// The arrow of a row that folds: down while its episodes show.
struct DownloadFoldChevron: View {
    let isFolded: Bool

    var body: some View {
        Image(systemName: "chevron.down")
            .font(MobileTypography.scaled(14, weight: .semibold))
            .foregroundStyle(MobileColors.textSecondary)
            .rotationEffect(.degrees(isFolded ? -90 : 0))
            .frame(width: 30)
    }
}

/// The same arrow as a button of its own, where the row does something else too.
struct DownloadFoldButton: View {
    /// The show or season, for VoiceOver.
    let name: String
    let isFolded: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            DownloadFoldChevron(isFolded: isFolded)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
        .modifier(DownloadFoldSpeech(isFolded: isFolded))
    }
}

/// Says whether a row is folded and what pressing it does.
private struct DownloadFoldSpeech: ViewModifier {
    let isFolded: Bool
    /// False while pressing the row selects it instead.
    var folds = true

    func body(content: Content) -> some View {
        if folds {
            content
                .accessibilityValue(isFolded ? Text("Collapsed") : Text("Expanded"))
                .accessibilityHint(isFolded ? Text("Shows the episodes") : Text("Hides the episodes"))
        } else {
            content
        }
    }
}
