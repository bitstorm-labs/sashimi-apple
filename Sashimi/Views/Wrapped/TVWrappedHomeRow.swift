import SwiftUI

/// Home's Wrapped row for the signed-in user, pinned above every other row:
/// shown while the window is open and the viewer eligible, until "Hide
/// Wrapped" hides it for this year on this device. `onHidden` runs just
/// before the row goes, so Home can arm its rail-drift guard and send focus to
/// its default (the first real row) rather than let the engine drop it on the
/// rail. While it shows, this year's card is Home's default focus
/// (`focusScope`), so launch focus lands on it with the hero's text in full
/// view above it. `onFocused` lets Home scroll back to the top whenever a card
/// has focus. Earlier years follow this year's card, each opening its own story.
struct TVWrappedHomeRow: View {
    var focusScope: Namespace.ID?
    var onFocused: () -> Void = {}
    var onHidden: () -> Void = {}
    @ObservedObject private var store = WrappedStore.shared

    var body: some View {
        // `dismissalVersion` is published, so hiding re-reads `showsHomeRow`
        // and the row leaves the tree.
        if store.showsHomeRow, let wrapped = store.wrapped {
            TVWrappedRow(wrapped: wrapped, focusScope: focusScope, onFocused: onFocused,
                         onOpen: { year in Task { await store.openStory(year: year) } }, onHide: {
                // Guard first, as the banner's "Not now" did (#920): the
                // parent defers only its focus reset to the next runloop.
                onHidden()
                store.hideHomeRow()
            })
        }
    }
}

/// The row itself, given this year's Wrapped: just another Home row, drawn
/// like Continue Watching (a row title over a horizontal run of 440x248 cards,
/// each with its title and caption under it): this year, then each earlier
/// year. Given a `focusScope`, this year's card prefers default focus in it,
/// as the first row on Home does. `onOpen` gets the chosen card's year.
struct TVWrappedRow: View {
    let wrapped: Wrapped
    var focusScope: Namespace.ID?
    var onFocused: () -> Void = {}
    let onOpen: (Int) -> Void
    let onHide: () -> Void
    @Namespace private var ownScope

    static let title = "Sashimi Wrapped"

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text(Self.title)
                .font(.system(size: 40, weight: .bold))
                .foregroundStyle(SashimiTheme.textPrimary)
                .padding(.horizontal, 80)
                .accessibilityAddTraits(.isHeader)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 40) {
                    ForEach(WrappedPolicy.rowYears(for: wrapped), id: \.self) { year in
                        let isThisYear = year == wrapped.year
                        TVWrappedCard(year: year, preview: isThisYear && wrapped.preview, onFocused: onFocused,
                                      onOpen: { onOpen(year) }, onHide: onHide)
                            .prefersDefaultFocus(isThisYear && focusScope != nil, in: focusScope ?? ownScope)
                    }
                }
                .padding(.horizontal, 80)
                .padding(.vertical, 20)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .focusSection()
    }
}

/// One Continue Watching-sized card: the purple Wrapped tile, then "Your 2026,
/// wrapped" and its caption under it. Select opens that year's story;
/// long-press offers "Hide Wrapped" (the whole row).
struct TVWrappedCard: View {
    let year: Int
    /// This year's preview badge; earlier years never have one.
    var preview = false
    var onFocused: () -> Void = {}
    let onOpen: () -> Void
    let onHide: () -> Void
    @FocusState private var isFocused: Bool

    static let size = CGSize(width: 440, height: 248)
    private let theme = WrappedThemeColors.purple

    var body: some View {
        Button(action: onOpen) {
            VStack(alignment: .leading, spacing: 14) {
                tile
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                    .overlay(
                        RoundedRectangle(cornerRadius: 16)
                            .stroke(isFocused ? SashimiTheme.focus : .clear, lineWidth: 4)
                    )
                    .shadow(color: isFocused ? SashimiTheme.focusGlow : .clear, radius: 15)

                VStack(alignment: .leading, spacing: 4) {
                    Text(WrappedFormat.homeCardTitle(year: year))
                        .font(.system(size: 28, weight: .semibold))
                        .foregroundStyle(SashimiTheme.textPrimary)
                        .lineLimit(1)
                    Text(WrappedFormat.homeCardCaption)
                        .font(.system(size: 20))
                        .foregroundStyle(SashimiTheme.textSecondary)
                        .lineLimit(1)
                }
                .frame(width: Self.size.width, alignment: .leading)
            }
            .scaleEffect(isFocused ? 1.05 : 1.0)
            .animation(.spring(response: 0.35, dampingFraction: 0.7), value: isFocused)
        }
        .buttonStyle(PlainNoHighlightButtonStyle())
        .focused($isFocused)
        .homeCard(String(year))
        .onChange(of: isFocused) { _, focused in
            if focused { onFocused() }
        }
        .contextMenu {
            Button(action: onHide) {
                Label("Hide Wrapped", systemImage: "eye.slash")
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Plays your year on Sashimi. Press and hold for Hide Wrapped.")
        .accessibilityAction(named: "Hide Wrapped", onHide)
    }

    /// The purple tile: sparkles over the year, like a poster for the story.
    private var tile: some View {
        ZStack {
            Color(theme.background)
            VStack(spacing: 10) {
                Image(systemName: "sparkles")
                    .font(.system(size: 64, weight: .semibold))
                    .foregroundStyle(Color(theme.secondary))
                Text(verbatim: String(year))
                    .font(.system(size: 56, weight: .heavy, design: .rounded))
                    .foregroundStyle(Color(theme.text))
                Text("Wrapped")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(Color(theme.secondary))
            }
            .accessibilityHidden(true)
            if preview {
                Text("Preview")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(Color(theme.background))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(Color(theme.secondary)))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .padding(12)
            }
        }
        .frame(width: Self.size.width, height: Self.size.height)
    }
}

/// Settings' Wrapped entry: never hidden, shown under the entry rule, right
/// under Servers.
struct TVWrappedSettingsRow: View {
    @ObservedObject private var store = WrappedStore.shared

    var body: some View {
        if store.showsEntry, let wrapped = store.wrapped {
            SettingsOptionRow(icon: "sparkles", title: WrappedFormat.entryTitle(year: wrapped.year),
                              subtitle: String(localized: "Your year on Sashimi"), action: store.openStory)
        }
    }
}

#if DEBUG
/// Debug builds only, with `SASHIMI_WRAPPED_DEMO` set: a stand-in Home (the
/// Wrapped row over a placeholder Continue Watching row) and the Settings row,
/// with no server. The story plays at launch unless `SASHIMI_WRAPPED_DEMO_HOME`
/// is set. The card takes launch focus, as on Home; "Hide Wrapped" hands focus
/// to the placeholder row.
struct TVWrappedDemoRoot: View {
    let wrapped: Wrapped
    @State private var isStoryPresented = !WrappedDemo.startsOnHome
    @State private var rowHidden = false
    @Environment(\.resetFocus) private var resetFocus
    @Namespace private var demoScope

    var body: some View {
        VStack(alignment: .leading, spacing: 40) {
            Text("Wrapped demo")
                .font(.system(size: 48, weight: .bold))
                .padding(.horizontal, 80)
            if !rowHidden {
                TVWrappedRow(wrapped: wrapped, focusScope: demoScope, onOpen: { _ in isStoryPresented = true }, onHide: {
                    rowHidden = true
                    DispatchQueue.main.async { resetFocus(in: demoScope) }
                })
            }
            placeholderRow
            SettingsOptionRow(icon: "sparkles", title: WrappedFormat.entryTitle(year: wrapped.year),
                              subtitle: String(localized: "Your year on Sashimi"), action: { isStoryPresented = true })
                .padding(.horizontal, 80)
            Spacer()
        }
        .padding(.top, 60)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(SashimiTheme.background.ignoresSafeArea())
        .focusScope(demoScope)
        // As MainTabView's launch handoff does: the engine only re-reads the
        // scope's default focus when kicked.
        .onAppear { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { resetFocus(in: demoScope) } }
        .fullScreenCover(isPresented: $isStoryPresented) {
            TVWrappedStoryView(wrapped: wrapped, posters: WrappedDemo.posters()) {
                isStoryPresented = false
            }
        }
    }

    /// Continue Watching's shape: a titled row of 440x248 cards.
    private var placeholderRow: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Continue Watching")
                .font(.system(size: 40, weight: .bold))
                .foregroundStyle(SashimiTheme.textPrimary)
                .padding(.horizontal, 80)
            HStack(spacing: 40) {
                ForEach(0..<3, id: \.self) { index in
                    Button {} label: {
                        RoundedRectangle(cornerRadius: 16)
                            .fill(Color.gray.opacity(0.35))
                            .frame(width: 440, height: 248)
                    }
                    .buttonStyle(.card)
                    .prefersDefaultFocus(rowHidden && index == 0, in: demoScope)
                }
            }
            .padding(.horizontal, 80)
        }
        .focusSection()
    }
}
#endif
