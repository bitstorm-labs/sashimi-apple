import SwiftUI

/// The Home banner for the signed-in user's Wrapped: shown while the window is
/// open and the viewer eligible, until dismissed for this year on this device.
struct MobileWrappedHomeBanner: View {
    @ObservedObject private var store = WrappedStore.shared

    var body: some View {
        // `dismissalVersion` is published, so a dismissal re-reads `showsBanner`.
        if store.showsBanner, let wrapped = store.wrapped {
            MobileWrappedBanner(wrapped: wrapped, onOpen: store.openStory, onDismiss: store.dismissBanner)
                .id(store.dismissalVersion)
        }
    }
}

/// The banner itself, given its year: tap opens the story, X dismisses it.
struct MobileWrappedBanner: View {
    let wrapped: Wrapped
    let onOpen: () -> Void
    let onDismiss: () -> Void

    private let theme = WrappedThemeColors.purple

    var body: some View {
        HStack(spacing: 0) {
            Button(action: onOpen) {
                HStack(spacing: MobileSpacing.sm) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(Color(theme.secondary))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: MobileSpacing.xs) {
                            Text(WrappedFormat.entryTitle(year: wrapped.year))
                                .font(MobileTypography.title)
                                .foregroundStyle(Color(theme.text))
                            if wrapped.preview {
                                Text("Preview")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundStyle(Color(theme.background))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(Color(theme.secondary)))
                            }
                        }
                        Text("Your year on Sashimi")
                            .font(MobileTypography.bodySmall)
                            .foregroundStyle(Color(theme.secondary))
                    }
                    Spacer(minLength: 0)
                }
                .padding(.vertical, MobileSpacing.sm)
                .padding(.leading, MobileSpacing.md)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)

            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color(theme.secondary))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss")
            .padding(.trailing, MobileSpacing.xxs)
        }
        .background(
            RoundedRectangle(cornerRadius: MobileCornerRadius.xl, style: .continuous)
                .fill(LinearGradient(colors: [Color(theme.background), Color(WrappedThemeColors.navy.background)],
                                     startPoint: .leading, endPoint: .trailing))
        )
        .padding(.horizontal, MobileSpacing.md)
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
/// Debug builds only, with `SASHIMI_WRAPPED_DEMO` set: the story plays the
/// fixture at launch with no server, over the banner and the Settings row.
struct MobileWrappedDemoRoot: View {
    let wrapped: Wrapped
    @State private var isStoryPresented = true
    @State private var bannerDismissed = false

    var body: some View {
        NavigationStack {
            List {
                if !bannerDismissed {
                    MobileWrappedBanner(wrapped: wrapped, onOpen: { isStoryPresented = true },
                                        onDismiss: { bannerDismissed = true })
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }
                MobileWrappedSettingsRow(wrapped: wrapped, onOpen: { isStoryPresented = true })
            }
            .navigationTitle("Wrapped demo")
        }
        .fullScreenCover(isPresented: $isStoryPresented) {
            MobileWrappedStoryView(wrapped: wrapped, posters: WrappedDemo.posters()) {
                isStoryPresented = false
            }
        }
    }
}
#endif
