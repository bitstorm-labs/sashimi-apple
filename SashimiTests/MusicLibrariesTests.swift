import XCTest
@testable import Sashimi

/// Music libraries aren't listed: the app has no music player (#1163).
@MainActor
final class MusicLibrariesTests: XCTestCase {
    private let suite = "MusicLibrariesTests"

    override func tearDown() {
        JellyfinClient.testURLProtocolClasses = []
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    /// A Jellyfin client whose server has these libraries, by type.
    private func client(_ types: [String?]) throws -> JellyfinClient {
        let views = types.map { type in
            #"{"Id":"\#(type ?? "mixed")","Name":"L"\#(type.map { #","CollectionType":"\#($0)""# } ?? "")}"#
        }
        JellyfinRouteStub.reset()
        JellyfinClient.testURLProtocolClasses = [JellyfinRouteStub.self]
        JellyfinRouteStub.routes["GET /Users/u1/Views"] = (200, #"{"Items":[\#(views.joined(separator: ","))]}"#)
        return JellyfinClient(serverURL: try XCTUnwrap(URL(string: "http://stub.local")), accessToken: "token", userId: "u1")
    }

    private func item(_ type: String, id: String, collectionType: String? = nil) throws -> BaseItemDto {
        let library = collectionType.map { #","CollectionType":"\#($0)""# } ?? ""
        return try JSONDecoder().decode(BaseItemDto.self, from: Data(#"{"Id":"\#(id)","Name":"N","Type":"\#(type)"\#(library)}"#.utf8))
    }

    /// Every menu, Home, Settings and links ask for the libraries here.
    func testOnlyMusicIsLeftOut() async throws {
        let types = ["movies", "music", "tvshows", nil, "homevideos", "musicvideos", "boxsets", "playlists"]
        let listed = try await client(types).getLibraryViews().map(\.id)
        XCTAssertEqual(listed, ["movies", "tvshows", "mixed", "homevideos", "musicvideos", "boxsets", "playlists"])
    }

    /// A saved order with Music in it: the rest keep their order, and the
    /// saved entry stays, even after the user changes something.
    func testASavedMusicRowLeavesTheOrderAlone() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let seed = HomeScreenSettings(defaults: defaults)
        seed.rowConfigs = [
            .library(id: "tvshows", name: "TV"), .library(id: "music", name: "Music"),
            .builtIn(.channels), .library(id: "movies", name: "Movies"),
            .builtIn(.hero), .builtIn(.continueWatching), .builtIn(.requests)
        ]
        let saved = seed.rowConfigs.map(\.id)
        seed.saveSettings()

        let settings = HomeScreenSettings(defaults: defaults)
        settings.updateWithLibraries(try await client(["movies", "tvshows", "music"]).getLibraryViews())
        XCTAssertEqual(settings.rowConfigs.map(\.id), saved.filter { $0 != "library_music" })

        settings.toggleVisibility(for: settings.rowConfigs[0])
        XCTAssertEqual(HomeScreenSettings(defaults: defaults).rowConfigs.map(\.id), saved)
    }

    // MARK: Links

    func testALinkToMusicSaysThereIsNoPlayer() async throws {
        let client = try client(["movies", "music"])
        for (type, id, collectionType) in [("CollectionFolder", "music", "music"), ("MusicAlbum", "album", nil)] {
            for action in [DeepLink.Action.play, .item] {
                let destination = await DeepLinkDestination.resolve(action, item: try item(type, id: id, collectionType: collectionType), serverID: nil) {
                    try await client.getLibraryViews()
                }
                XCTAssertEqual(destination, .notice(DeepLinkDestination.noMusicMessage), type)
            }
        }
        let movies = await DeepLinkDestination.resolve(.item, item: try item("CollectionFolder", id: "movies"), serverID: nil) {
            try await client.getLibraryViews()
        }
        guard case .library(let library) = movies else { return XCTFail("expected the grid") }
        XCTAssertEqual(library.id, "movies")
    }

    /// The user can hide any library in Jellyfin; it isn't in the list either.
    func testALinkToAHiddenLibraryOpensWhatIsInIt() async throws {
        let client = try client(["movies"])
        for collectionType in ["tvshows", nil] {
            let hidden = try item("CollectionFolder", id: "hidden", collectionType: collectionType)
            let destination = await DeepLinkDestination.resolve(.item, item: hidden, serverID: nil) {
                try await client.getLibraryViews()
            }
            XCTAssertEqual(destination, .detail(hidden), collectionType ?? "no type")
        }
    }
}
