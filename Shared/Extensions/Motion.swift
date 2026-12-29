import SwiftUI

extension View {
    /// `animation(_:value:)` for movement and cross-fades that only decorate:
    /// with Reduce Motion on, the change happens at once (#943).
    func motion<Value: Equatable>(_ animation: SwiftUI.Animation, value: Value) -> some View {
        modifier(MotionAnimation(animation: animation, value: value))
    }
}

private struct MotionAnimation<Value: Equatable>: ViewModifier {
    let animation: SwiftUI.Animation
    let value: Value
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.animation(reduceMotion ? nil : animation, value: value)
    }
}
