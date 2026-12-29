import Foundation

extension ServerDiscovery {
    /// On one line, of a length a list has room for, and read in the order it
    /// is written. Accents don't pile up over the lines above, and what shows
    /// nothing counts for nothing.
    nonisolated static func plainName(_ name: String) -> String {
        let scalars = Array(name.unicodeScalars)
        var plain = String.UnicodeScalarView()
        var marks = 0
        for (index, scalar) in scalars.enumerated() {
            marks = scalar.isMark ? marks + 1 : 0
            if scalar.isHidden, !joinsEmoji(at: index, in: scalars) {
                plain.append(" ")
            } else if !scalar.isMark || (marks <= maxMarks && plain.last.map { $0 != " " } ?? false) {
                plain.append(scalar)
            }
        }
        let words = String(plain).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        // Whole letters and emoji, though one can be put together from many.
        var short = ""
        for letter in words.prefix(60) {
            guard short.unicodeScalars.count + letter.unicodeScalars.count <= 120 else { break }
            short.append(letter)
        }
        return short.trimmingCharacters(in: .whitespaces)
    }

    /// No writing puts more on one letter.
    nonisolated private static let maxMarks = 3

    /// The joiner that makes one family of several people.
    nonisolated private static func joinsEmoji(at index: Int, in scalars: [Unicode.Scalar]) -> Bool {
        guard scalars[index] == "\u{200D}", index > 0, index + 1 < scalars.count else { return false }
        let before = scalars[index - 1]
        return (before.isSymbol || before.properties.isEmojiModifier || before == "\u{FE0F}") && scalars[index + 1].isSymbol
    }
}

private extension Unicode.Scalar {
    var isMark: Bool { [.nonspacingMark, .enclosingMark].contains(properties.generalCategory) && !isHidden }
    var isSymbol: Bool { properties.generalCategory == .otherSymbol }

    /// Also the letters and marks there is nothing to see of.
    var isHidden: Bool {
        switch properties.generalCategory {
        case .control, .format, .lineSeparator, .paragraphSeparator, .surrogate, .unassigned: true
        default: [0x034F, 0x115F, 0x1160, 0x17B4, 0x17B5, 0x2800, 0x3164, 0xFFA0].contains(value)
        }
    }
}
