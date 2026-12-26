import SwiftUI

struct ActionButton: View {
    let title: String
    /// What VoiceOver says when the title alone doesn't tell what pressing does.
    var spokenTitle: String?
    let icon: String
    var isPrimary: Bool = false
    var isActive: Bool = false
    /// A longer title to come, whose width is held so the row doesn't move.
    var expectedTitle: String?
    let action: () -> Void

    @FocusState private var isFocused: Bool

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                ZStack {
                    if let expectedTitle { Text(expectedTitle).hidden() }
                    Text(title)
                }
            }
            .font(.subheadline)
            .fontWeight(.semibold)
            .padding(.horizontal, isPrimary ? 24 : 16)
            .padding(.vertical, 10)
            .foregroundStyle(isPrimary ? .black : (isActive ? SashimiTheme.accentText : .white))
            .background(
                isPrimary ? AnyShapeStyle(Color.white) : AnyShapeStyle(SashimiTheme.cardBackground)
            )
            .clipShape(Capsule())
            .overlay(
                Capsule()
                    .stroke(isFocused ? SashimiTheme.focus : .clear, lineWidth: 3)
            )
            .shadow(color: isFocused ? SashimiTheme.focusGlow : .clear, radius: 12)
            .scaleEffect(isFocused ? 1.05 : 1.0)
            .animation(.spring(response: 0.3), value: isFocused)
        }
        .buttonStyle(PlainNoHighlightButtonStyle())
        .focused($isFocused)
        .accessibilityLabel(spokenTitle ?? title)
        .accessibilityAddTraits(isPrimary ? .startsMediaSession : [])
    }
}
