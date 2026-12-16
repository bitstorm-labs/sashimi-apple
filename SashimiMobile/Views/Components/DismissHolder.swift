import SwiftUI

/// Keeps a page's `dismiss` without the page reading it.
///
/// SwiftUI hands every presented page a new `dismiss` each time anything above
/// it redraws (network state, download progress). A title page that reads it
/// redraws too, covers and all, and SwiftUI sometimes answers by rebuilding the
/// player open over the page: the film starts again from the beginning. Read
/// here instead, the redraw stops at this empty view.
@MainActor
final class DismissHolder: ObservableObject {
    fileprivate var action: DismissAction?

    func callAsFunction() { action?() }
}

private struct DismissReader: View {
    let holder: DismissHolder
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        holder.action = dismiss
        return Color.clear.accessibilityHidden(true)
    }
}

extension View {
    func holdsDismiss(in holder: DismissHolder) -> some View {
        background(DismissReader(holder: holder))
    }
}
