import SwiftUI

/// The alert for a shared Plex server that Switch Server couldn't add (#958).
private struct ServerSwitcherFailureAlert: ViewModifier {
    @ObservedObject var switcher: ServerSwitcherModel

    func body(content: Content) -> some View {
        content.alert(
            Text(verbatim: switcher.failure ?? ""),
            isPresented: Binding(
                get: { switcher.failure != nil },
                set: { if !$0 { switcher.failure = nil } }
            )
        ) {
            Button("OK", role: .cancel) { switcher.failure = nil }
        }
    }
}

extension View {
    func serverSwitcherFailureAlert(_ switcher: ServerSwitcherModel) -> some View {
        modifier(ServerSwitcherFailureAlert(switcher: switcher))
    }
}
