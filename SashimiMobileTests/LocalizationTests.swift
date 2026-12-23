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

    func testStationBannerCountdownIsBuiltFromLocalizedParts() {
        XCTAssertEqual(MobileStationBannerView.scheduleLine(start: "18:00", end: "19:00", minutesLeft: 0), "18:00 – 19:00")
        let line = MobileStationBannerView.scheduleLine(start: "18:00", end: "19:00", minutesLeft: 12)
        XCTAssertTrue(line.hasPrefix("18:00 – 19:00 · "), line)
        XCTAssertTrue(line.contains("12"), line)
    }
}
