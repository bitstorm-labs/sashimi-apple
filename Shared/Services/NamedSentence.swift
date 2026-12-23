import Foundation

/// Sentences that say a server's, channel's, series' or viewer's name, each
/// with a whole sentence for when there is none. Never a fragment such as
/// "your server" put in the name's place: its case and capital letter can only
/// be right for some of the sentences in some of the languages (#1127).
enum NamedSentence {
    // MARK: Servers

    static func checking(server: String?) -> String {
        guard let server else { return String(localized: "Checking your server…") }
        return String(localized: "Checking \(server)…")
    }

    static func couldntCheck(server: String?) -> String {
        guard let server else { return String(localized: "Couldn't check your server") }
        return String(localized: "Couldn't check \(server)")
    }

    static func couldntReach(server: String?) -> String {
        guard let server else { return String(localized: "Couldn't reach your server") }
        return String(localized: "Couldn't reach \(server)")
    }

    static func couldntSearch(server: String?) -> String {
        guard let server else { return String(localized: "Couldn't search your server") }
        return String(localized: "Couldn't search \(server)")
    }

    static func pluginsFound(_ found: Int, of total: Int, server: String?) -> String {
        guard let server else { return String(localized: "\(found) of \(total) found on your server") }
        return String(localized: "\(found) of \(total) found on \(server)")
    }

    static func pluginsDetected(_ found: Int, of total: Int, server: String?) -> String {
        guard let server else { return String(localized: "\(found) of \(total) detected on your server") }
        return String(localized: "\(found) of \(total) detected on \(server)")
    }

    static func signsTVIn(user: String?, server: String?) -> String {
        switch (user, server) {
        case let (user?, server?): return String(localized: "Signs the TV in as \(user) on \(server).")
        case let (user?, nil): return String(localized: "Signs the TV in as \(user) on this server.")
        case let (nil, server?): return String(localized: "Signs the TV in on \(server).")
        case (nil, nil): return String(localized: "Signs the TV in on this server.")
        }
    }

    static func noLongerShared(server: String?) -> String {
        guard let server else { return String(localized: "This server is no longer shared with you.") }
        return String(localized: "\(server) is no longer shared with you.")
    }

    // MARK: Channels and series

    static func takeOffAir(channel: String?) -> String {
        guard let channel else { return String(localized: "Take this channel off air?") }
        return String(localized: "Take \(channel) off air?")
    }

    static func delete(channel: String?) -> String {
        guard let channel else { return String(localized: "Delete this channel?") }
        return String(localized: "Delete \(channel)?")
    }

    static func lastTitle(_ title: String, channel: String?) -> String {
        guard let channel else {
            return String(localized: "\(title) is the last title on this channel and nothing else feeds it, so the channel will go off air.")
        }
        return String(localized: "\(title) is the last title on \(channel) and nothing else feeds it, so the channel will go off air.")
    }

    static func watchedLatest(channel: String?) -> String {
        guard let channel else { return String(localized: "You've watched the latest from this channel.") }
        return String(localized: "You've watched the latest from \(channel).")
    }

    static func finished(series: String?) -> String {
        guard let series else { return String(localized: "You've finished this series.") }
        return String(localized: "You've finished \(series).")
    }

    // MARK: Streams on the dashboard

    static func stopStream(user: String?) -> String {
        guard let user else { return String(localized: "Stop this stream?") }
        return String(localized: "Stop \(user)'s stream?")
    }

    static func stopsPlaying(title: String?, device: String?) -> String {
        switch (title, device) {
        case let (title?, device?): return String(localized: "\(title) stops playing on \(device).")
        case let (title?, nil): return String(localized: "\(title) stops playing.")
        case let (nil, device?): return String(localized: "This stream stops playing on \(device).")
        case (nil, nil): return String(localized: "This stream stops playing.")
        }
    }

    static func shownForTenSeconds(device: String?) -> String {
        guard let device else { return String(localized: "Shown on their screen for ten seconds.") }
        return String(localized: "Shown on \(device) for ten seconds.")
    }

    static func messageSent(device: String?) -> String {
        guard let device else { return String(localized: "Message sent.") }
        return String(localized: "Message sent to \(device).")
    }

    static func takesNoCommands(app: String?) -> String {
        guard let app else {
            return String(localized: "This app doesn't take remote commands, so it can't be stopped or messaged from here.")
        }
        return String(localized: "\(app) doesn't take remote commands, so it can't be stopped or messaged from here.")
    }
}
