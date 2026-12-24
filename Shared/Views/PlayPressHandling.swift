import SwiftUI

extension View {
    /// Starts what a press on Play waited for, unless the viewer has moved on
    /// to something else, or left the page, meanwhile (#1166).
    func finishesPlayPress<Target>(
        _ press: Binding<PlayPress>,
        when choice: PlayChoice<Target>,
        hasMovedOn: Bool,
        perform: @escaping (PlayPress.Outcome<Target>) -> Void
    ) -> some View {
        onChange(of: choice) { _, choice in perform(press.wrappedValue.settle(choice)) }
            .onChange(of: hasMovedOn) { _, hasMovedOn in if hasMovedOn { press.wrappedValue.cancel() } }
            .onDisappear { press.wrappedValue.cancel() }
    }
}
