import SwiftUI
import UIKit
import XCTest

/// Reads the screen the way VoiceOver does. In both apps' tests.
@MainActor
enum ScreenReader {
    /// SwiftUI describes its views only to a running assistive technology or UI
    /// test. This is the switch a UI test turns on.
    static let isOn: Bool = {
        guard let library = dlopen("/usr/lib/libAccessibility.dylib", RTLD_NOW),
              let symbol = dlsym(library, "_AXSSetAutomationEnabled") else { return false }
        unsafeBitCast(symbol, to: (@convention(c) (Int32) -> Void).self)(1)
        return true
    }()

    /// Shows a page and waits until it has appeared. SwiftUI skips `onChange`
    /// for a press made before that, which only a test is quick enough to do.
    static func present(_ page: some View, in window: UIWindow) async throws {
        var hasAppeared = false
        window.rootViewController = UIHostingController(rootView: page.onAppear { hasAppeared = true })
        window.makeKeyAndVisible()
        // The limit only ends a hang.
        for _ in 0..<600 where !hasAppeared { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(hasAppeared, "the page has appeared")
    }

    /// Everything with something to say, in reading order.
    static func elements(in object: NSObject) -> [NSObject] {
        all(in: object).filter { $0.accessibilityLabel != nil }
    }

    /// Everything VoiceOver stops on, also what has no name.
    static func all(in object: NSObject) -> [NSObject] {
        if object.isAccessibilityElement { return [object] }
        let children: [Any]
        if let list = object as? UICollectionView {
            // A list describes only its headers itself; its rows are read from their cells.
            children = list.subviews.filter { !$0.isHidden && $0.alpha > 0 }.sorted { $0.frame.minY < $1.frame.minY }
        } else {
            let elements = object.accessibilityElements ?? (0..<max(0, min(object.accessibilityElementCount(), 1000)))
                .compactMap { object.accessibilityElement(at: $0) }
            children = elements.isEmpty ? (object as? UIView)?.subviews ?? [] : elements
        }
        return children.flatMap { ($0 as? NSObject).map(Self.all(in:)) ?? [] }
    }

    /// Buttons without a name, or whose name is a picture's file or symbol
    /// name ("checkmark.circle.fill").
    static func unnamedButtons(in object: NSObject) -> [String] {
        all(in: object).filter { $0.accessibilityTraits.contains(.button) }.compactMap { button in
            let name = button.accessibilityLabel ?? ""
            let isSymbol = name.range(of: #"^[a-z0-9]+(\.[a-z0-9]+)+$"#, options: .regularExpression) != nil
            return name.isEmpty || isSymbol ? "\"\(name)\" at \(button.accessibilityFrame)" : nil
        }
    }

    static func headings(in object: NSObject) -> [String] {
        all(in: object).filter { $0.accessibilityTraits.contains(.header) }.compactMap(\.accessibilityLabel)
    }
}
