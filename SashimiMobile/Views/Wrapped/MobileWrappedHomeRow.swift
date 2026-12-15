import SwiftUI

/// Home's Wrapped row for the signed-in user, pinned above every other row:
/// shown while the window is open and the viewer eligible, until "Hide
/// Wrapped" (the card's context menu) hides it for this year on this device.
/// Just another Home row, drawn like Continue Watching: a row title over a
/// horizontally scrolling run of cards `continueWatchingWidth` wide, each with
/// its title and caption under it: this year, then each earlier year.
struct MobileWrappedHomeRow: View {
    let continueWatchingWidth: CGFloat
    @ObservedObject private var store = WrappedStore.shared

    static let title = String(localized: "Sashimi Wrapped")

    var body: some View {
        // `dismissalVersion` is published, so hiding re-reads `showsHomeRow`.
        if store.showsHomeRow, let wrapped = store.wrapped {
            VStack(alignment: .leading, spacing: MobileSpacing.sm) {
                Text(Self.title)
                    .font(MobileTypography.headline)
                    .foregroundStyle(MobileColors.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.horizontal, MobileSpacing.md)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: MobileSpacing.md) {
                        ForEach(WrappedPolicy.rowYears(for: wrapped), id: \.self) { year in
                            MobileWrappedCard(year: year, preview: year == wrapped.year && wrapped.preview,
                                              width: continueWatchingWidth,
                                              onOpen: { Task { await store.openStory(year: year) } },
                                              onHide: store.hideHomeRow)
                        }
                    }
                    .padding(.horizontal, MobileSpacing.md)
                }
            }
        }
    }
}

/// A Continue Watching-sized card: the purple Wrapped tile, then "Your 2026,
/// wrapped" and its caption under it. A tap opens that year's story; the
/// context menu (long-press, or right-click on a Mac) offers "Hide Wrapped"
/// (the whole row).
struct MobileWrappedCard: View {
    let year: Int
    /// This year's preview badge; earlier years never have one.
    var preview = false
    let width: CGFloat
    let onOpen: () -> Void
    let onHide: () -> Void

    private let theme = WrappedThemeColors.purple

    var body: some View {
        Button(action: onOpen) {
            VStack(alignment: .leading, spacing: MobileSpacing.xs) {
                tile
                    .clipShape(RoundedRectangle(cornerRadius: MobileCornerRadius.large))
                VStack(alignment: .leading, spacing: 3) {
                    Text(WrappedFormat.homeCardTitle(year: year))
                        .font(MobileTypography.title)
                        .foregroundStyle(MobileColors.textPrimary)
                        .lineLimit(1)
                    Text(WrappedFormat.homeCardCaption)
                        .font(MobileTypography.caption)
                        .foregroundStyle(MobileColors.textSecondary)
                        .lineLimit(1)
                }
            }
            .frame(width: width, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(action: onHide) {
                Label("Hide Wrapped", systemImage: "eye.slash")
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Plays your year on Sashimi")
        .accessibilityAction(named: "Hide Wrapped", onHide)
    }

    /// The purple tile: sparkles over the year, like a poster for the story.
    private var tile: some View {
        ZStack {
            Color(theme.background)
            VStack(spacing: 4) {
                Image(systemName: "sparkles")
                    .font(.system(size: width * 0.11, weight: .semibold))
                    .foregroundStyle(Color(theme.secondary))
                Text(verbatim: String(year))
                    .font(.system(size: width * 0.11, weight: .heavy, design: .rounded))
                    .foregroundStyle(Color(theme.text))
                Text("Wrapped")
                    .font(.system(size: width * 0.055, weight: .semibold))
                    .foregroundStyle(Color(theme.secondary))
            }
            .accessibilityHidden(true)
            if preview {
                Text("Preview")
                    .font(MobileTypography.scaled(11, weight: .bold))
                    .foregroundStyle(Color(theme.background))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color(theme.secondary)))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .padding(8)
            }
        }
        .frame(width: width, height: width * 9 / 16)
    }
}

/// Settings' Wrapped entry: never dismissible, shown under the entry rule.
struct MobileWrappedSettingsSection: View {
    @ObservedObject private var store = WrappedStore.shared

    var body: some View {
        if store.showsEntry, let wrapped = store.wrapped {
            MobileWrappedSettingsRow(wrapped: wrapped, onOpen: store.openStory)
        }
    }
}

struct MobileWrappedSettingsRow: View {
    let wrapped: Wrapped
    let onOpen: () -> Void

    var body: some View {
        Section {
            Button(action: onOpen) {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        // Concrete colours: the hierarchical `.primary` and
                        // `.secondary` resolve against the button's tint here.
                        Text(WrappedFormat.entryTitle(year: wrapped.year))
                            .foregroundStyle(Color.primary)
                        Text("Your year on Sashimi")
                            .font(.caption)
                            .foregroundStyle(Color.secondary)
                    }
                } icon: {
                    Image(systemName: "sparkles")
                }
            }
        }
    }
}

#if DEBUG
/// Debug builds only, with `SASHIMI_WRAPPED_DEMO` set: a stand-in Home (the
/// Wrapped row over a placeholder Continue Watching row) and the Settings row,
/// with no server. The story plays at launch unless `SASHIMI_WRAPPED_DEMO_HOME`
/// is set.
struct MobileWrappedDemoRoot: View {
    let wrapped: Wrapped
    @State private var isStoryPresented = !WrappedDemo.startsOnHome
    @State private var rowHidden = false

    var body: some View {
        NavigationStack {
            // Laid out as PhoneHomeView lays out its rows.
            ScrollView {
                VStack(alignment: .leading, spacing: MobileSpacing.lg) {
                    if !rowHidden {
                        VStack(alignment: .leading, spacing: MobileSpacing.sm) {
                            Text(MobileWrappedHomeRow.title)
                                .font(MobileTypography.headline)
                                .foregroundStyle(MobileColors.textPrimary)
                            MobileWrappedCard(year: wrapped.year, preview: wrapped.preview,
                                              width: PhoneSizing.continueWatchingWidth,
                                              onOpen: { isStoryPresented = true }, onHide: { rowHidden = true })
                        }
                        .padding(.horizontal, MobileSpacing.md)
                    }
                    placeholderRow
                    List {
                        MobileWrappedSettingsRow(wrapped: wrapped, onOpen: { isStoryPresented = true })
                    }
                    .frame(height: 140)
                    .scrollDisabled(true)
                }
                .padding(.vertical, MobileSpacing.sm)
            }
            .navigationTitle("Wrapped demo")
        }
        .fullScreenCover(isPresented: $isStoryPresented) {
            MobileWrappedStoryView(wrapped: wrapped, posters: WrappedDemo.posters()) {
                isStoryPresented = false
            }
        }
    }

    /// Continue Watching's shape: a titled, horizontally scrolling row of
    /// 16:9 cards.
    private var placeholderRow: some View {
        VStack(alignment: .leading, spacing: MobileSpacing.sm) {
            Text("Continue Watching")
                .font(MobileTypography.headline)
                .foregroundStyle(MobileColors.textPrimary)
                .padding(.horizontal, MobileSpacing.md)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: MobileSpacing.md) {
                    ForEach(0..<3, id: \.self) { _ in
                        RoundedRectangle(cornerRadius: MobileCornerRadius.medium)
                            .fill(Color.gray.opacity(0.35))
                            .frame(width: PhoneSizing.continueWatchingWidth,
                                   height: PhoneSizing.continueWatchingWidth * 9 / 16)
                    }
                }
                .padding(.horizontal, MobileSpacing.md)
            }
        }
    }
}
#endif
