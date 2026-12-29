import SwiftUI

/// What a list screen last told the viewer. Setting the same words again is a
/// new message: it is said again, and stays up its full time (#943).
@propertyWrapper
struct ListMessage: DynamicProperty {
    struct Value: Equatable {
        var text: String? { didSet { number += 1 } }
        private var number = 0

        init(text: String? = nil) { self.text = text }
    }

    @State private var value = Value()

    var wrappedValue: String? {
        get { value.text }
        nonmutating set { value.text = newValue }
    }

    var projectedValue: Binding<Value> { $value }
}

extension View {
    /// A short message capsule at the bottom that hides itself.
    func listMessage(_ message: Binding<ListMessage.Value>) -> some View {
        overlay(alignment: .bottom) {
            if let text = message.wrappedValue.text {
                Text(text)
                    .font(MobileTypography.scaled(14, weight: .semibold))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(.bottom, 24)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .task(id: message.wrappedValue) {
                        try? await Task.sleep(for: Announcement.visibleFor(.seconds(2.5)))
                        guard !Task.isCancelled else { return }
                        withAnimation { message.wrappedValue.text = nil }
                    }
            }
        }
        .animation(.easeOut(duration: 0.2), value: message.wrappedValue.text)
        .onChange(of: message.wrappedValue, initial: true) { _, message in
            if let text = message.text, !text.isEmpty { Announcement.post(text) }
        }
    }
}
