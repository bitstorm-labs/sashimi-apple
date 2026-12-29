import XCTest
@testable import SashimiMobile

/// #944: the app ships its first languages from Shared/Localizable.xcstrings.
final class LocalizationTests: XCTestCase {
    private let languages = ["es", "de", "fr", "pt-BR", "ja"]

    func testTheAppShipsTheFirstLanguages() {
        let shipped = Set(Bundle.main.localizations)
        for language in languages {
            XCTAssertTrue(shipped.contains(language), "\(language) is missing from the app bundle")
        }
    }

    func testEveryLanguageTranslatesTheSameKeys() throws {
        // "Cast" is the cast list on a title page; "Play" the main button.
        let expected: [String: [String: String]] = [
            "Cast": ["es": "Reparto", "de": "Besetzung", "fr": "Distribution", "pt-BR": "Elenco", "ja": "出演者"],
            "Play": ["es": "Reproducir", "de": "Abspielen", "fr": "Lire", "pt-BR": "Reproduzir", "ja": "再生"],
            // Built in code with String(localized:), not a SwiftUI literal (part 2).
            "Movie": ["es": "Película", "de": "Film", "fr": "Film", "pt-BR": "Filme", "ja": "映画"],
            "Couldn't delete the list": ["es": "No se pudo eliminar la lista", "de": "Liste konnte nicht gelöscht werden",
                                         "fr": "Impossible de supprimer la liste", "pt-BR": "Não foi possível excluir a lista",
                                         "ja": "リストを削除できませんでした"],
            // #1095: the note on a finished download's row.
            "Subtitles waiting for Wi-Fi": [
                "es": "Subtítulos esperando Wi-Fi", "de": "Untertitel warten auf WLAN", "fr": "Sous-titres en attente du Wi-Fi",
                "pt-BR": "Legendas aguardando Wi-Fi", "ja": "字幕はWi-Fiを待機中"
            ],
            // #1242: the line under the player's clock, for VoiceOver.
            "%@ surround sound": ["es": "sonido envolvente %@", "de": "%@-Surround-Sound", "fr": "son surround %@",
                                  "pt-BR": "som surround %@", "ja": "%@サラウンド"],
            // #999: transport failures say what failed.
            "Can't find the server. Check the server address.": [
                "es": "No se encuentra el servidor. Revisa la dirección del servidor.",
                "de": "Server nicht gefunden. Prüfe die Serveradresse.",
                "fr": "Serveur introuvable. Vérifiez l’adresse du serveur.",
                "pt-BR": "Servidor não encontrado. Verifique o endereço do servidor.",
                "ja": "サーバが見つかりません。サーバのアドレスを確認してください。"]
        ]
        for (key, byLanguage) in expected {
            for (language, value) in byLanguage {
                let path = try XCTUnwrap(Bundle.main.path(forResource: language, ofType: "lproj"), language)
                let bundle = try XCTUnwrap(Bundle(path: path))
                XCTAssertEqual(bundle.localizedString(forKey: key, value: nil, table: nil), value, "\(language): \(key)")
            }
        }
    }

    /// #1127: put in a name's place, these could only be right for some of the
    /// sentences: German said "deinen Server konnte nicht geprüft werden".
    func testNoFragmentStandsInForAName() throws {
        let fragments = [
            "your server", "the server", "this server", "This server", "this channel", "this series",
            "their screen", "this stream", "It", "this", "you"
        ]
        for language in languages {
            for fragment in fragments {
                XCTAssertNil(try translation(of: fragment, in: language), "\(language): \(fragment)")
            }
        }
    }

    func testEachUnnamedSentenceIsTranslatedWhole() throws {
        let german = [
            "Checking your server…": "Dein Server wird geprüft…",
            "Couldn't check your server": "Dein Server konnte nicht geprüft werden",
            "Couldn't reach your server": "Dein Server ist nicht erreichbar",
            "Couldn't search your server": "Dein Server konnte nicht durchsucht werden",
            "%lld of %lld found on your server": "%1$lld von %2$lld auf deinem Server gefunden",
            "%lld of %lld detected on your server": "%1$lld von %2$lld auf deinem Server erkannt",
            "Signs the TV in as %@ on this server.": "Meldet den Fernseher als %@ auf diesem Server an.",
            "Signs the TV in on %@.": "Meldet den Fernseher auf %@ an.",
            "Signs the TV in on this server.": "Meldet den Fernseher auf diesem Server an.",
            "This server is no longer shared with you.": "Dieser Server wird nicht mehr mit dir geteilt.",
            "Take this channel off air?": "Diesen Sender aus dem Programm nehmen?",
            "Delete this channel?": "Diesen Sender löschen?",
            "%@ is the last title on this channel and nothing else feeds it, so the channel will go off air.":
                "%@ ist der letzte Titel auf diesem Sender. Nichts anderes speist ihn, deshalb geht er vom Netz.",
            "You've watched the latest from this channel.": "Du hast das Neueste von diesem Kanal gesehen.",
            "You've finished this series.": "Du hast diese Serie abgeschlossen.",
            "Stop this stream?": "Diesen Stream beenden?",
            "%@ stops playing.": "%@ wird beendet.",
            "This stream stops playing on %@.": "Dieser Stream wird auf %@ beendet.",
            "This stream stops playing.": "Dieser Stream wird beendet.",
            "This stream": "Dieser Stream",
            "Shown on their screen for ten seconds.": "Wird zehn Sekunden lang auf dem Bildschirm angezeigt.",
            "Message sent.": "Nachricht gesendet.",
            "This series can't be played directly. Pick an episode to play.":
                "Diese Serie kann nicht direkt abgespielt werden. Wähle eine Folge zum Abspielen.",
            "This season can't be played directly. Pick an episode to play.":
                "Diese Staffel kann nicht direkt abgespielt werden. Wähle eine Folge zum Abspielen.",
            "This collection can't be played directly. Pick a title to play.":
                "Diese Kollektion kann nicht direkt abgespielt werden. Wähle einen Titel zum Abspielen.",
            "This folder can't be played directly. Pick a title to play.":
                "Dieser Ordner kann nicht direkt abgespielt werden. Wähle einen Titel zum Abspielen.",
            "This library can't be played directly. Pick a title to play.":
                "Diese Mediathek kann nicht direkt abgespielt werden. Wähle einen Titel zum Abspielen.",
            "This playlist can't be played directly. Pick a title to play.":
                "Diese Playlist kann nicht direkt abgespielt werden. Wähle einen Titel zum Abspielen.",
            "This can't be played directly. Pick a title to play.":
                "Das kann nicht direkt abgespielt werden. Wähle einen Titel zum Abspielen.",
            "This app doesn't take remote commands, so it can't be stopped or messaged from here.":
                "Diese App nimmt keine Fernbefehle an und kann von hier aus nicht beendet oder angeschrieben werden."
        ]
        for (key, value) in german {
            XCTAssertEqual(try translation(of: key, in: "de"), value)
            for language in languages {
                let text = try translation(of: key, in: language)
                XCTAssertNotNil(text, "\(language): \(key)")
                XCTAssertNotEqual(text, key, language)
                if let first = text?.first { XCTAssertFalse(first.isLowercase, "\(language): \(text ?? "")") }
            }
        }
    }

    /// #1158: the server's own word for the type was filled in: German said
    /// "series kann nicht direkt abgespielt werden."
    func testATypeThatCantBePlayedHasAWholeSentence() throws {
        XCTAssertNil(try translation(of: "This %@ can't be played directly. Pick an episode to play.", in: "de"))
        let sentences: [(ItemType, String)] = [
            (.series, "This series can't be played directly. Pick an episode to play."),
            (.season, "This season can't be played directly. Pick an episode to play."),
            (.boxSet, "This collection can't be played directly. Pick a title to play."),
            (.folder, "This folder can't be played directly. Pick a title to play."),
            (.collectionFolder, "This library can't be played directly. Pick a title to play."),
            (.playlist, "This playlist can't be played directly. Pick a title to play."),
            (.musicAlbum, "This can't be played directly. Pick a title to play."),
            (.person, "This can't be played directly. Pick a title to play."),
            (.genre, "This can't be played directly. Pick a title to play.")
        ]
        for (type, sentence) in sentences {
            XCTAssertFalse(type.isPlayableMediaType)
            XCTAssertEqual(JellyfinError.nonPlayableItem(type).errorDescription, sentence)
        }
    }

    /// Nil if the language has none.
    private func translation(of key: String, in language: String) throws -> String? {
        let path = try XCTUnwrap(Bundle.main.path(forResource: language, ofType: "lproj"), language)
        let missing = "\u{0}missing"
        let text = try XCTUnwrap(Bundle(path: path)).localizedString(forKey: key, value: missing, table: nil)
        return text == missing ? nil : text
    }

    func testCodeBuiltTextIsLocalized() {
        // ItemType.displayName goes through String(localized:), so it follows the app language.
        XCTAssertEqual(ItemType.movie.displayName, String(localized: "Movie"))
    }

    /// #1005: the keep-next dialog built "episode"/"N episodes" in English by hand.
    /// One plural-aware entry now covers every language.
    func testKeepNextConfirmationPluralisesPerLanguage() throws {
        let expected: [String: (one: String, three: String)] = [
            "es": ("Mantener descargado el próximo episodio", "Mantener descargados los próximos 3 episodios"),
            "de": ("Die nächste Folge heruntergeladen halten", "Die nächsten 3 Folgen heruntergeladen halten"),
            "fr": ("Garder le prochain épisode téléchargé", "Garder les 3 prochains épisodes téléchargés"),
            "pt-BR": ("Manter o próximo episódio baixado", "Manter os próximos 3 episódios baixados"),
            "ja": ("次の1エピソードをダウンロード済みに保つ", "次の3エピソードをダウンロード済みに保つ")
        ]
        for (language, text) in expected {
            let path = try XCTUnwrap(Bundle.main.path(forResource: language, ofType: "lproj"), language)
            let bundle = try XCTUnwrap(Bundle(path: path))
            let locale = Locale(identifier: language)
            let one = String(localized: "Keep the next \(1) episodes downloaded", bundle: bundle, locale: locale)
            let three = String(localized: "Keep the next \(3) episodes downloaded", bundle: bundle, locale: locale)
            XCTAssertEqual(one, text.one, language)
            XCTAssertEqual(three, text.three, language)
        }
    }

    /// "Quedan 1 min", "1 pendientes": a count of one has its own words.
    func testACountOfOneReadsRight() throws {
        let expected: [String: [String]] = [
            "es": ["Queda 1 min", "1 pendiente", "1 solicitud"],
            "de": ["noch 1 Min.", "1 ausstehend", "1 Anfrage"],
            "fr": ["1 min restante", "1 en attente", "1 demande"],
            "pt-BR": ["1 min restante", "1 pendente", "1 solicitação"]
        ]
        for (language, text) in expected {
            let path = try XCTUnwrap(Bundle.main.path(forResource: language, ofType: "lproj"), language)
            let bundle = try XCTUnwrap(Bundle(path: path))
            let locale = Locale(identifier: language)
            let texts = [
                String(localized: "\(1) min left", bundle: bundle, locale: locale),
                String(localized: "\(1) pending", bundle: bundle, locale: locale),
                String(localized: "\(1) requests", bundle: bundle, locale: locale)
            ]
            XCTAssertEqual(texts, text, language)
        }
    }

    /// "Show" is the word for a series in the app, never the verb.
    func testShowIsTheNoun() throws {
        for (language, text) in ["es": "Serie", "de": "Serie", "fr": "Série", "pt-BR": "Série", "ja": "番組"] {
            XCTAssertEqual(try translation(of: "Show", in: language), text, language)
        }
    }

    /// One English text, two meanings: each has its own key, with the word
    /// that fits what it stands for.
    func testEachMeaningHasItsOwnWord() throws {
        // Key, language, word.
        let expected = [
            ["from %@", "de", "von %@"], ["spoken release year", "de", "aus dem Jahr %@"],
            ["from %@", "ja", "%@から"], ["spoken release year", "ja", "%@年"],
            ["Created %@", "es", "%@ creada"], ["channel created", "es", "%@ creado"],
            ["Active", "es", "Activo"], ["downloads heading active", "es", "Activas"],
            ["Completed", "fr", "Terminée"], ["downloads heading completed", "fr", "Terminés"],
            ["Completed", "pt-BR", "Concluída"], ["downloads heading completed", "pt-BR", "Concluídos"],
            ["Failed", "es", "Fallida"], ["downloads heading failed", "es", "Fallidas"],
            ["All", "fr", "Tout"], ["all requests filter", "fr", "Toutes"],
            ["All", "es", "Todo"], ["all requests filter", "es", "Todas"]
        ]
        for row in expected {
            XCTAssertEqual(try translation(of: row[0], in: row[1]), row[2], "\(row[1]): \(row[0])")
        }
    }

    /// The new keys read in English as the text they were split from did.
    func testSplitTextsReadTheSameInEnglish() throws {
        let english = [
            "spoken release year": "from %@", "channel created": "Created %@",
            "downloads heading active": "Active", "downloads heading completed": "Completed",
            "downloads heading failed": "Failed", "all requests filter": "All"
        ]
        for (key, value) in english {
            XCTAssertEqual(try translation(of: key, in: "en"), value, key)
        }
    }

    func testStationBannerCountdownIsBuiltFromLocalizedParts() {
        XCTAssertEqual(MobileStationBannerView.scheduleLine(start: "18:00", end: "19:00", minutesLeft: 0), "18:00 – 19:00")
        let line = MobileStationBannerView.scheduleLine(start: "18:00", end: "19:00", minutesLeft: 12)
        XCTAssertTrue(line.hasPrefix("18:00 – 19:00 · "), line)
        XCTAssertTrue(line.contains("12"), line)
    }
}
