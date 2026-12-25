import Foundation

/// The words one language uses around a title, as data (#1029). English keeps
/// its own patterns in `SashimiPlaybackRequest` and `SashimiMediaSearchQuery`.
///
/// The entries are phrase templates: `*` stands for the title, `#` for a
/// number, a space for any run of spaces, and `(a|b)` and `?` mean what they
/// mean in a regular expression. A template describes the whole phrase, so a
/// word in the middle of a title is never read as a command.
struct SashimiPhraseWords: Sendable {
    /// The app's name with the words around it, cut wherever it matches. Plain
    /// expressions, anchored by themselves: some languages put it mid-phrase.
    let app: [String]
    /// “Please” and the like, also plain expressions.
    var polite: [String] = []
    let resume: [String]
    let play: [String]
    let open: [String]
    let search: [String]
    /// Read in what the command leaves, or in the whole phrase without one.
    let season: [String]
    let upNext: [String]
    let newest: [String]
    /// The whole phrase, no title in it.
    let latestAdditions: [String]
    /// One of these left alone where a title should be means the words cut
    /// were the title (“El siguiente episodio”).
    var articles: [String] = []
    /// The words for 1, 2, 3 and so on, without those that are also “a”:
    /// “Une saison en enfer” isn't season 1 of anything.
    let numbers: [[String]]
}

/// What a phrase says, read with one language's words.
struct SashimiSpokenPhrase: Equatable, Sendable {
    enum Command: Equatable, Sendable {
        case play, open, search
    }

    /// The phrase without the app's name and politeness: what to look for if
    /// the words cut from it turn out to be part of a title.
    let spoken: String
    var title: String
    /// The title if only the command is cut and “season 2 of”, “next episode
    /// of” or “the rest of” stays: that may be its name too. Nil when equal.
    var widerTitle: String?
    var command: Command?
    var selection: SashimiPlaybackSelection?
    var isSeasonShorthand = false
    var isLatestAdditions = false

    /// Whether any of this language's words were found.
    var isRead: Bool { command != nil || selection != nil || isLatestAdditions }
}

/// One language's words, ready to read phrases with.
struct SashimiPhraseLanguage: Sendable {
    /// The language the app runs in; nil in English, and in a language the
    /// app isn't translated to. Tests set it for the duration of one call.
    @TaskLocal static var current = SashimiPhraseLanguage(code: Bundle.main.preferredLocalizations.first ?? "en")

    private let app: [SashimiPhrasePattern]
    private let resume: [SashimiPhrasePattern]
    private let commands: [(command: SashimiSpokenPhrase.Command, patterns: [SashimiPhrasePattern])]
    private let season: [SashimiPhrasePattern]
    private let upNext: [SashimiPhrasePattern]
    private let newest: [SashimiPhrasePattern]
    private let latestAdditions: [SashimiPhrasePattern]
    private let shorthand: [SashimiPhrasePattern]
    private let articles: Set<String>
    private let numbers: [String: Int]

    init?(code: String) {
        guard let words = SashimiPhraseWords.byLanguage[code] else { return nil }
        let numberWords = words.numbers.joined().sorted { $0.count > $1.count }.joined(separator: "|")
        func plain(_ sources: [String]) -> [SashimiPhrasePattern] {
            sources.map { SashimiPhrasePattern(Self.expression($0)) }
        }
        func templates(_ sources: [String]) -> [SashimiPhrasePattern] {
            sources.map { source in
                SashimiPhrasePattern("^" + Self.expression(source)
                    .replacingOccurrences(of: "*", with: "(?<title>.+?)")
                    .replacingOccurrences(of: "#", with: #"(?<number>\d{1,3}|"# + numberWords + ")") + "$")
            }
        }
        // “…, please” can stand outside the app's name or inside it.
        app = plain(words.polite + words.app + words.polite)
        resume = templates(words.resume)
        commands = [(.play, templates(words.play)), (.open, templates(words.open)), (.search, templates(words.search))]
        season = templates(words.season)
        upNext = templates(words.upNext)
        newest = templates(words.newest)
        latestAdditions = templates(words.latestAdditions)
        shorthand = templates(["* #"])
        articles = Set(words.articles)
        numbers = Dictionary(
            words.numbers.enumerated().flatMap { index, names in names.map { ($0, index + 1) } },
            uniquingKeysWith: { first, _ in first }
        )
    }

    /// A template's spaces and groups as a regular expression.
    private static func expression(_ source: String) -> String {
        source
            .replacingOccurrences(of: #"\((?!\?)"#, with: "(?:", options: .regularExpression)
            .replacingOccurrences(of: " ", with: #"(?:\s+)"#)
    }

    func read(_ rawTerm: String, allowSeasonShorthand: Bool = false) -> SashimiSpokenPhrase {
        var spoken = Self.trimmed(rawTerm.precomposedStringWithCanonicalMapping)
        for pattern in app {
            spoken = Self.trimmed(pattern.removing(from: spoken))
        }
        var phrase = SashimiSpokenPhrase(spoken: spoken, title: spoken)

        if let title = title(in: spoken, resume) {
            phrase.title = title
            phrase.selection = .resume
        } else {
            if let (command, title) = command(in: spoken) {
                phrase.title = title
                phrase.command = command
            }
            if latestAdditions.contains(where: { $0.matches(phrase.title) }) {
                phrase.isLatestAdditions = true
                return phrase
            }
        }

        // After resume too: “resume season 2 of Ghosts” is about the season.
        if let directive = directive(in: phrase.title) {
            phrase.selection = directive.selection
            phrase.title = directive.title
        } else if allowSeasonShorthand, phrase.selection == nil,
                  let (number, title) = numbered(in: phrase.title, shorthand) {
            phrase.selection = .season(number: number)
            phrase.title = title
            phrase.isSeasonShorthand = true
        }
        if phrase.selection != nil, let (command, title) = command(in: spoken), title != phrase.title {
            phrase.command = command
            phrase.widerTitle = title
        }
        return phrase
    }

    private func command(in spoken: String) -> (command: SashimiSpokenPhrase.Command, title: String)? {
        for (command, patterns) in commands {
            if let title = title(in: spoken, patterns) { return (command, title) }
        }
        return nil
    }

    private func directive(in core: String) -> (selection: SashimiPlaybackSelection, title: String)? {
        if let (number, title) = numbered(in: core, season) { return (.season(number: number), title) }
        if let title = title(in: core, upNext) { return (.upNext, title) }
        if let title = title(in: core, newest) { return (.newestEpisode, title) }
        return nil
    }

    private func title(in value: String, _ patterns: [SashimiPhrasePattern]) -> String? {
        for pattern in patterns {
            guard let title = pattern.capture(named: "title", in: value).map(Self.trimmed),
                  isTitle(title) else { continue }
            return title
        }
        return nil
    }

    private func numbered(in value: String, _ patterns: [SashimiPhrasePattern]) -> (number: Int, title: String)? {
        for pattern in patterns {
            guard let title = title(in: value, [pattern]),
                  let number = pattern.capture(named: "number", in: value).flatMap(number(from:)) else { continue }
            return (number, title)
        }
        return nil
    }

    private func isTitle(_ value: String) -> Bool {
        !value.isEmpty && !articles.contains(value.lowercased())
    }

    /// Full-width digits (２) count as digits.
    private func number(from spoken: String) -> Int? {
        if let number = numbers[spoken.lowercased()] { return number }
        return spoken.reduce(0) { total, digit in
            guard let total, let value = digit.wholeNumberValue else { return nil }
            return total * 10 + value
        }
    }

    private static func trimmed(_ value: String) -> String {
        SashimiPhrasePattern.collapseWhitespace(value)
            .trimmingCharacters(in: CharacterSet(charactersIn: " .,!?:;¿¡…、。！？「」『』\"“”«»"))
    }
}
