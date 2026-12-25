import Foundation

/// A case-insensitive Siri phrase pattern, compiled once (#997). Phrase
/// parsing runs on every Siri request and every Shortcuts entity lookup; the
/// patterns used to be recompiled on each call.
struct SashimiPhrasePattern: Sendable {
    private let expression: NSRegularExpression

    init(_ pattern: String) {
        do {
            expression = try NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
        } catch {
            // Every pattern is a literal in this module; the phrase tests
            // compile each one on their first run.
            preconditionFailure("Invalid Siri phrase pattern: \(pattern)")
        }
    }

    func matches(_ value: String) -> Bool {
        firstMatch(in: value) != nil
    }

    /// The text of capture group `group` in the first match, if any.
    func capture(_ group: Int, in value: String) -> String? {
        guard let match = firstMatch(in: value),
              let range = Range(match.range(at: group), in: value) else {
            return nil
        }
        return String(value[range])
    }

    /// The text of the named capture group in the first match, if the pattern
    /// has that group and it took part.
    func capture(named name: String, in value: String) -> String? {
        guard expression.pattern.contains("(?<\(name)>"),
              let match = firstMatch(in: value),
              let range = Range(match.range(withName: name), in: value) else {
            return nil
        }
        return String(value[range])
    }

    /// `value` with every match removed.
    func removing(from value: String) -> String {
        expression.stringByReplacingMatches(
            in: value,
            options: [],
            range: NSRange(value.startIndex..., in: value),
            withTemplate: ""
        )
    }

    private func firstMatch(in value: String) -> NSTextCheckingResult? {
        expression.firstMatch(in: value, options: [], range: NSRange(value.startIndex..., in: value))
    }

    /// Runs of whitespace become one space; leading and trailing whitespace go.
    static func collapseWhitespace(_ value: String) -> String {
        value.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }
}
