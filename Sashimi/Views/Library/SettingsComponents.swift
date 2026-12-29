import SwiftUI

// The rows and containers every settings screen is built from.

struct SettingsOptionRow: View {
    let icon: String
    let title: String
    let subtitle: String
    let action: () -> Void
    @FocusState private var isFocused: Bool

    var body: some View {
        Button(action: action) {
            HStack(spacing: 16) {
                Image(systemName: icon)
                    .font(Typography.title)
                    .foregroundStyle(isFocused ? .white : SashimiTheme.accent)
                    .frame(width: 50)

                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(Typography.title)
                        .foregroundStyle(isFocused ? .white : SashimiTheme.textPrimary)

                    Text(subtitle)
                        .font(Typography.caption)
                        .foregroundStyle(isFocused ? .white.opacity(0.8) : SashimiTheme.textTertiary)
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(Typography.bodySmall)
                    .foregroundStyle(isFocused ? .white.opacity(0.8) : SashimiTheme.textTertiary)
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 24)
            // Shared focus treatment: a faint accent fill + accent ring
            // (matches every other row — HomeRowToggleButton, etc.). A solid
            // focus fill would swallow the white-on-focus text.
            .focusHighlight(isFocused, cornerRadius: 16)
        }
        .buttonStyle(PlainNoHighlightButtonStyle())
        .accessibilityLabel("\(title), \(subtitle)")
        .focused($isFocused)
    }
}

struct SettingsInfoRow: View {
    let label: String
    let value: String

    var body: some View {
        HStack {
            Text(label)
                .font(Typography.bodySmall)
                .foregroundStyle(SashimiTheme.textSecondary)

            Spacer()

            Text(value)
                .font(Typography.bodySmall.weight(.medium))
                .foregroundStyle(SashimiTheme.textPrimary)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(SashimiTheme.cardBackground)
        )
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Settings Container (styled background + width constraint)

struct SettingsContainer<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        ZStack {
            SashimiTheme.background.ignoresSafeArea()

            ScrollView {
                VStack(spacing: 30) {
                    content
                        .frame(maxWidth: 900)
                        .padding(.top, 40)
                }
            }
        }
    }
}

struct SettingsToggleRow: View {
    let title: String
    @Binding var isOn: Bool
    @FocusState private var isFocused: Bool

    var body: some View {
        Button {
            isOn.toggle()
        } label: {
            HStack {
                Text(title)
                    .font(Typography.body)
                    .foregroundStyle(SashimiTheme.textPrimary)
                Spacer()
                Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                    .font(Typography.titleSmall)
                    .foregroundStyle(isOn ? SashimiTheme.accent : SashimiTheme.textTertiary)
            }
        }
        .buttonStyle(PlainNoHighlightButtonStyle())
        .spokenSwitch(title, isOn: isOn)
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .focusHighlight(isFocused, cornerRadius: 12)
        .focused($isFocused)
    }
}

// MARK: - Settings Section Container

struct SettingsSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(Typography.bodySmall.weight(.semibold))
                .foregroundStyle(SashimiTheme.textSecondary)
                .padding(.leading, 8)
                .accessibilityAddTraits(.isHeader)

            VStack(spacing: 8) {
                content()
            }
        }
    }
}

// MARK: - Settings Navigation Row

struct SettingsNavigationRow<Destination: View>: View {
    let title: String
    var subtitle: String = ""
    @ViewBuilder let destination: () -> Destination
    @FocusState private var isFocused: Bool

    var body: some View {
        NavigationLink(destination: destination) {
            HStack {
                Text(title)
                    .font(Typography.body)
                    .foregroundStyle(SashimiTheme.textPrimary)

                Spacer()

                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(Typography.caption)
                        .foregroundStyle(SashimiTheme.textTertiary)
                }

                Image(systemName: "chevron.right")
                    .font(Typography.captionSmall.weight(.semibold))
                    .foregroundStyle(SashimiTheme.textTertiary)
            }
        }
        .buttonStyle(PlainNoHighlightButtonStyle())
        .accessibilityLabel(subtitle.isEmpty ? title : "\(title), \(subtitle)")
        .padding(.horizontal, 24)
        .padding(.vertical, 18)
        .focusHighlight(isFocused, cornerRadius: 14)
        .focused($isFocused)
    }
}

// MARK: - Settings Picker Option Row (for selection lists)

struct SettingsPickerOptionRow: View {
    let title: String
    var subtitle: String = ""
    let isSelected: Bool
    let action: () -> Void
    @FocusState private var isFocused: Bool

    var body: some View {
        Button(action: action) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(Typography.body)
                        .foregroundStyle(SashimiTheme.textPrimary)

                    if !subtitle.isEmpty {
                        Text(subtitle)
                            .font(Typography.captionSmall)
                            .foregroundStyle(SashimiTheme.textTertiary)
                    }
                }

                Spacer()

                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(Typography.title)
                        .foregroundStyle(SashimiTheme.accent)
                }
            }
        }
        .buttonStyle(PlainNoHighlightButtonStyle())
        .accessibilityLabel(subtitle.isEmpty ? title : "\(title), \(subtitle)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .padding(.horizontal, 24)
        .padding(.vertical, 18)
        .focusHighlight(isFocused, cornerRadius: 14)
        .focused($isFocused)
    }
}
