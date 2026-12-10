import SwiftUI

/// Home's Wrapped row for the signed-in user, pinned above every other row:
/// shown while the window is open and the viewer eligible, until "Hide
/// Wrapped" hides it for this year on this device. `onHidden` runs just
/// before the row goes, so Home can arm its rail-drift guard and send focus to
/// its default (the first real row) rather than let the engine drop it on the
/// rail. While it shows, the card is Home's default focus (`focusScope`), so
/// launch focus lands on it with the hero's text in full view above it.
/// `onFocused` lets Home scroll back to the top whenever the card has focus.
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
                         onOpen: store.openStory, onHide: {
                // Guard first, as the banner's "Not now" did (#920): the
                // parent defers only its focus reset to the next runloop.
                onHidden()
                store.hideHomeRow()
            })
        }
    }
}

/// The row itself, given its year: one wide card, no row title (the card
/// names itself), laid out like the other Home rows. Given a `focusScope`, the
/// card prefers default focus in it.
struct TVWrappedRow: View {
    let wrapped: Wrapped
    var focusScope: Namespace.ID?
    var onFocused: () -> Void = {}
    let onOpen: () -> Void
    let onHide: () -> Void
    @Namespace private var ownScope

    var body: some View {
        TVWrappedCard(wrapped: wrapped, onFocused: onFocused, onOpen: onOpen, onHide: onHide)
            .prefersDefaultFocus(focusScope != nil, in: focusScope ?? ownScope)
            .padding(.horizontal, 80)
            .padding(.vertical, 20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .focusSection()
    }
}

/// "Your 2026, wrapped": select opens the story, long-press offers "Hide
/// Wrapped". The same 900x180 tile Roku draws, focused like the other cards.
struct TVWrappedCard: View {
    let wrapped: Wrapped
    var onFocused: () -> Void = {}
    let onOpen: () -> Void
    let onHide: () -> Void
    @FocusState private var isFocused: Bool

    static let size = CGSize(width: 900, height: 180)
    private let theme = WrappedThemeColors.purple

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 32) {
                Image(systemName: "sparkles")
                    .font(.system(size: 56, weight: .semibold))
                    .foregroundStyle(Color(theme.secondary))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 16) {
                        Text(WrappedFormat.homeCardTitle(year: wrapped.year))
                            .font(.system(size: 40, weight: .bold))
                            .foregroundStyle(Color(theme.text))
                            .lineLimit(1)
                        if wrapped.preview {
                            Text("Preview")
                                .font(.system(size: 20, weight: .bold))
                                .foregroundStyle(Color(theme.background))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 4)
                                .background(Capsule().fill(Color(theme.secondary)))
                        }
                    }
                    Text(WrappedFormat.homeCardCaption)
                        .font(.system(size: 26, weight: .medium))
                        .foregroundStyle(Color(theme.secondary))
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 44)
            .frame(width: Self.size.width, height: Self.size.height)
            .background(RoundedRectangle(cornerRadius: 16).fill(Color(theme.background)))
            .overlay(
                RoundedRectangle(cornerRadius: 16)
                    .stroke(isFocused ? SashimiTheme.focus : .clear, lineWidth: 4)
            )
            .shadow(color: isFocused ? SashimiTheme.focusGlow : .clear, radius: 15)
            .scaleEffect(isFocused ? 1.05 : 1.0)
            .animation(.spring(response: 0.35, dampingFraction: 0.7), value: isFocused)
        }
        .buttonStyle(PlainNoHighlightButtonStyle())
        .focused($isFocused)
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
}

/// Settings' Wrapped entry: never hidden, shown under the entry rule, right
/// under Servers.
struct TVWrappedSettingsRow: View {
    @ObservedObject private var store = WrappedStore.shared

    var body: some View {
        if store.showsEntry, let wrapped = store.wrapped {
            SettingsOptionRow(icon: "sparkles", title: WrappedFormat.entryTitle(year: wrapped.year),
                              subtitle: "Your year on Sashimi", action: store.openStory)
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
                TVWrappedRow(wrapped: wrapped, focusScope: demoScope, onOpen: { isStoryPresented = true }, onHide: {
                    rowHidden = true
                    DispatchQueue.main.async { resetFocus(in: demoScope) }
                })
            }
            placeholderRow
            SettingsOptionRow(icon: "sparkles", title: WrappedFormat.entryTitle(year: wrapped.year),
                              subtitle: "Your year on Sashimi", action: { isStoryPresented = true })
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
