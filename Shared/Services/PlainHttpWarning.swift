import Foundation

/// A Jellyfin password typed into the sign-in form goes to the server in the
/// clear over plain http. On the local network that is the usual setup; to
/// any other host it crosses the internet readable by anyone on the path, so
/// the sign-in asks first. A warning, never a block (same rule as Roku's
/// `PlainHttp`; the host test is `PlaybackSelection.isLocalServer`).
enum PlainHttpWarning {
    /// True when signing in at `url` would send the password unencrypted to
    /// a host outside the local network.
    static func needsWarning(_ url: URL?) -> Bool {
        guard let url, url.scheme?.lowercased() == "http" else { return false }
        return !PlaybackSelection.isLocalServer(url)
    }

    static var title: String { String(localized: "Unencrypted connection") }

    static func message(_ url: URL) -> String {
        let address = url.host ?? url.absoluteString
        return String(localized: "\(address) is not on your home network and doesn't use https, so your password would travel unencrypted. Sign in anyway?")
    }

    /// The same for Quick Connect, which sends no password: what comes back
    /// once the code is approved signs in just as well.
    static func quickConnectMessage(_ url: URL) -> String {
        let address = url.host ?? url.absoluteString
        return String(localized: "\(address) is not on your home network and doesn't use https, so your sign-in would travel unencrypted. Sign in anyway?")
    }

    static var confirmLabel: String { String(localized: "Sign In Anyway") }

    static var declinedMessage: String {
        String(localized: "Not signed in. Use an https address to keep your password private.")
    }
}

/// The question before a sign-in at `url` goes on.
///
/// A yes counts for this sign-in only: Quick Connect sends no password, so
/// agreeing to it doesn't cover one.
struct PlainHttpQuestion: Hashable {
    let url: URL
    /// The sign-in it holds up: Quick Connect, or the one with a password.
    var isForQuickConnect = false

    var message: String {
        isForQuickConnect ? PlainHttpWarning.quickConnectMessage(url) : PlainHttpWarning.message(url)
    }
}
