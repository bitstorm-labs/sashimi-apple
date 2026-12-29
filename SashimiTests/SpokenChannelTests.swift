import SwiftUI
import XCTest
#if os(tvOS)
@testable import Sashimi
#else
@testable import SashimiMobile
#endif

/// #943: what VoiceOver says for SashimiTV, in both apps.
@MainActor
final class SpokenChannelTests: XCTestCase {
    private var window: UIWindow?
    private var said: [String] = []

    override func setUp() async throws {
        Announcement.testObserver = { [weak self] in self?.said.append($0) }
    }

    override func tearDown() async throws {
        Announcement.testObserver = nil
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
    }

    /// Noon where the test runs: an hour later is the same day.
    private let noon = Calendar.current.startOfDay(for: Date(timeIntervalSince1970: 1_800_000_000)).addingTimeInterval(12 * 3600)

    private func decode<T: Decodable>(_ json: String) throws -> T {
        try JSONDecoder().decode(T.self, from: Data(json.utf8))
    }

    private func utc(_ minutes: Double) -> String { noon.addingTimeInterval(minutes * 60).formatted(.iso8601) }

    // MARK: Home

    func testAChannelsCardIsOneSentence() throws {
        let channel: VirtualChannel = try decode(#"{"Id":"c1","Name":"Weather TV","Description":"All day","TimeZoneId":"UTC","DaypartCount":1}"#)
        let now: ChannelNowPlaying = try decode(#"{"ItemId":"e1","StartPositionSeconds":60,"StartUtc":"\#(utc(-1))","EndUtc":"\#(utc(24))"}"#)
        let item: BaseItemDto = try decode(#"{"Id":"e1","Name":"Rain","Type":"Episode","SeriesName":"Storms","ParentIndexNumber":2,"IndexNumber":4}"#)
        let next: BaseItemDto = try decode(#"{"Id":"m1","Name":"Heat","Type":"Movie"}"#)
        let end = ClockTime.time(noon.addingTimeInterval(24 * 60))

        XCTAssertEqual(
            SpokenText.channelCard(ChannelCard(channel: channel, nowPlaying: now, item: item, nextItem: next)),
            "Weather TV, now airing Storms, Season 2, Episode 4, Rain, until \(end), next: Heat"
        )
        XCTAssertEqual(
            SpokenText.channelCard(ChannelCard(channel: channel, nowPlaying: nil, item: nil, nextItem: nil)),
            "Weather TV, off air, All day"
        )
    }

    // MARK: The guide

    private func row() throws -> GuideRow {
        GuideRow(channel: try decode("""
        {"Id":"c1","Name":"Weather TV","Programs":[
         {"ItemId":"e1","Name":"Rain","Type":"Episode","SeriesName":"Storms","SeasonNumber":2,"EpisodeNumber":4,
          "StartUtc":"\(utc(0))","EndUtc":"\(utc(65))","StartPositionSeconds":0},
         {"ItemId":"m1","Name":"Heat","Type":"Movie","ProductionYear":1995,"IsNew":true,
          "StartUtc":"\(utc(65))","EndUtc":"\(utc(180))","StartPositionSeconds":0},
         {"ItemId":"v1","Name":"A Trip","Type":"Episode","SeriesName":"Trains","SeasonNumber":2025,"EpisodeNumber":123199,
          "StartUtc":"\(utc(24 * 60))","EndUtc":"\(utc(25 * 60))","StartPositionSeconds":0}]}
        """), items: [:])
    }

    func testAProgrammeSaysItsEpisodeItsTimeAndItsMarks() throws {
        let row = try row(), programs = row.channel.programs
        let later = ClockTime.time(noon.addingTimeInterval(65 * 60))
        let tomorrow = ClockTime.weekdayTime(noon.addingTimeInterval(24 * 3600), wide: true)

        XCTAssertEqual(SpokenText.programme(programs[0], in: row, now: noon),
                       "Weather TV, Storms, Season 2, Episode 4, Rain, now airing, 1 hour, 5 minutes left")
        XCTAssertEqual(SpokenText.programme(programs[1], in: row, now: noon, hasReminder: true),
                       "Weather TV, Heat, from 1995, at \(later), NEW, Reminder set")
        XCTAssertEqual(SpokenText.programme(programs[2], in: row, now: noon, saysChannel: false), "Trains, A Trip, \(tomorrow)")
        XCTAssertEqual(SpokenText.programmeTimes(programs[1], in: row),
                       "\(ClockTime.weekdayTime(noon.addingTimeInterval(65 * 60), wide: true)) to \(ClockTime.time(noon.addingTimeInterval(180 * 60))), from 1995")
    }

    func testAJumpToADaySaysItsWholeName() throws {
        let chips = GuideJump.chips(now: noon)
        let day = try XCTUnwrap(chips.first { $0.kind == .day })
        XCTAssertEqual(day.spokenLabel, day.target.formatted(.dateTime.weekday(.wide)))
        XCTAssertNotEqual(day.spokenLabel, day.label)
        XCTAssertEqual(chips.first?.spokenLabel, "Now")
    }

    // MARK: The player

    private func banner(isPaused: Bool = false, behind: Int = 0) -> PlayerViewModel.StationBanner {
        PlayerViewModel.StationBanner(
            channelName: "Weather TV", channelDescription: nil, title: "Storms", detail: "S2E4 · Rain", isNew: true,
            startsAt: noon, endsAt: noon.addingTimeInterval(1500), nextTitle: "Heat", nextStartsAt: noon.addingTimeInterval(1500),
            isPaused: isPaused, minutesBehindLive: behind, spokenDetail: "Season 2, Episode 4, Rain"
        )
    }

    func testTheBannerIsOneSentenceAndAPauseOnlyThat() {
        let next = ClockTime.time(noon.addingTimeInterval(1500))
        let playing = "Weather TV, now airing Storms, Season 2, Episode 4, Rain, NEW, 25 minutes left, next: Heat, at \(next)"
        XCTAssertEqual(SpokenText.stationBanner(banner(), at: noon), playing)
        XCTAssertEqual(SpokenText.stationNews(banner(), at: noon), playing)
        XCTAssertEqual(SpokenText.stationNews(banner(isPaused: true, behind: 4), at: noon), "Paused, 4 min behind live")
    }

    func testTheBreakCardIsSaidOnceNotEverySecond() async throws {
        XCTAssertTrue(ScreenReader.isOn)
        let start = Date().addingTimeInterval(90)
        let card = PlayerViewModel.UpNext(
            logoURL: nil, channelName: "Weather TV", title: "Storms", detail: "S2E4 · Rain", startsAt: start,
            spokenDetail: "Season 2, Episode 4, Rain"
        )
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        self.window = window
        try await ScreenReader.present(UpNextCardView(card: card), in: window)
        // The limit only ends a hang.
        for _ in 0..<600 where said.isEmpty || ScreenReader.elements(in: window).isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        // Two ticks of the countdown.
        try await Task.sleep(for: .milliseconds(2200))

        let words = "Weather TV, next: Storms, Season 2, Episode 4, Rain, at \(ClockTime.time(start))"
        XCTAssertEqual(ScreenReader.elements(in: window).compactMap(\.accessibilityLabel), [words])
        XCTAssertEqual(said, [words])
    }

    // MARK: Contrast

    func testTheBadgesAndPickedChipsAreReadable() {
        for (name, text, fill) in [
            ("NEW", Color.white, BadgeColors.newProgramme),
            ("NOW, Jellyfin", ServerAccent.foreground(for: .jellyfin), ServerAccent.color(for: .jellyfin)),
            ("NOW, Plex", ServerAccent.foreground(for: .plex), ServerAccent.color(for: .plex))
        ] {
            let pair = [luminance(text), luminance(fill)].sorted()
            let ratio = (pair[1] + 0.05) / (pair[0] + 0.05)
            XCTAssertGreaterThanOrEqual(ratio, 4.5, "\(name): \(ratio)")
        }
    }

    private func luminance(_ color: Color) -> Double {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        UIColor(color).getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        func linear(_ channel: CGFloat) -> Double {
            channel <= 0.03928 ? Double(channel) / 12.92 : pow((Double(channel) + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }
}

/// A server with one channel for the guide on screen: "Lighthouse" is on,
/// "Harbour" follows in twenty minutes, "Beacon" an hour later, "Pier" after.
final class OneChannelServer: URLProtocol {
    static let host = "guide.stub"

    @MainActor static func start() async throws {
        UserDefaults.standard.set("http://\(host)", forKey: "serverURL")
        JellyfinClient.testURLProtocolClasses = [OneChannelServer.self]
        await JellyfinClient.shared.remakeSessionsForTesting()
        await JellyfinClient.shared.configure(
            serverURL: try XCTUnwrap(URL(string: "http://\(host)")), accessToken: "t", userId: "u1"
        )
    }

    @MainActor static func stop(savedServer: String?) async {
        JellyfinClient.testURLProtocolClasses = []
        await JellyfinClient.shared.clearCredentials()
        await JellyfinClient.shared.remakeSessionsForTesting()
        UserDefaults.standard.set(savedServer, forKey: "serverURL")
    }

    private static func guide() -> String {
        let now = Date()
        func utc(_ minutes: Double) -> String {
            now.addingTimeInterval(minutes * 60).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
        }
        func film(_ id: String, _ name: String, _ from: Double, _ to: Double, position: Int = 0) -> String {
            #"{"ItemId":"\#(id)","Name":"\#(name)","Type":"Movie","StartUtc":"\#(utc(from))","EndUtc":"\#(utc(to))","StartPositionSeconds":\#(position)}"#
        }
        let films = [film("i1", "Lighthouse", 0, 20, position: 600), film("i2", "Harbour", 20, 80), film("i3", "Beacon", 80, 140), film("i4", "Pier", 140, 200)]
        return #"[{"Id":"c1","Name":"Sea TV","Description":"Waves all day","Programs":[\#(films.joined(separator: ","))]}]"#
    }

    override static func canInit(with request: URLRequest) -> Bool { request.url?.host == host }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        let isGuide = url.path == "/VirtualChannels/Guide"
        guard let response = HTTPURLResponse(url: url, statusCode: isGuide ? 200 : 404, httpVersion: "HTTP/1.1", headerFields: nil) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data((isGuide ? Self.guide() : "").utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
