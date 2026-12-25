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

    /// One way to understand the phrase.
    struct Reading: Hashable, Sendable {
        let title: String
        var command: Command?
        var selection: SashimiPlaybackSelection?

        var plays: Bool { command == .play || selection != nil }
        var opens: Bool { command == .open && selection == nil }
    }

    /// The reading with every word cut that can be.
    var reading: Reading
    /// The readings that keep more of the phrase as the title, longest first.
    /// Any of them can be right: titles hold commands (“Abre los ojos”), small
    /// words (“Auf und ab”) and “please” (“Bitte nicht stören”) as well.
    var longerReadings: [Reading] = []
    var isSeasonShorthand = false
    var isLatestAdditions = false

    /// Whether the language's words say what to do.
    var isRead: Bool { reading.command != nil || reading.selection != nil || isLatestAdditions }
    /// Whether any word was cut that may have been part of the title.
    var isCut: Bool { isRead || !longerReadings.isEmpty }
}

/// One language's words, ready to read phrases with.
struct SashimiPhraseLanguage: Sendable {
    /// The language the app runs in; nil in English, and in a language the
    /// app isn't translated to. Tests set it for the duration of one call.
    @TaskLocal static var current = SashimiPhraseLanguage(code: Bundle.main.preferredLocalizations.first ?? "en")

    /// A phrase template, matched in every way its optional words can be cut
    /// from the title or left in it. The first form cuts them all.
    private struct Template {
        let forms: [SashimiPhrasePattern]

        init(_ source: String, number: String) {
            let sides = SashimiPhraseLanguage.expression(source)
                .replacingOccurrences(of: "#", with: number)
                .components(separatedBy: "*")
            guard sides.count == 2 else {
                forms = [SashimiPhrasePattern("^" + sides[0] + "$")]
                return
            }
            // Each optional group before the title, once greedy and once not.
            let parts = sides[0].components(separatedBy: ")?")
            let starts = parts.dropFirst().reduce([parts[0]]) { starts, part in
                starts.map { $0 + ")?" + part } + starts.map { $0 + ")??" + part }
            }
            // A short title leaves what may follow it out, a long one doesn't.
            forms = ["(?<title>.+?)", "(?<title>.+)"].flatMap { title in
                starts.map { SashimiPhrasePattern("^" + $0 + title + sides[1] + "$") }
            }
        }
    }

    private let app: [SashimiPhrasePattern]
    private let polite: [SashimiPhrasePattern]
    private let resume: [Template]
    private let commands: [(command: SashimiSpokenPhrase.Command, templates: [Template])]
    private let season: [Template]
    private let upNext: [Template]
    private let newest: [Template]
    private let latestAdditions: [Template]
    private let shorthand: [Template]
    private let articles: Set<String>
    private let numbers: [String: Int]

    init?(code: String) {
        guard let words = SashimiPhraseWords.byLanguage[code] else { return nil }
        let numberWords = words.numbers.joined().sorted { $0.count > $1.count }.joined(separator: "|")
        let number = #"(?<number>\d{1,3}|"# + numberWords + ")"
        func templates(_ sources: [String]) -> [Template] {
            sources.map { Template($0, number: number) }
        }
        app = words.app.map { SashimiPhrasePattern(Self.expression($0)) }
        polite = words.polite.map { SashimiPhrasePattern(Self.expression($0)) }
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
        let term = Self.trimmed(rawTerm.precomposedStringWithCanonicalMapping)
        let whole = cut(app, from: term)
        // “…, please” can stand outside the app's name or inside it.
        let spoken = cut(polite, from: cut(app, from: cut(polite, from: term)))

        var phrase = SashimiSpokenPhrase(reading: shortest(in: spoken))
        if latestAdditions.contains(where: { $0.forms[0].matches(phrase.reading.title) }) {
            phrase.isLatestAdditions = true
            phrase.reading.selection = nil
            return phrase
        }
        if allowSeasonShorthand, phrase.reading.selection == nil,
           let (number, title) = numbered(in: phrase.reading.title, shorthand).first {
            phrase.reading = .init(title: title, command: phrase.reading.command, selection: .season(number: number))
            phrase.isSeasonShorthand = true
        }
        phrase.longerReadings = longer(than: phrase.reading, in: [whole, spoken])
        return phrase
    }

    private func cut(_ patterns: [SashimiPhrasePattern], from value: String) -> String {
        patterns.reduce(value) { Self.trimmed($1.removing(from: $0)) }
    }

    /// The first reading that fits, resume before the other verbs: 「続きを再生」
    /// has “play” in it.
    private func shortest(in spoken: String) -> SashimiSpokenPhrase.Reading {
        let commanded = commanded(in: spoken).first ?? .init(title: spoken)
        // After resume too: “resume season 2 of Ghosts” is about the season.
        return directed(in: commanded).first ?? commanded
    }

    private func longer(than shortest: SashimiSpokenPhrase.Reading, in phrases: [String]) -> [SashimiSpokenPhrase.Reading] {
        var readings: [SashimiSpokenPhrase.Reading] = []
        for phrase in phrases {
            let titled = [.init(title: phrase)] + commanded(in: phrase)
            readings += titled + titled.flatMap(directed)
        }
        var seen: Set<SashimiSpokenPhrase.Reading> = []
        return readings
            .filter { $0.title.count > shortest.title.count && seen.insert($0).inserted }
            // Stable: of two readings with one title, the first found stays first.
            .enumerated()
            .sorted { ($1.element.title.count, $0.offset) < ($0.element.title.count, $1.offset) }
            .map(\.element)
    }

    /// Every way to cut a verb from `phrase`, the shortest title of each first.
    private func commanded(in phrase: String) -> [SashimiSpokenPhrase.Reading] {
        titles(in: phrase, resume).map { .init(title: $0, selection: .resume) }
            + commands.flatMap { command, templates in
                titles(in: phrase, templates).map { .init(title: $0, command: command) }
            }
    }

    /// Every season, next or newest episode asked for in what `reading` left.
    private func directed(in reading: SashimiSpokenPhrase.Reading) -> [SashimiSpokenPhrase.Reading] {
        let seasons = numbered(in: reading.title, season).map { ($1, SashimiPlaybackSelection.season(number: $0)) }
        let episodes = titles(in: reading.title, upNext).map { ($0, SashimiPlaybackSelection.upNext) }
            + titles(in: reading.title, newest).map { ($0, SashimiPlaybackSelection.newestEpisode) }
        return (seasons + episodes).map { .init(title: $0, command: reading.command, selection: $1) }
    }

    private func titles(in value: String, _ templates: [Template]) -> [String] {
        templates.flatMap(\.forms).compactMap { title(in: value, $0) }
    }

    private func title(in value: String, _ pattern: SashimiPhrasePattern) -> String? {
        pattern.capture(named: "title", in: value).map(Self.trimmed).flatMap { isTitle($0) ? $0 : nil }
    }

    private func numbered(in value: String, _ templates: [Template]) -> [(number: Int, title: String)] {
        templates.flatMap(\.forms).compactMap { pattern in
            guard let title = title(in: value, pattern),
                  let number = pattern.capture(named: "number", in: value).flatMap(number(from:)) else { return nil }
            return (number, title)
        }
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
