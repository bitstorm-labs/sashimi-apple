import Foundation

/// The word lists (#1029). They use the terms of the app's String Catalogs and
/// of the App Shortcut phrases, plus the usual other forms of the same verbs.
/// Written by machine: no native speaker has checked them.
///
/// A language needs an entry here and nothing else.
extension SashimiPhraseWords {
    static let byLanguage: [String: SashimiPhraseWords] = [
        "es": spanish, "de": german, "fr": french, "pt-BR": portuguese, "ja": japanese
    ]

    private static let spanish = SashimiPhraseWords(
        app: [
            "^en (la (app|aplicación) (de )?)?sashimi,? ",
            " (en|con|desde) (la (app|aplicación) (de )?)?sashimi$"
        ],
        polite: ["^por favor,? ", ",? por favor$"],
        resume: ["(reanuda|reanudar|retoma|retomar|sigue viendo|seguir viendo|contin[uú]a viendo|continuar viendo) *"],
        play: ["(reproduce|reproducir|reproduzca|pon|ponme|poner|ver|mira|mirar|quiero ver) *"],
        open: ["(abre|abrir|muestra|muéstrame|mostrar|enséñame|ve a|ir a) *"],
        search: ["(busca|buscar|encuentra|encontrar|está|hay|tienes|dónde puedo ver|puedo ver) *"],
        season: [
            "(la )?temporada # (de |del )?*",
            "(la )?#((?<=[0-9])[ªa])? temporada (de |del )?*",
            "*,? (la )?temporada #",
            "*,? (la )?#((?<=[0-9])[ªa])? temporada"
        ],
        upNext: [
            "(el )?(siguiente|próximo) (episodio|capítulo) (de |del )?*",
            "(el )?(episodio|capítulo) siguiente (de |del )?*",
            "*,? (el )?(siguiente|próximo) (episodio|capítulo)"
        ],
        newest: [
            "(el )?último (episodio|capítulo) (de |del )?*",
            "(el )?(episodio|capítulo) más (reciente|nuevo) (de |del )?*",
            "*,? (el )?último (episodio|capítulo)",
            "*,? (el )?(episodio|capítulo) más reciente"
        ],
        latestAdditions: ["(las )?(últimas )?novedades", "lo último", "qué hay de nuevo"],
        articles: ["el", "la", "los", "las", "un", "una"],
        numbers: [
            ["uno", "primera"], ["dos", "segunda"], ["tres", "tercera"], ["cuatro", "cuarta"],
            ["cinco", "quinta"], ["seis", "sexta"], ["siete", "séptima"], ["ocho", "octava"],
            ["nueve", "novena"], ["diez", "décima"], ["once"], ["doce"], ["trece"], ["catorce"], ["quince"],
            ["dieciséis"], ["diecisiete"], ["dieciocho"], ["diecinueve"], ["veinte"]
        ]
    )

    /// The verb splits around the title (“Spiele Ghosts ab”) or ends the
    /// phrase (“Ghosts abspielen”), so the app's name can be in the middle.
    private static let german = SashimiPhraseWords(
        app: [
            "^in (der )?sashimi(( |-)app)?,? ",
            " (in|auf|mit) (der )?sashimi(( |-)app)?(?= (ab|an|fort|weiter|abspielen|ansehen|anschauen|anzeigen"
                + "|sehen|schauen|fortsetzen|weiterschauen|weitersehen|öffnen|suchen|starten)$|$)"
        ],
        polite: ["^bitte ", " bitte$"],
        resume: [
            "setze?( bitte)? * fort",
            "(schaue?|gucke?)( bitte)? * weiter",
            "* (fortsetzen|weiterschauen|weitersehen|weitergucken)"
        ],
        play: [
            "ich (will|möchte) * (sehen|schauen|gucken|ansehen|anschauen)",
            "(spiele?|starte)( bitte)? *( ab)?",
            "(schaue?|gucke?)( bitte)? *( an)?",
            "* (abspielen|ansehen|anschauen|starten)"
        ],
        open: ["öffne( bitte)? *", "zeige?( mir)?( bitte)? *( an)?", "gehe? zu(r|m)? *", "* (öffnen|anzeigen)"],
        search: [
            "wo kann ich * (sehen|schauen|ansehen|anschauen)",
            "(suche?|finde)( bitte)?( nach)? *",
            "(gibt es|hast du) *",
            "* suchen"
        ],
        season: [
            "(die |der )?staffel # (von |vom |der |des )?*",
            "(die |der )?#[.]? staffel (von |vom |der |des )?*",
            "*,? (die )?staffel #",
            "*,? (die )?#[.]? staffel"
        ],
        upNext: [
            "(die )?nächsten? (folge|episode) (von |vom |der |des )?*",
            "*,? (die )?nächste (folge|episode)"
        ],
        newest: [
            "(die )?(neueste|neuste|letzte|aktuelle)n? (folge|episode) (von |vom |der |des )?*",
            "*,? (die )?(neueste|neuste|letzte|aktuelle) (folge|episode)"
        ],
        latestAdditions: ["(die )?neuesten (titel|neuzugänge)", "(die )?neuzugänge", "was ist neu", "was gibt es neues"],
        articles: ["der", "die", "das", "ein", "eine"],
        numbers: [
            ["eins", "erste", "ersten"], ["zwei", "zweite", "zweiten"], ["drei", "dritte", "dritten"],
            ["vier", "vierte", "vierten"], ["fünf", "fünfte", "fünften"], ["sechs", "sechste", "sechsten"],
            ["sieben", "siebte", "siebten"], ["acht", "achte", "achten"], ["neun", "neunte", "neunten"],
            ["zehn", "zehnte", "zehnten"], ["elf"], ["zwölf"], ["dreizehn"], ["vierzehn"], ["fünfzehn"],
            ["sechzehn"], ["siebzehn"], ["achtzehn"], ["neunzehn"], ["zwanzig"]
        ]
    )

    private static let french = SashimiPhraseWords(
        app: [
            "^(dans|sur|avec) (l['’](app|appli|application) )?sashimi,? ",
            " (dans|sur|avec|depuis) (l['’](app|appli|application) )?sashimi$"
        ],
        polite: ["^s['’]il (te|vous) pla[iî]t,? ", ",? s['’]il (te|vous) pla[iî]t$"],
        resume: ["(reprends|reprendre|reprenez|continue (à|de) regarder|continuer (à|de) regarder) *"],
        play: ["(lis|lire|lance|lancer|joue|jouer|mets|mettre|regarde|regarder|je veux (voir|regarder)) *"],
        open: ["(ouvre|ouvrir|affiche|afficher|montre|montre-moi|montrer|va à|aller à) *"],
        search: [
            "(cherche|chercher|recherche|rechercher|trouve|trouver) *",
            "où (puis-je|est-ce que je peux) (voir|regarder) *",
            "est-ce qu['’]il y a *"
        ],
        season: [
            "(la )?saison # (de |du |des |d['’])?*",
            "(la )?#((?<=[0-9])(re|ère|e|ème))? saison (de |du |des |d['’])?*",
            "*,? (la )?saison #",
            "*,? (la )?#((?<=[0-9])(re|ère|e|ème))? saison"
        ],
        upNext: [
            "(l['’])?épisode suivant (de |du |des |d['’])?*",
            "(le )?prochain épisode (de |du |des |d['’])?*",
            "*,? (l['’])?épisode suivant",
            "*,? (le )?prochain épisode"
        ],
        newest: [
            "(le )?dernier épisode (de |du |des |d['’])?*",
            "(l['’])?épisode le plus récent (de |du |des |d['’])?*",
            "*,? (le )?dernier épisode",
            "*,? (l['’])?épisode le plus récent"
        ],
        latestAdditions: ["(les )?(dernières )?nouveautés", "(les )?derniers ajouts", "quoi de neuf"],
        articles: ["le", "la", "les", "un", "une"],
        numbers: [
            ["un", "première"], ["deux", "deuxième", "seconde"], ["trois", "troisième"],
            ["quatre", "quatrième"], ["cinq", "cinquième"], ["six", "sixième"], ["sept", "septième"],
            ["huit", "huitième"], ["neuf", "neuvième"], ["dix", "dixième"], ["onze"], ["douze"], ["treize"],
            ["quatorze"], ["quinze"], ["seize"], ["dix-sept"], ["dix-huit"], ["dix-neuf"], ["vingt"]
        ]
    )

    private static let portuguese = SashimiPhraseWords(
        app: [
            "^(no|na|em) ((app|aplicativo) (do )?)?sashimi,? ",
            " (no|na|em|pelo) ((app|aplicativo) (do )?)?sashimi$"
        ],
        polite: ["^por favor,? ", ",? por favor$"],
        resume: ["(retoma|retome|retomar|(continua|continue|continuar) (assistindo|vendo)) *"],
        play: [
            "(reproduz|reproduza|reproduzir|toca|toque|tocar|assista|assistir|coloca|coloque|ver"
                + "|quero (assistir|ver)) *"
        ],
        open: ["(abra|abre|abrir|mostra|mostre|mostrar|me (mostra|mostre)|vá para|vai para|ir para) *"],
        search: [
            "(busca|busque|buscar|procura|procure|procurar|pesquisa|pesquise|pesquisar)( por)? *",
            "(encontre|encontrar|tem|há|onde (eu )?posso (ver|assistir)) *"
        ],
        season: [
            "(a )?temporada # (de |do |da |dos |das )?*",
            "(a )?#((?<=[0-9])[ªa])? temporada (de |do |da |dos |das )?*",
            "*,? (a )?temporada #",
            "*,? (a )?#((?<=[0-9])[ªa])? temporada"
        ],
        upNext: [
            "(o )?próximo episódio (de |do |da |dos |das )?*",
            "(o )?episódio seguinte (de |do |da |dos |das )?*",
            "*,? (o )?próximo episódio"
        ],
        newest: [
            "(o )?último episódio (de |do |da |dos |das )?*",
            "(o )?episódio mais (recente|novo) (de |do |da |dos |das )?*",
            "*,? (o )?último episódio",
            "*,? (o )?episódio mais recente"
        ],
        latestAdditions: ["(as )?(últimas )?novidades", "(as )?últimas adições", "o que (há|tem) de novo"],
        articles: ["o", "a", "os", "as", "um", "uma"],
        numbers: [
            ["um", "primeira"], ["dois", "duas", "segunda"], ["três", "terceira"], ["quatro", "quarta"],
            ["cinco", "quinta"], ["seis", "sexta"], ["sete", "sétima"], ["oito", "oitava"], ["nove", "nona"],
            ["dez", "décima"], ["onze"], ["doze"], ["treze"], ["catorze", "quatorze"], ["quinze"], ["dezesseis"],
            ["dezessete"], ["dezoito"], ["dezenove"], ["vinte"]
        ]
    )

    /// The verb comes last, words run together, and the app's name can stand
    /// between the title and the verb (「GhostsをSashimiで再生して」).
    private static let japanese = SashimiPhraseWords(
        app: [
            "^sashimi(の?アプリ)?(で|から|に)(、|,)? ?",
            "^sashimi(の?アプリ)?の(?=新着|最新の追加)",
            "(?<=を|は) ?sashimi(の?アプリ)?(で|から|に) ?"
        ],
        polite: ["(ください|下さい)$"],
        resume: [
            "*の続きを ?(見て|見る|見せて|見たい|再生|再生して|再生する)",
            "*を ?続きから ?(見て|見る|見せて|見たい|再生|再生して|再生する)",
            "*(の視聴|の再生)?を ?(再開|再開して|再開する)",
            "*の視聴を ?(続けて|続ける)"
        ],
        play: ["*を ?(再生|再生して|再生する|見て|見る|見たい|観て|観る|観たい|流して)"],
        open: ["*を ?(開いて|開く|表示|表示して|表示する|見せて)"],
        search: ["*を ?(検索|検索して|検索する|探して|探す)", "*は ?(ある|あります|見られる|見られます)か?"],
        season: ["*の? ?第?#(シーズン|期)", "*の? ?シーズン ?#", "第?#(シーズン|期)の*", "シーズン ?#の*"],
        upNext: ["*の? ?次の(エピソード|話)", "次の(エピソード|話)の*"],
        newest: ["*の? ?(最新|最新の|一番新しい)(エピソード|話)"],
        latestAdditions: ["新着(作品)?は?", "最新の追加(作品)?は?"],
        numbers: [
            ["一", "ワン"], ["二", "ツー"], ["三", "スリー"], ["四"], ["五"], ["六"], ["七"], ["八"], ["九"], ["十"],
            ["十一"], ["十二"], ["十三"], ["十四"], ["十五"], ["十六"], ["十七"], ["十八"], ["十九"], ["二十"]
        ]
    )
}
