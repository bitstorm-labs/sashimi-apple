import SwiftUI

/// Home's Wrapped banner for the signed-in user: shown while the window is
/// open and the viewer eligible, until dismissed for this year on this device.
/// `onDismissed` runs after the dismissal, so Home can send focus to its
/// default (the first Home row) rather than let the engine drop it on the rail.
struct TVWrappedHomeBanner: View {
    var onDismissed: () -> Void = {}
    @ObservedObject private var store = WrappedStore.shared

    var body: some View {
        // `dismissalVersion` is published, so a dismissal re-reads `showsBanner`
        // and the banner leaves the tree.
        if store.showsBanner, let wrapped = store.wrapped {
            TVWrappedBanner(wrapped: wrapped, onOpen: store.openStory, onDismiss: {
                store.dismissBanner()
                onDismissed()
            })
        }
    }
}

/// The banner itself, given its year: "Watch" opens the story and "Not now"
/// dismisses it. Kept compact: on Home it takes the hero's bottom band. It
/// never claims default focus; Home's first row keeps that.
struct TVWrappedBanner: View {
    let wrapped: Wrapped
    let onOpen: () -> Void
    let onDismiss: () -> Void

    private let theme = WrappedThemeColors.purple

    var body: some View {
        HStack(spacing: 28) {
            Image(systemName: "sparkles")
                .font(.system(size: 40, weight: .semibold))
                .foregroundStyle(Color(theme.secondary))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 14) {
                    Text(WrappedFormat.entryTitle(year: wrapped.year))
                        .font(.system(size: 34, weight: .bold))
                        .foregroundStyle(Color(theme.text))
                    if wrapped.preview {
                        Text("Preview")
                            .font(.system(size: 20, weight: .bold))
                            .foregroundStyle(Color(theme.background))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 4)
                            .background(Capsule().fill(Color(theme.secondary)))
                    }
                }
                Text("Your year on Sashimi")
                    .font(.system(size: 24, weight: .medium))
                    .foregroundStyle(Color(theme.secondary))
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            ActionButton(title: "Watch", icon: "play.fill", isPrimary: true, action: onOpen)
            ActionButton(title: "Not now", icon: "xmark", action: onDismiss)
        }
        .padding(.horizontal, 36)
        .padding(.vertical, 18)
        .background(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(LinearGradient(colors: [Color(theme.background), Color(WrappedThemeColors.navy.background)],
                                     startPoint: .leading, endPoint: .trailing))
        )
        .padding(.horizontal, 80)
    }
}

/// Settings' Wrapped entry: never dismissible, shown under the entry rule,
/// right under Servers.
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
/// Debug builds only, with `SASHIMI_WRAPPED_DEMO` set: the story plays the
/// fixture at launch with no server, over the banner and the Settings row.
/// Closing it leaves the banner focused; "Not now" moves focus to the row
/// below it, the way Home's default takes it.
struct TVWrappedDemoRoot: View {
    let wrapped: Wrapped
    @State private var isStoryPresented = true
    @State private var bannerDismissed = false
    @Environment(\.resetFocus) private var resetFocus
    @Namespace private var demoScope

    var body: some View {
        VStack(alignment: .leading, spacing: 48) {
            Text("Wrapped demo")
                .font(.system(size: 48, weight: .bold))
                .padding(.horizontal, 80)
            if !bannerDismissed {
                TVWrappedBanner(wrapped: wrapped, onOpen: { isStoryPresented = true }, onDismiss: {
                    bannerDismissed = true
                    resetFocus(in: demoScope)
                })
                .focusSection()
            }
            SettingsOptionRow(icon: "sparkles", title: WrappedFormat.entryTitle(year: wrapped.year),
                              subtitle: "Your year on Sashimi", action: { isStoryPresented = true })
                .prefersDefaultFocus(bannerDismissed, in: demoScope)
                .padding(.horizontal, 80)
            Spacer()
        }
        .padding(.top, 60)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(SashimiTheme.background.ignoresSafeArea())
        .focusScope(demoScope)
        .fullScreenCover(isPresented: $isStoryPresented) {
            TVWrappedStoryView(wrapped: wrapped, posters: WrappedDemo.posters()) {
                isStoryPresented = false
            }
        }
    }
}
#endif
