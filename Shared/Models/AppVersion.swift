import Foundation

/// The app's version as Settings shows it: "1.7.0 (beta 3)" for a test build,
/// "1.7.0" for the App Store and for builds without a release tag (#1147). A
/// version has several test builds, so the version alone doesn't say which one
/// this is. Servers are still told the plain version.
struct AppVersion: Equatable {
    /// Info.plist key, filled from the SASHIMI_BETA build setting. The deploy
    /// sets that from the release tag (`beta_setting` in fastlane/Fastfile).
    static let betaKey = "SashimiBeta"

    static var current: AppVersion { AppVersion(info: Bundle.main.infoDictionary ?? [:]) }

    let version: String?
    let beta: Int?

    init(info: [String: Any]) {
        version = info["CFBundleShortVersionString"] as? String
        beta = (info[Self.betaKey] as? String).flatMap { Int($0) }
    }

    /// "beta" isn't translated: it's the name TestFlight's notes use.
    var label: String {
        guard let version else { return String(localized: "Unknown") }
        guard let beta else { return version }
        return "\(version) (beta \(beta))"
    }
}
