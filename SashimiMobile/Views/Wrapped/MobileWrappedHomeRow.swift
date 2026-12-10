import SwiftUI

/// Home's Wrapped row for the signed-in user, pinned above every other row:
/// shown while the window is open and the viewer eligible, until "Hide
/// Wrapped" (the card's context menu) hides it for this year on this device.
/// `continueWatchingWidth` is the screen's Continue Watching card width; the
/// Wrapped card is two of those wide and one tall.
struct MobileWrappedHomeRow: View {
    let continueWatchingWidth: CGFloat
    @ObservedObject private var store = WrappedStore.shared

    var body: some View {
        // `dismissalVersion` is published, so hiding re-reads `showsHomeRow`.
        if store.showsHomeRow, let wrapped = store.wrapped {
            MobileWrappedCard(wrapped: wrapped, continueWatchingWidth: continueWatchingWidth,
                              onOpen: store.openStory, onHide: store.hideHomeRow)
                .padding(.horizontal, MobileSpacing.md)
        }
    }
}

/// "Your 2026, wrapped": a tap opens the story; the context menu (long-press,
/// or right-click on a Mac) offers "Hide Wrapped". No row title: the card
/// names itself, as on Roku and Android.
struct MobileWrappedCard: View {
    let wrapped: Wrapped
    let continueWatchingWidth: CGFloat
    let onOpen: () -> Void
    let onHide: () -> Void

    private let theme = WrappedThemeColors.purple

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: MobileSpacing.md) {
                Image(systemName: "sparkles")
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundStyle(Color(theme.secondary))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: MobileSpacing.xs) {
                        Text(WrappedFormat.homeCardTitle(year: wrapped.year))
                            .font(MobileTypography.title)
                            .foregroundStyle(Color(theme.text))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                        if wrapped.preview {
                            Text("Preview")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(Color(theme.background))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(Color(theme.secondary)))
                        }
                    }
                    Text(WrappedFormat.homeCardCaption)
                        .font(MobileTypography.bodySmall)
                        .foregroundStyle(Color(theme.secondary))
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, MobileSpacing.lg)
            .frame(maxWidth: continueWatchingWidth * 2 + MobileSpacing.md, alignment: .leading)
            .frame(height: continueWatchingWidth * 9 / 16)
            .background(
                RoundedRectangle(cornerRadius: MobileCornerRadius.large, style: .continuous)
                    .fill(Color(theme.background))
            )
            .contentShape(RoundedRectangle(cornerRadius: MobileCornerRadius.large, style: .continuous))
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
                        MobileWrappedCard(wrapped: wrapped, continueWatchingWidth: PhoneSizing.continueWatchingWidth,
                                          onOpen: { isStoryPresented = true }, onHide: { rowHidden = true })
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
