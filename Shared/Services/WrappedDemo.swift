#if DEBUG
import UIKit

/// Debug builds only: `SASHIMI_WRAPPED_DEMO=full|noshows|small` plays a canned
/// year, so the story can be looked at in a simulator with no server. The ids
/// are `demo-…` and the posters are generated solid colours, so the
/// poster-colour path runs too. Nothing is requested.
enum WrappedDemo {
    static var fixture: String? {
        ProcessInfo.processInfo.environment["SASHIMI_WRAPPED_DEMO"]
    }

    /// `SASHIMI_WRAPPED_DEMO_HOME` set: the demo opens on its stand-in Home
    /// (the Wrapped row) rather than playing the story at launch.
    static var startsOnHome: Bool {
        ProcessInfo.processInfo.environment["SASHIMI_WRAPPED_DEMO_HOME"] != nil
    }

    static func wrapped(_ name: String) -> Wrapped? {
        guard let json = fixtures[name] else { return nil }
        return try? JSONDecoder().decode(Wrapped.self, from: Data(json.utf8))
    }

    /// Solid-colour posters for every demo id that has one.
    static func posters() -> [String: UIImage] {
        posterColours.mapValues { colour in
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.preferredRange = .standard
            let size = CGSize(width: 200, height: 300)
            return UIGraphicsImageRenderer(size: size, format: format).image { context in
                colour.setFill()
                context.fill(CGRect(origin: .zero, size: size))
            }
        }
    }

    private static let posterColours: [String: UIColor] = [
        "demo-s1": UIColor(red: 0.12, green: 0.35, blue: 0.75, alpha: 1),
        "demo-s2": UIColor(red: 0.35, green: 0.70, blue: 0.85, alpha: 1),
        "demo-s4": UIColor(red: 0.80, green: 0.20, blue: 0.10, alpha: 1),
        "demo-s5": UIColor(red: 0.55, green: 0.30, blue: 0.65, alpha: 1),
        "demo-m1": UIColor(red: 0.85, green: 0.55, blue: 0.15, alpha: 1),
    ]

    private static let window = #"{"opens":"2026-12-01","closes":"2027-01-07","open":true}"#

    private static let fixtures: [String: String] = [
        // The owner's mockup: every card, an unmatched third show and movie,
        // and two earlier years on the Home row (their cards play this year's
        // demo story: nothing is requested).
        "full": """
        {"year":2026,"window":\(window),"preview":false,"eligible":true,"since":"2026-01-26",
        "totalSeconds":2840400,"episodes":2237,"movies":20,
        "showOfYear":{"id":"demo-s1","name":"Doctor Who","seconds":252000,"episodes":214},
        "topShows":[{"id":"demo-s1","name":"Doctor Who","seconds":252000},
        {"id":"demo-s2","name":"Bluey","seconds":180000},
        {"id":null,"name":"Taskmaster","seconds":120000},
        {"id":"demo-s4","name":"Star Trek","seconds":90000},
        {"id":"demo-s5","name":"Bewitched","seconds":60000}],
        "movieOfYear":{"id":null,"name":"The King's Speech","plays":11},
        "topGenre":"Drama","viewerType":"night_owl","peakHour":22,
        "biggestDay":{"date":"2026-08-09","seconds":25200},"longestStreakDays":23,
        "pastYears":[2025,2024]}
        """,
        // No shows: the movie takes card 4's place and the poster colour.
        "noshows": """
        {"year":2026,"window":\(window),"preview":false,"eligible":true,"since":"2026-03-02",
        "totalSeconds":72000,"episodes":0,"movies":9,"showOfYear":null,"topShows":[],
        "movieOfYear":{"id":"demo-m1","name":"Heat","plays":2},
        "topGenre":"Crime","viewerType":"prime_time","peakHour":20,
        "biggestDay":{"date":"2026-05-01","seconds":14400},"longestStreakDays":3}
        """,
        // The smallest eligible year: 1 h, one show, no movies, no habits.
        "small": """
        {"year":2026,"window":\(window),"preview":false,"eligible":true,"since":"2026-11-20",
        "totalSeconds":3600,"episodes":2,"movies":0,
        "showOfYear":{"id":"demo-s1","name":"Doctor Who","seconds":3600,"episodes":2},
        "topShows":[{"id":"demo-s1","name":"Doctor Who","seconds":3600}],"movieOfYear":null,
        "topGenre":null,"viewerType":null,"peakHour":null,"biggestDay":null,"longestStreakDays":1}
        """,
    ]
}
#endif
