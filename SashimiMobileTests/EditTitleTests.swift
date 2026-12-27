@testable import SashimiMobile
import XCTest

/// #1232: what goes back to the server when an administrator edits a title.
final class TitleEditTests: XCTestCase {
    static let heat = #"""
    {"Id":"m1","Name":"Heat","Type":"Movie","ForcedSortName":"heat","Overview":"Cops.","Taglines":["First","Second"],
     "ProductionYear":1995,"PremiereDate":"1995-12-15T00:00:00.0000000Z","CommunityRating":7.9,"OfficialRating":"R",
     "Genres":["Crime"],"Tags":["la"],"Studios":[{"Name":"Regency","Id":"s1"},{"Name":"Warner","Id":"s2"}],
     "People":[{"Name":"Al Pacino","Id":"p1","Role":"Hanna","Type":"Actor","PrimaryImageTag":"t"},{"Name":"Michael Mann","Id":"p2","Type":"Director"}],
     "ProviderIds":{"Tmdb":"949","Imdb":"tt0113277","Other":"x"},"LockedFields":["Runtime","Name"],"LockData":false,
     "RunTimeTicks":102000000000,"CustomRating":null,"DisplayOrder":"","AspectRatio":2.39,"DateCreated":"2020-01-01T10:11:12.1234567Z",
     "MediaSources":[{"Id":"m1"}],"MediaStreams":[],"Chapters":[],"Trickplay":{},"UserData":{"Played":true}}
    """#

    private func item(_ json: String = heat) throws -> [String: JSONValue] {
        try JSONDecoder().decode([String: JSONValue].self, from: Data(json.utf8))
    }

    /// What `change` alters in what is sent for `current` (else the title as it was loaded).
    private func changes(to current: String? = nil, _ change: (inout TitleEdit) -> Void) throws -> [String: JSONValue] {
        let before = TitleEdit(try item())
        var edit = before
        change(&edit)
        let now = try item(current ?? Self.heat)
        let sent = edit.applied(to: now, since: before)
        XCTAssertEqual(Set(now.keys).subtracting(sent.keys), ["MediaSources", "MediaStreams", "Chapters", "Trickplay", "UserData"])
        return sent.filter { now[$0.key] != $0.value }
    }

    private func check(
        _ expected: [String: JSONValue], to current: String? = nil, line: UInt = #line, _ change: (inout TitleEdit) -> Void
    ) throws {
        XCTAssertEqual(try changes(to: current, change), expected, line: line)
    }

    func testAllThatIsNotChangedGoesBackAsItCame() throws {
        try check([:]) { _ in }
        // Also through the encoder.
        let whole = try item()
        XCTAssertEqual(try JSONDecoder().decode([String: JSONValue].self, from: JSONEncoder().encode(whole)), whole)
    }

    func testEachFieldIsSentUnderItsOwnName() throws {
        try check(["Name": .string("Heat 2")]) { $0.name = " Heat 2 " }
        try check(["ForcedSortName": .string("")]) { $0.sortName = "" }
        try check(["OriginalTitle": .string("Hitze")]) { $0.originalTitle = "Hitze" }
        try check(["Overview": .string("Robbers.")]) { $0.overview = "Robbers." }
        try check(["ProductionYear": .integer(1996)]) { $0.year = "1996" }
        try check(["ProductionYear": .null]) { $0.year = "" }
        try check(["PremiereDate": .string("1996-02-01T00:00:00.0000000Z")]) { $0.premiereDate = "1996-02-01" }
        try check(["PremiereDate": .null]) { $0.premiereDate = "" }
        try check(["CommunityRating": .number(8.5)]) { $0.communityRating = "8,5" }
        try check(["CommunityRating": .null]) { $0.communityRating = "" }
        try check(["OfficialRating": .string("PG")]) { $0.officialRating = "PG" }
        try check(["Genres": .strings(["Crime", "Drama"])]) { $0.genres.append("Drama") }
        try check(["Tags": .array([])]) { $0.tags = [] }
        try check(["LockData": .bool(true)]) { $0.isLocked = true }
    }

    /// What the page doesn't show of a field it does show stays too.
    func testTheUnseenPartsOfAFieldStay() throws {
        try check(["Taglines": .strings(["New", "Second"])]) { $0.tagline = "New" }
        try check(["Taglines": .strings(["Second"])]) { $0.tagline = "" }
        try check(["Studios": .array([
            .object(["Name": .string("Warner"), "Id": .string("s2")]), .object(["Name": .string("A24")])
        ])]) { $0.studios = ["Warner", "A24"] }
        try check(["People": .array([
            .object(["Name": .string("Al Pacino"), "Id": .string("p1"), "Role": .string("Hanna"), "Type": .string("Actor"), "PrimaryImageTag": .string("t")]),
            .object(["Name": .string("M. Mann"), "Id": .string("p2"), "Type": .string("Director")])
        ])]) { $0.people[1].name = "M. Mann" }
        try check(["ProviderIds": .object([
            "Tmdb": .string("1"), "Other": .string("x")
        ])]) { $0.providerIDs["Tmdb"] = "1"; $0.providerIDs["Imdb"] = "" }
        try check(["LockedFields": .strings(["Runtime", "Overview"])]) { $0.toggleLock(.overview); $0.toggleLock(.name) }
    }

    /// Changed on the server while the page was open: kept, unless it is the
    /// very thing that was changed here.
    func testWhatChangedOnTheServerMeanwhileStays() throws {
        let now = Self.heat.replacingOccurrences(of: "Cops.", with: "Theirs.")
            .replacingOccurrences(of: #""Other":"x""#, with: #""Other":"x","Tvdb":"5""#)
            .replacingOccurrences(of: #"["Runtime","Name"]"#, with: #"["Runtime","Name","Tags"]"#)
        try check(["Name": .string("Mine")], to: now) { $0.name = "Mine" }
        try check(["Overview": .string("Mine.")], to: now) { $0.overview = "Mine." }
        XCTAssertEqual(try changes(to: now) { $0.providerIDs["Tmdb"] = "1" }["ProviderIds"]?.fields["Tvdb"], .string("5"))
        XCTAssertEqual(try changes(to: now) { $0.toggleLock(.overview) }["LockedFields"], .strings(["Runtime", "Name", "Tags", "Overview"]))
    }

    /// The server can't do without these three.
    func testMissingListsAreSentEmpty() throws {
        let bare = try item(#"{"Id":"m1","Name":"Heat","Tags":null}"#)
        let sent = TitleEdit(bare).applied(to: bare, since: TitleEdit(bare))
        XCTAssertEqual(sent, ["Id": .string("m1"), "Name": .string("Heat"), "Genres": .array([]), "Tags": .array([]), "ProviderIds": .object([:])])
    }

    func testWhatCanBeSaved() throws {
        func isValid(_ change: (inout TitleEdit) -> Void) throws -> Bool {
            var edit = TitleEdit(try item())
            change(&edit)
            return edit.isValid
        }
        XCTAssertTrue(try isValid { _ in })
        XCTAssertTrue(try isValid { $0.year = ""; $0.communityRating = "10" })
        XCTAssertFalse(try isValid { $0.name = "  " })
        for year in ["95", "19955", "abcd"] { XCTAssertFalse(try isValid { $0.year = year }, year) }
        for rating in ["11", "-1", "nan", "good"] { XCTAssertFalse(try isValid { $0.communityRating = rating }, rating) }
    }

    func testAPremiereDateIsTheSameDayEverywhere() throws {
        let day = try XCTUnwrap(EditedDay.date("1995-12-15"))
        XCTAssertEqual(EditedDay.text(day), "1995-12-15")
        XCTAssertNil(EditedDay.date("-01-01"))
        XCTAssertNil(EditedDay.date("1995-13-01"))
    }
}

/// The two pages against a server that answers.
@MainActor
final class EditTitlePagesTests: XCTestCase {
    private var isHere = true
    private var refusals = 0
    private var changed: [String] = []
    private var observer: (any NSObjectProtocol)?
    private let load = "/Users/u1/Items/m1"
    private let images = "/Items/m1/Images"

    override func setUp() async throws {
        try await super.setUp()
        JellyfinRouteStub.reset()
        JellyfinClient.testURLProtocolClasses = [JellyfinRouteStub.self]
        isHere = true
        refusals = 0
        changed = []
        observer = NotificationCenter.default.addObserver(forName: .sashimiTitleDidChange, object: nil, queue: nil) { [weak self] note in
            MainActor.assumeIsolated { self?.changed.append(note.object as? String ?? "") }
        }
    }

    override func tearDown() async throws {
        observer.map(NotificationCenter.default.removeObserver)
        JellyfinClient.testURLProtocolClasses = []
        JellyfinRouteStub.reset()
        try await super.tearDown()
    }

    private func editing() throws -> TitleEditing {
        let client = JellyfinClient(serverURL: try XCTUnwrap(URL(string: "https://edit.stub.test")), accessToken: "t", userId: "u1")
        return TitleEditing(client: client, serverID: "s1", isStillHere: { self.isHere }, wasRefused: { self.refusals += 1 })
    }

    private func sent(_ method: String, _ path: String) -> [JellyfinRouteStub.Recorded] {
        JellyfinRouteStub.requests(method, path, host: "edit.stub.test")
    }

    // MARK: - Edit Metadata

    private func metadata() async throws -> EditMetadataModel {
        JellyfinRouteStub.routes["GET \(load)"] = (200, TitleEditTests.heat)
        JellyfinRouteStub.routes["POST /Items/m1"] = (204, "")
        let model = EditMetadataModel(itemID: "m1", editing: try editing())
        await model.load()
        XCTAssertEqual(model.edit?.name, "Heat")
        return model
    }

    func testSavingSendsTheTitleAsItIsNowWithTheChange() async throws {
        let model = try await metadata()
        XCTAssertFalse(model.canSave)
        XCTAssertNil(model.save())
        model.edit?.name = "Heat 2"
        model.typed[.genres] = " Drama "
        // Somebody else changed it meanwhile.
        JellyfinRouteStub.routes["GET \(load)"] = (200, TitleEditTests.heat.replacingOccurrences(of: "Cops.", with: "Theirs."))
        await model.save()?.value
        let body = try XCTUnwrap(sent("POST", "/Items/m1").first?.body)
        let item = try JSONDecoder().decode([String: JSONValue].self, from: body)
        XCTAssertEqual(item["Name"], .string("Heat 2"))
        XCTAssertEqual(item["Overview"], .string("Theirs."))
        XCTAssertEqual(item["Genres"], .strings(["Crime", "Drama"]))
        XCTAssertEqual(item["RunTimeTicks"], .integer(102_000_000_000))
        XCTAssertNil(item["UserData"])
        XCTAssertTrue(model.isDone)
        XCTAssertEqual(changed, ["m1"])
    }

    func testOnlyOneSaveAtATime() async throws {
        let model = try await metadata()
        model.edit?.name = "Heat 2"
        let first = model.save()
        XCTAssertTrue(model.isSaving)
        XCTAssertNil(model.save())
        await first?.value
        XCTAssertEqual(sent("POST", "/Items/m1").count, 1)
    }

    func testAFailedSaveKeepsWhatWasTyped() async throws {
        let model = try await metadata()
        model.edit?.name = "Heat 2"
        JellyfinRouteStub.routes["POST /Items/m1"] = (500, "")
        await model.save()?.value
        XCTAssertNotNil(model.saveFailure)
        XCTAssertEqual(model.edit?.name, "Heat 2")
        XCTAssertFalse(model.isDone)
        XCTAssertTrue(model.canSave)
        XCTAssertEqual(refusals, 0)
        XCTAssertEqual(changed, [])

        JellyfinRouteStub.routes["POST /Items/m1"] = (403, "")
        await model.save()?.value
        XCTAssertEqual(refusals, 1)
    }

    func testNothingIsSavedForSomebodyElse() async throws {
        let model = try await metadata()
        model.edit?.name = "Heat 2"
        JellyfinRouteStub.delays["GET \(load)"] = 0.3
        let save = model.save()
        // Signs in while the title is asked for again.
        try await Task.sleep(for: .milliseconds(50))
        isHere = false
        await save?.value
        XCTAssertEqual(sent("POST", "/Items/m1").count, 0)
        XCTAssertTrue(model.isDone)
    }

    func testAWordIsAddedOnce() async throws {
        let model = try await metadata()
        model.typed[.genres] = "crime"
        model.addTyped(.genres)
        XCTAssertEqual(model.edit?.genres, ["Crime"])
        XCTAssertNil(model.typed[.genres])
        XCTAssertFalse(model.isChanged)

        model.typed[.genres] = "Crime"
        XCTAssertNil(model.save(), "nothing to save")
        XCTAssertTrue(model.isDone)
    }

    // MARK: - Edit Artwork

    private static let two = """
    [{"ImageType":"Primary","ImageTag":"p"},{"ImageType":"Backdrop","ImageIndex":0,"ImageTag":"a"},{"ImageType":"Backdrop","ImageIndex":1,"ImageTag":"b"}]
    """

    private func artwork() async throws -> EditArtworkModel {
        JellyfinRouteStub.routes["GET \(images)"] = (200, Self.two)
        let model = EditArtworkModel(itemID: "m1", editing: try editing())
        await model.load()
        XCTAssertEqual(model.images?.count, 3)
        return model
    }

    func testAPictureIsDeletedWhereItIsNow() async throws {
        let model = try await artwork()
        let second = try XCTUnwrap(model.images?.last)
        // The first backdrop is gone: the second has moved up.
        JellyfinRouteStub.routes["GET \(images)"] = (200, #"[{"ImageType":"Backdrop","ImageIndex":0,"ImageTag":"b"}]"#)
        JellyfinRouteStub.routes["DELETE \(images)/Backdrop/0"] = (204, "")
        await model.delete(second)?.value
        XCTAssertEqual(sent("DELETE", "\(images)/Backdrop/0").count, 1)
        XCTAssertNil(model.failure)
        XCTAssertEqual(changed, ["m1"])
    }

    func testAPictureThatIsGoneIsNotDeletedAgain() async throws {
        let model = try await artwork()
        let second = try XCTUnwrap(model.images?.last)
        JellyfinRouteStub.routes["GET \(images)"] = (200, #"[{"ImageType":"Backdrop","ImageIndex":0,"ImageTag":"a"}]"#)
        await model.delete(second)?.value
        XCTAssertFalse(JellyfinRouteStub.requests(host: "edit.stub.test").contains { $0.method == "DELETE" })
        XCTAssertEqual(model.images?.count, 1)
    }

    /// A lost answer doesn't say it wasn't done: asked once, then looked at.
    func testALostAnswerIsNotTriedAgain() async throws {
        let model = try await artwork()
        let second = try XCTUnwrap(model.images?.last)
        JellyfinRouteStub.transportFailures = ["DELETE \(images)/Backdrop/1", "POST /Items/m1/RemoteImages/Download"]
        await model.delete(second)?.value
        XCTAssertEqual(sent("DELETE", "\(images)/Backdrop/1").count, 1)
        XCTAssertNotNil(model.failure)
        XCTAssertEqual(sent("GET", images).count, 3, "at first, before the change and after it")

        await model.use(offer("https://image.example/a.jpg"), as: .backdrop)?.value
        XCTAssertEqual(sent("POST", "/Items/m1/RemoteImages/Download").count, 1)
        XCTAssertNotNil(model.failure)
    }

    private func offer(_ url: String?) -> OfferedArtwork {
        OfferedArtwork(url: url, thumbnailUrl: nil, provider: "P", width: nil, height: nil, language: nil)
    }

    func testAnOfferedPictureIsPutInOnce() async throws {
        let model = try await artwork()
        JellyfinRouteStub.routes["GET /Items/m1/RemoteImages"] =
            (200, #"{"Images":[{"Url":"https://image.example/a+b.jpg?x=1&y=2","ProviderName":"P"},{"ProviderName":"no address"}]}"#)
        JellyfinRouteStub.routes["POST /Items/m1/RemoteImages/Download"] = (204, "")
        await model.choose(.thumbnail, allLanguages: true).value
        let asked = try XCTUnwrap(sent("GET", "/Items/m1/RemoteImages").first)
        XCTAssertEqual(asked.query, ["type": "Thumb", "includeAllLanguages": "true"])
        let found = try XCTUnwrap(model.offers?.found)
        XCTAssertEqual(found.count, 1, "one without an address can't be used")

        let first = model.use(found[0], as: .thumbnail)
        XCTAssertTrue(model.isBusy)
        XCTAssertNil(model.use(found[0], as: .thumbnail), "one change at a time")
        XCTAssertNil(model.delete(TitleArtwork(type: "Primary", index: nil, tag: "p")))
        await first?.value
        let used = sent("POST", "/Items/m1/RemoteImages/Download")
        XCTAssertEqual(used.map(\.query), [["type": "Thumb", "imageUrl": "https://image.example/a+b.jpg?x=1&y=2"]])
        XCTAssertTrue(used[0].url.contains("a%2Bb.jpg"), used[0].url)
        XCTAssertNil(model.offers, "back to the title's pictures")
        XCTAssertFalse(model.isBusy)
    }

    func testTheLatestChoiceWins() async throws {
        let model = try await artwork()
        JellyfinRouteStub.routes["GET /Items/m1/RemoteImages"] = (200, #"{"Images":[{"Url":"https://image.example/a.jpg"}]}"#)
        JellyfinRouteStub.delays["GET /Items/m1/RemoteImages"] = 0.2
        let posters = model.choose(.poster)
        let logos = model.choose(.logo)
        await posters.value
        XCTAssertEqual(model.offers?.kind, .logo)
        await logos.value
        XCTAssertEqual(model.offers?.found?.count, 1)
        XCTAssertNil(model.offers?.failure)
    }

    func testNoPictureIsChangedForSomebodyElse() async throws {
        let model = try await artwork()
        isHere = false
        await model.use(offer("https://image.example/a.jpg"), as: .poster)?.value
        XCTAssertTrue(model.isOver)
        XCTAssertEqual(sent("POST", "/Items/m1/RemoteImages/Download").count, 0)
        XCTAssertNil(model.failure)
    }

    func testEachBackdropHasItsOwnPicture() async throws {
        let model = try await artwork()
        let paths = try XCTUnwrap(model.images).map { model.imageURL($0, maxWidth: 100)?.path }
        XCTAssertEqual(paths, ["\(images)/Primary", "\(images)/Backdrop", "\(images)/Backdrop/1"])
    }

    // MARK: - After a change

    func testPagesShowTheChangedTitle() async throws {
        let client = FakeMediaServerClient(kind: .jellyfin)
        let show = try JSONDecoder().decode(BaseItemDto.self, from: Data(#"{"Id":"show","Name":"Old","Type":"Series"}"#.utf8))
        let renamed = try JSONDecoder().decode(BaseItemDto.self, from: Data(#"{"Id":"show","Name":"New","Type":"Series"}"#.utf8))
        await client.configure { $0.items = ["show": renamed] }
        let page = DetailContentModel(item: show, client: client, isOnline: { true })
        await page.titleDidChange(id: "other")
        XCTAssertEqual(page.item.name, "Old")
        await page.titleDidChange(id: "show")
        XCTAssertEqual(page.item.name, "New")
    }

    /// Only for administrators of the server the title is on.
    func testNobodyElseGetsAPage() {
        let session = SessionManager.shared
        XCTAssertFalse(session.isAdministrator, "tests run signed out")
        XCTAssertNil(TitleEditing(serverID: nil))
    }
}
