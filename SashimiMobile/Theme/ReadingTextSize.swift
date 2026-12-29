import SwiftUI

// Text follows the person's size (#943). Most screens stop at the first of the
// five accessibility sizes, past which fixed-width card rows break apart. Pages
// that are mostly text (title pages, Settings) follow it all the way.

private struct ChosenTextSizeKey: EnvironmentKey {
    static let defaultValue: DynamicTypeSize? = nil
}

extension EnvironmentValues {
    /// The size chosen in the system's settings, before the app's limit. Nil
    /// outside the app's window (previews, tests).
    fileprivate var chosenTextSize: DynamicTypeSize? {
        get { self[ChosenTextSizeKey.self] }
        set { self[ChosenTextSizeKey.self] = newValue }
    }
}

private struct AppTextSize: ViewModifier {
    @Environment(\.dynamicTypeSize) private var chosen

    func body(content: Content) -> some View {
        content
            .cardTextSize()
            .environment(\.chosenTextSize, chosen)
    }
}

private struct ReadingTextSize: ViewModifier {
    @Environment(\.chosenTextSize) private var chosen
    @Environment(\.dynamicTypeSize) private var current

    func body(content: Content) -> some View {
        content.environment(\.dynamicTypeSize, chosen ?? current)
    }
}

private struct WholeUntilLargeText: ViewModifier {
    @Environment(\.dynamicTypeSize) private var textSize

    func body(content: Content) -> some View {
        let isWhole = !textSize.isAccessibilitySize
        content.fixedSize(horizontal: isWhole, vertical: isWhole)
    }
}

extension View {
    /// The whole app's text, at its root.
    func appTextSize() -> some View { modifier(AppTextSize()) }

    /// A page of text: every size there is. Before `.sheet`, `.fullScreenCover`
    /// and the player, which would inherit it.
    func readingTextSize() -> some View { modifier(ReadingTextSize()) }

    /// Cards of a fixed width, on a reading page too.
    func cardTextSize() -> some View { dynamicTypeSize(...DynamicTypeSize.accessibility1) }

    /// `fixedSize()`, until the text is so large that a button's title may be
    /// wider than the page: then it wraps.
    func wholeUntilLargeText() -> some View { modifier(WholeUntilLargeText()) }
}

/// A label whose icon goes above its text at the accessibility text sizes. The
/// system's keeps the icon beside it, which leaves the words half the width.
struct ReadingLabelStyle: LabelStyle {
    /// For a plain row, whose icon the list gives the tint.
    var tintsIcon = false
    @Environment(\.dynamicTypeSize) private var textSize

    func makeBody(configuration: Configuration) -> some View {
        if textSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 8) {
                if tintsIcon {
                    configuration.icon.foregroundStyle(.tint)
                } else {
                    configuration.icon
                }
                configuration.title.multilineTextAlignment(.leading)
            }
        } else {
            Label(configuration)
        }
    }
}

/// An `HStack` that gives its parts the full width once they no longer fit
/// beside each other: at the accessibility text sizes.
struct ReadingRow<Content: View>: View {
    enum LargeLayout {
        /// One under the other.
        case stacks
        /// Onto further lines, for short pieces.
        case wraps
    }

    var alignment = VerticalAlignment.center
    var spacing: CGFloat?
    var large = LargeLayout.stacks
    @ViewBuilder let content: Content
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        if !textSize.isAccessibilitySize {
            HStack(alignment: alignment, spacing: spacing) { content }
        } else if large == .stacks {
            VStack(alignment: .leading, spacing: spacing) { content }
        } else {
            WrappingHStack(spacing: spacing ?? 8) { content }
        }
    }
}
