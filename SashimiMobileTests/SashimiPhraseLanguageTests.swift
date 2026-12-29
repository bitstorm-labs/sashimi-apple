import AppIntents
import Foundation
import XCTest
@testable import SashimiMobile

/// #1029: Siri phrases in the app's other languages. The phrases are machine
/// written; these tests say what the app does with them, not that people talk
/// this way.
@MainActor
@available(iOS 27.0, *)
final class SashimiPhraseLanguageTests: XCTestCase {
    private struct Case {
        let phrase: String
        let title: String
        let selection: SashimiPlaybackSelection
        let plays: Bool

        init(_ phrase: String, _ title: String, _ selection: SashimiPlaybackSelection = .automatic, plays: Bool = true) {
            self.phrase = phrase
            self.title = title
            self.selection = selection
            self.plays = plays
        }
    }

    override func setUp() {
        super.setUp()
        IntentAuditStub.reset()
        JellyfinClient.testURLProtocolClasses = [IntentAuditStub.self]
    }

    override func tearDown() async throws {
        JellyfinClient.testURLProtocolClasses = []
        IntentAuditStub.reset()
        await MainActor.run { SashimiIntentCoordinator.shared.discardPendingRoute() }
        try await super.tearDown()
    }

    private func check(_ code: String, _ cases: [Case], line: UInt = #line) throws {
        let language = try XCTUnwrap(SashimiPhraseLanguage(code: code))
        SashimiPhraseLanguage.$current.withValue(language) {
            for expected in cases {
                let request = SashimiPlaybackRequest(rawTerm: expected.phrase)
                XCTAssertEqual(request.title, expected.title, expected.phrase, line: line)
                XCTAssertEqual(request.selection, expected.selection, expected.phrase, line: line)
                XCTAssertEqual(request.hasExplicitPlaybackDirective, expected.plays, expected.phrase, line: line)
                XCTAssertEqual(
                    SashimiMediaSearchQuery.normalizedTerm(expected.phrase), expected.title, expected.phrase, line: line
                )
            }
        }
    }

    // MARK: phrases

    func testSpanish() throws {
        try check("es", [
            Case("Reproduce Ghosts en Sashimi", "Ghosts"),
            Case("En Sashimi, pon Ghosts por favor", "Ghosts"),
            Case("Reanuda Ghosts en Sashimi", "Ghosts", .resume),
            Case("Sigue viendo Ghosts", "Ghosts", .resume),
            Case("Reproduce el siguiente episodio de Ghosts en Sashimi", "Ghosts", .upNext),
            Case("Reproduce el último episodio de Ghosts", "Ghosts", .newestEpisode),
            Case("Ghosts episodio más reciente", "Ghosts", .newestEpisode),
            Case("Abre la temporada 2 de Ghosts en Sashimi", "Ghosts", .season(number: 2)),
            Case("La segunda temporada de Ghosts", "Ghosts", .season(number: 2)),
            Case("Ghosts temporada dos", "Ghosts", .season(number: 2)),
            Case("Busca Ghosts en Sashimi", "Ghosts", plays: false),
            Case("¿Está Ghosts en Sashimi?", "Ghosts", plays: false),
            Case("Ghosts en Sashimi", "Ghosts", plays: false)
        ])
    }

    func testGerman() throws {
        try check("de", [
            Case("Spiele Ghosts in Sashimi ab", "Ghosts"),
            Case("Ghosts in Sashimi abspielen", "Ghosts"),
            Case("Setze Ghosts in Sashimi fort", "Ghosts", .resume),
            Case("Schau Ghosts in Sashimi weiter", "Ghosts", .resume),
            Case("Spiele die nächste Folge von Ghosts in Sashimi ab", "Ghosts", .upNext),
            Case("Spiele die neueste Folge von Ghosts ab", "Ghosts", .newestEpisode),
            Case("Geh zur zweiten Staffel von Ghosts", "Ghosts", .season(number: 2)),
            Case("Ghosts Staffel 2", "Ghosts", .season(number: 2)),
            Case("Suche nach Ghosts in Sashimi", "Ghosts", plays: false),
            Case("Wo kann ich Ghosts in Sashimi sehen?", "Ghosts", plays: false)
        ])
    }

    func testFrench() throws {
        try check("fr", [
            Case("Lire Ghosts dans Sashimi", "Ghosts"),
            Case("Reprends Ghosts dans Sashimi, s’il te plaît", "Ghosts", .resume),
            Case("Continuer à regarder Ghosts", "Ghosts", .resume),
            Case("Lire l’épisode suivant de Ghosts dans Sashimi", "Ghosts", .upNext),
            Case("Lire l'épisode suivant d'Archer", "Archer", .upNext),
            Case("Lire le dernier épisode de Ghosts", "Ghosts", .newestEpisode),
            Case("Ouvre la 2e saison de Ghosts", "Ghosts", .season(number: 2)),
            Case("Ghosts saison deux", "Ghosts", .season(number: 2)),
            Case("Cherche Ghosts dans Sashimi", "Ghosts", plays: false)
        ])
    }

    func testPortuguese() throws {
        try check("pt-BR", [
            Case("Reproduzir Ghosts no Sashimi", "Ghosts"),
            Case("Assistir Ghosts no app Sashimi", "Ghosts"),
            Case("Retomar Ghosts no Sashimi", "Ghosts", .resume),
            Case("Continue assistindo Ghosts", "Ghosts", .resume),
            Case("Reproduzir o próximo episódio de Ghosts no Sashimi", "Ghosts", .upNext),
            Case("Reproduzir o episódio mais recente de Ghosts", "Ghosts", .newestEpisode),
            Case("Abra a segunda temporada de Ghosts", "Ghosts", .season(number: 2)),
            Case("Ghosts temporada três", "Ghosts", .season(number: 3)),
            Case("Buscar por Ghosts no Sashimi", "Ghosts", plays: false)
        ])
    }

    func testJapanese() throws {
        try check("ja", [
            Case("SashimiでGhostsを再生して", "Ghosts"),
            Case("GhostsをSashimiで再生して", "Ghosts"),
            Case("Ghostsの続きをSashimiで見たい", "Ghosts", .resume),
            Case("SashimiでGhostsを再開して", "Ghosts", .resume),
            Case("SashimiでGhostsの次のエピソードを再生して", "Ghosts", .upNext),
            Case("Ghostsの最新話を再生してください", "Ghosts", .newestEpisode),
            Case("Ghostsのシーズン2を開いて", "Ghosts", .season(number: 2)),
            Case("Ghosts シーズン２", "Ghosts", .season(number: 2)),
            Case("進撃の巨人の第三期を開いて", "進撃の巨人", .season(number: 3)),
            Case("SashimiでGhostsを検索", "Ghosts", plays: false)
        ])
    }

    /// The words an App Shortcut phrase uses in a language are understood in
    /// the free-form term too. Open and Latest phrases have their own test.
    func testEveryPlaybackShortcutPhraseIsUnderstood() throws {
        let phrases: [String: [Case]] = [
            "es": [Case("Ver X en Sashimi", "X"), Case("Reproduce el episodio más reciente de X en Sashimi", "X", .newestEpisode)],
            "de": [Case("Schau X in Sashimi", "X"), Case("Spiele die letzte Folge von X in Sashimi ab", "X", .newestEpisode)],
            "fr": [Case("Regarder X dans Sashimi", "X"),
                   Case("Lire l’épisode le plus récent de X dans Sashimi", "X", .newestEpisode),
                   Case("Reprendre X dans Sashimi", "X", .resume)],
            "pt-BR": [Case("Continuar assistindo X no Sashimi", "X", .resume),
                      Case("Reproduzir o último episódio de X no Sashimi", "X", .newestEpisode)],
            "ja": [Case("SashimiでXを見る", "X"), Case("SashimiでXの続きを見る", "X", .resume),
                   Case("SashimiでXの最新エピソードを再生して", "X", .newestEpisode)]
        ]
        for (code, cases) in phrases { try check(code, cases) }
    }

    func testOpenAndLatestAdditionsRequests() throws {
        let phrases = [
            "es": ("Abre Ghosts en Sashimi", "Muestra lo último en Sashimi", "¿Qué hay de nuevo en Sashimi?"),
            "de": ("Zeige Ghosts in Sashimi", "Zeige die neuesten Titel in Sashimi", "Was ist neu in Sashimi?"),
            "fr": ("Aller à Ghosts dans Sashimi", "Afficher les nouveautés dans Sashimi", "Quoi de neuf dans Sashimi ?"),
            "pt-BR": ("Ir para Ghosts no Sashimi", "Mostrar as novidades no Sashimi", "O que há de novo no Sashimi?"),
            "ja": ("SashimiでGhostsを開いて", "Sashimiの新着を表示して", "Sashimiの新着は？")
        ]
        for (code, (open, latest, new)) in phrases {
            let language = try XCTUnwrap(SashimiPhraseLanguage(code: code))
            SashimiPhraseLanguage.$current.withValue(language) {
                XCTAssertTrue(SashimiMediaSearchQuery.isExplicitOpenRequest(open), open)
                XCTAssertFalse(SashimiMediaSearchQuery.isLatestAdditionsRequest(open), open)
                for phrase in [latest, new] {
                    XCTAssertTrue(SashimiMediaSearchQuery.isLatestAdditionsRequest(phrase), phrase)
                    XCTAssertFalse(SashimiMediaSearchQuery.isExplicitOpenRequest(phrase), phrase)
                }
            }
        }
    }

    // MARK: titles

    /// Command words, “season”, “episode” and numbers inside a title stay.
    func testTitlesKeepTheirWords() throws {
        try check("es", [
            Case("Reproduce El siguiente episodio", "El siguiente episodio"),
            Case("Reproduce Apollo 13", "Apollo 13"),
            Case("Reproduce Play Misty for Me", "Play Misty for Me"),
            Case("temporada 2 de 24", "24", .season(number: 2)),
            Case("Una temporada de lluvia", "Una temporada de lluvia", plays: false),
            Case("Última temporada", "Última temporada", plays: false)
        ])
        try check("de", [
            Case("Spiel Die Hard", "Die Hard"),
            Case("Spiele Die letzte Folge", "Die letzte Folge"),
            Case("Schau 1899 an", "1899"),
            Case("Das Boot", "Das Boot", plays: false)
        ])
        try check("fr", [
            Case("Une saison en enfer", "Une saison en enfer", plays: false),
            Case("Joue-la comme Beckham", "Joue-la comme Beckham", plays: false),
            Case("Lire Le Dernier Épisode", "Le Dernier Épisode")
        ])
        try check("pt-BR", [
            Case("Procurando Nemo", "Procurando Nemo", plays: false),
            Case("Uma temporada no inferno", "Uma temporada no inferno", plays: false),
            Case("Assistir Os 12 Macacos", "Os 12 Macacos")
        ])
        try check("ja", [
            Case("思春期", "思春期", plays: false),
            Case("君の名は", "君の名は", plays: false),
            Case("七人の侍を再生して", "七人の侍")
        ])
    }

    /// English is tried after the app's language: Siri and titles use it too.
    func testEnglishStillWorksInAnotherLanguage() throws {
        try check("es", [
            Case("Resume Ghosts in Sashimi", "Ghosts", .resume),
            Case("Play Ghosts en Sashimi", "Ghosts")
        ])
        let spanish = try XCTUnwrap(SashimiPhraseLanguage(code: "es"))
        let request = SashimiPlaybackRequest(rawTerm: "Play the next episode of Ghosts", language: spanish)
        XCTAssertEqual(request.title, "Ghosts")
        XCTAssertEqual(request.selection, .upNext)
    }

    /// No other language is read while the app is in English.
    func testEnglishReadsOnlyEnglish() {
        XCTAssertNil(SashimiPhraseLanguage(code: "en"))
        XCTAssertNil(SashimiPhraseLanguage.current, "the tests run in English")
        for phrase in ["Abre los ojos", "Spiel mir das Lied vom Tod", "Ghosts temporada 2", "Ghostsを再生して"] {
            let request = SashimiPlaybackRequest(rawTerm: phrase)
            XCTAssertEqual(request.title, phrase)
            XCTAssertEqual(request.selection, .automatic)
            XCTAssertFalse(request.hasExplicitPlaybackDirective)
            XCTAssertNil(request.localPhrase)
        }
    }

    // MARK: against a server

    private let home = ServerConfig(
        id: "home", name: "home", url: URL(string: "http://home.intents.stub") ?? URL(fileURLWithPath: "/"),
        username: "tester", userId: "u-home"
    )

    private var session: SashimiIntentSessionState {
        SashimiIntentSessionState(
            isAuthenticated: true, isConnected: true, servers: [home], tokens: ["home": "token"],
            activeServerID: "home", defaultServerID: "home"
        )
    }

    /// The stub answers every search with these titles, as a fuzzy server might.
    private func library(_ items: KeyValuePairs<String, String>, type: String = "Movie") {
        let entries = items.map { #"{"Id":"\#($0.key)","Name":"\#($0.value)","Type":"\#(type)"}"# }
        IntentAuditStub.routes["home.intents.stub /Users/u-home/Items"] =
            #"{"Items":[\#(entries.joined(separator: ","))],"TotalRecordCount":\#(entries.count)}"#
    }

    private func with<T: Sendable>(_ code: String, _ body: () async throws -> T) async throws -> T {
        let language = try XCTUnwrap(SashimiPhraseLanguage(code: code))
        return try await SashimiPhraseLanguage.$current.withValue(language) {
            try await SashimiIntentSession.$override.withValue(session) { try await body() }
        }
    }

    /// What the title search action answers, and what it started playing.
    private func find(_ term: String, in code: String) async throws -> (found: [String], played: String?) {
        var intent = SashimiTitleSearchIntent()
        intent.searchTerm = term
        let found = try await with(code) { try await intent.perform().value?.map(\.itemID) ?? [] }
        return (found, await played())
    }

    /// What the play action starts; nil when it finds nothing to play.
    private func play(_ term: String, in code: String) async throws -> String? {
        await MainActor.run { SashimiIntentCoordinator.shared.discardPendingRoute() }
        var intent = SashimiPlayVideoIntent()
        intent.term = term
        do {
            _ = try await with(code) { try await intent.perform() }
        } catch SashimiSiriIntentError.playbackNotFound {
            return nil
        }
        return await played()
    }

    private func played() async -> String? {
        await MainActor.run {
            guard case .play(let request) = SashimiIntentCoordinator.shared.route else { return nil }
            return request.entity.itemID
        }
    }

    /// XCTest loses some failed assertions of async tests like these (seen on
    /// CI), so each test collects its wrong answers and throws them at the end.
    private struct WrongAnswers: LocalizedError, CustomStringConvertible {
        let description: String
        var errorDescription: String? { description }
    }

    private func finish(_ wrong: [String]) throws {
        if !wrong.isEmpty { throw WrongAnswers(description: "\(wrong.count) wrong: " + wrong.joined(separator: " | ")) }
    }

    private func mismatch<T: Equatable>(_ what: String, _ expected: T, _ answer: () async throws -> T) async -> [String] {
        do {
            let actual = try await answer()
            return actual == expected ? [] : ["\(what) -> \(actual), not \(expected)"]
        } catch {
            return ["\(what) -> error \(error)"]
        }
    }

    func testALocalPhrasePlaysItsTitle() async throws {
        library(["dune": "Dune"])
        var wrong: [String] = []
        for (code, term) in [
            ("es", "Reproduce Dune en Sashimi"), ("de", "Spiele Dune in Sashimi ab"), ("fr", "Lire Dune dans Sashimi"),
            ("pt-BR", "Reproduzir Dune no Sashimi"), ("ja", "SashimiでDuneを再生して")
        ] {
            wrong += await mismatch(term, "dune") { try await play(term, in: code) }
        }
        try finish(wrong)
    }

    /// The title starts with “play”, and what is left is a title as well: the
    /// phrase is shown as found, and the other title is not played.
    func testATitleThatStartsWithACommandIsNotCut() async throws {
        library(["west": "Spiel mir das Lied vom Tod", "song": "Mir das Lied vom Tod"])
        let phrase = "Spiel mir das Lied vom Tod"
        var wrong = await mismatch("found, not played", [true, true]) {
            let answer = try await find(phrase, in: "de")
            return [answer.found.contains("west"), answer.played == nil]
        }
        wrong += await mismatch("the play action plays the whole title", "west") { try await play(phrase, in: "de") }
        try finish(wrong)
    }

    /// 「夢の続き」 is a title; “the rest of 夢” would resume another one.
    func testATitleThatEndsLikeADirectiveIsNotCut() async throws {
        library(["sequel": "夢の続き", "dream": "夢"])
        IntentAuditStub.routes["home.intents.stub /Users/u-home/Items/Resume"] =
            #"{"Items":[{"Id":"dream","Name":"夢","Type":"Movie"}],"TotalRecordCount":1}"#
        try finish(await mismatch("夢の続きを再生して", "sequel") { try await play("夢の続きを再生して", in: "ja") })
    }

    /// “Please”, a verb's ending, “of” and words like “the last episode” can
    /// all belong to the title. Each title is said alone and after a verb, with
    /// what a cut would leave in the library too: the whole title plays.
    func testAWholeTitlePlaysWhateverWordsItHolds() async throws {
        let cases: [(code: String, terms: [String], title: String, cutTitle: String)] = [
            ("es", ["Quiéreme por favor", "Reproduce Quiéreme por favor", "Ver Quiéreme por favor en Sashimi"],
             "Quiéreme por favor", "Quiéreme"),
            ("de", ["Bitte nicht stören", "Spiele Bitte nicht stören", "Spiele bitte Bitte nicht stören ab", "Zeig mir Bitte nicht stören"],
             "Bitte nicht stören", "Nicht stören"),
            ("de", ["Auf und ab", "Spiele Auf und ab", "Spiele bitte Auf und ab", "Spiele Auf und ab in Sashimi ab"], "Auf und ab", "Auf und"),
            ("de", ["Ruf mich an", "Schau Ruf mich an"], "Ruf mich an", "Ruf mich"),
            ("fr", ["Reste, s’il te plaît", "Lire Reste, s’il te plaît"], "Reste, s’il te plaît", "Reste"),
            ("pt-BR", ["Fica por favor", "Reproduzir Fica por favor"], "Fica por favor", "Fica"),
            ("ja", ["結婚してください", "結婚してくださいを再生して"], "結婚してください", "結婚して")
        ]
        var wrong: [String] = []
        for (code, terms, title, cutTitle) in cases {
            library(["whole": title, "cut": cutTitle])
            for term in terms {
                wrong += await mismatch(term, "whole") { try await play(term, in: code) }
            }
        }
        try finish(wrong)
    }

    /// A resume verb before a title that reads like a directive.
    func testResumeKeepsATitleThatReadsLikeADirective() async throws {
        library(["film": "El último episodio de Ana", "other": "Ana"])
        IntentAuditStub.routes["home.intents.stub /Users/u-home/Items/Resume"] =
            #"{"Items":[{"Id":"film","Name":"El último episodio de Ana","Type":"Movie"}],"TotalRecordCount":1}"#
        let phrase = "Reanuda El último episodio de Ana"
        try finish(await mismatch(phrase, "film") { try await play(phrase, in: "es") })
    }

    /// Without “of”, the word after the season or episode is the title's own.
    func testARequestWithoutOfKeepsTheTitlesFirstWord() async throws {
        let cases: [(code: String, term: String, title: String, selection: SashimiPlaybackSelection)] = [
            ("de", "Öffne Staffel 2 Der Bergdoktor", "Der Bergdoktor", .season(number: 2)),
            ("fr", "Ouvre saison 2 Des racines et des ailes", "Des racines et des ailes", .season(number: 2)),
            ("pt-BR", "Abra temporada 2 Da Vinci's Demons", "Da Vinci's Demons", .season(number: 2)),
            ("de", "Öffne Staffel 2 von Der Bergdoktor", "Der Bergdoktor", .season(number: 2)),
            ("de", "Spiele nächste Folge Der Bergdoktor", "Der Bergdoktor", .upNext),
            ("de", "Spiele nächste Folge Ghosts", "Ghosts", .upNext),
            ("fr", "Lire le dernier épisode Des racines et des ailes", "Des racines et des ailes", .newestEpisode),
            ("es", "Reproduce último episodio Del revés", "Del revés", .newestEpisode),
            ("pt-BR", "Reproduzir próximo episódio Da Vinci's Demons", "Da Vinci's Demons", .upNext)
        ]
        var wrong: [String] = []
        for (code, term, title, selection) in cases {
            library(["show": title], type: "Series")
            wrong += await mismatch(term, "\(title), \(selection)") {
                let request = try await with(code) { await SashimiSpokenRequest.read(term, in: session).playback }
                return "\(request.title), \(request.selection)"
            }
        }
        try finish(wrong)
    }

    /// No title is called what is left: the titles found are shown.
    func testAPhraseWithoutAMatchSearchesInsteadOfPlaying() async throws {
        library(["casa": "La Casa de Papel"], type: "Series")
        let phrase = "Próximo episódio da Casa de Papel"
        try finish(await mismatch(phrase, "found casa, played nothing") {
            let answer = try await find(phrase, in: "pt-BR")
            return "found \(answer.found.joined(separator: ", ")), played \(answer.played ?? "nothing")"
        })
    }

    /// A Shortcuts title lookup keeps a title whole, and has no answer for
    /// “next episode of”: with the show, the action would play another one.
    func testATitleLookupKeepsTitlesAndRefusesEpisodeRequests() async throws {
        library(["ojos": "Abre los ojos", "ghosts": "Ghosts"])
        var wrong = await mismatch("Abre los ojos", true) {
            try await with("es") { try await SashimiMediaEntityQuery().entities(matching: "Abre los ojos") }
                .contains { $0.itemID == "ojos" }
        }
        wrong += await mismatch("el siguiente episodio de Ghosts", []) {
            try await with("es") { try await SashimiMediaEntityQuery().entities(matching: "el siguiente episodio de Ghosts") }
                .map(\.itemID)
        }
        try finish(wrong)
    }

    /// A picked title is a title: Resume looks for all of it.
    func testAPickedTitleIsNotReadAsAPhrase() async throws {
        IntentAuditStub.routes["home.intents.stub /Users/u-home/Items/Resume"] =
            #"{"Items":[{"Id":"e1","Name":"Piloto","Type":"Episode","SeriesName":"Ver para creer"}],"TotalRecordCount":1}"#
        let target = SashimiMediaEntity(
            id: SashimiMediaEntityIdentifier(serverID: "home", itemID: "show").rawValue, title: "Ver para creer",
            serverID: "home", serverName: "home", itemID: "show", mediaType: "Series", year: nil
        )
        try finish(await mismatch("Resume “Ver para creer”", "e1" as String?) {
            _ = try await with("es") { try await SashimiEntityPlaybackIntent(target: target, mode: .resume).perform() }
            return await played()
        })
    }

    /// English phrases cost no extra request.
    func testEnglishAsksTheServerAsOftenAsBefore() async throws {
        library(["dune": "Dune"])
        var intent = SashimiPlayVideoIntent()
        intent.term = "Play Dune in Sashimi"
        try await SashimiIntentSession.$override.withValue(session) { _ = try await intent.perform() }
        try finish(await mismatch("requests", ["home.intents.stub /Users/u-home/Items"]) { IntentAuditStub.requests() })
    }

    func testOnlyWholeWordsCountAsPartOfATitle() {
        XCTAssertTrue(SashimiSpokenRequest.isPart("joue la comme beckham", of: "Joue-la comme Beckham"))
        XCTAssertTrue(SashimiSpokenRequest.isPart("Ver para", of: "Ver para creer"))
        XCTAssertFalse(SashimiSpokenRequest.isPart("Ver it", of: "Verity"))
        XCTAssertFalse(SashimiSpokenRequest.isPart("?", of: "Ghosts"))
    }
}
