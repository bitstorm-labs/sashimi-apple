import SwiftUI

/// Nav-item style with no default tvOS focus platter — focus is shown by the
/// soft highlight we draw ourselves. Only a subtle press-scale remains.
struct SidebarButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}
