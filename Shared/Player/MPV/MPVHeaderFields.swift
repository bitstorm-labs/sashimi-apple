import Foundation

/// mpv's `http-header-fields` for one load, keyed by header name (case
/// insensitive): a header set again replaces its value instead of being
/// sent twice. Pure Swift so it is unit-testable.
struct MPVHeaderFields: Equatable {
    private(set) var lines: [String] = []

    /// Adds or replaces each `"Name: value"` line. Returns whether anything
    /// changed, so the caller rewrites mpv's list only then.
    @discardableResult
    mutating func merge(_ newLines: [String]) -> Bool {
        var changed = false
        for line in newLines where !lines.contains(line) {
            let name = Self.name(of: line)
            if let index = lines.firstIndex(where: { Self.name(of: $0) == name }) {
                lines[index] = line
            } else {
                lines.append(line)
            }
            changed = true
        }
        return changed
    }

    private static func name(of line: String) -> String {
        String(line.prefix { $0 != ":" }).trimmingCharacters(in: .whitespaces).lowercased()
    }
}
