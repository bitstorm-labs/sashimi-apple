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
}
