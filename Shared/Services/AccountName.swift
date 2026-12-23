import Foundation

/// An account's name as the app shows it. Every text that names an account
/// goes through here; sign-in forms keep what the person typed.
enum AccountName {
    /// The name, trimmed. Of an email address only the part before the @:
    /// a TV is read by the whole room.
    static func shown(_ name: String) -> String {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let at = name.firstIndex(of: "@"), at != name.startIndex, name.index(after: at) != name.endIndex,
              !name.contains(where: \.isWhitespace) else { return name }
        return String(name[..<at])
    }

    /// The first that says something; empty when none does.
    static func first(of candidates: String?...) -> String {
        candidates.lazy.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty } ?? ""
    }
}
