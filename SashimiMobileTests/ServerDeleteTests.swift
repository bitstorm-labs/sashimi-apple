import XCTest
@testable import SashimiMobile

/// Delete on a title's page, sent to the server (#1070). It reports success,
/// which closes the page, only when the title is really gone.
@MainActor
final class ServerDeleteTests: XCTestCase {
    private var savedServer: String?

    override func setUp() async throws {
        savedServer = UserDefaults.standard.string(forKey: "serverURL")
        DeleteStubServer.reset()
        JellyfinClient.testURLProtocolClasses = [DeleteStubServer.self]
        await JellyfinClient.shared.remakeSessionsForTesting()
        await JellyfinClient.shared.configure(
            serverURL: try XCTUnwrap(URL(string: "http://delete.stub")), accessToken: "t", userId: "u1"
        )
    }

    override func tearDown() async throws {
        JellyfinClient.testURLProtocolClasses = []
        await JellyfinClient.shared.clearCredentials()
        await JellyfinClient.shared.remakeSessionsForTesting()
        UserDefaults.standard.set(savedServer, forKey: "serverURL")
    }

    func testDeleteReportsSuccessWhenTheTitleIsGone() async throws {
        DeleteStubServer.status = 204
        let model = try model()

        let deleted = await model.deleteItem()

        XCTAssertTrue(deleted)
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(DeleteStubServer.deletes, ["/Items/movie"], "this title, once")
    }

    func testARefusedDeleteReportsFailureAndSaysSo() async throws {
        DeleteStubServer.status = 403
        let model = try model()

        let deleted = await model.deleteItem()

        XCTAssertFalse(deleted)
        XCTAssertNotNil(model.errorMessage)
    }

    private func model() throws -> DetailContentModel {
        let json = #"{"Id":"movie","Name":"Movie","Type":"Movie","CanDelete":true}"#
        return DetailContentModel(item: try JSONDecoder().decode(BaseItemDto.self, from: Data(json.utf8)))
    }
}

private final class DeleteStubServer: URLProtocol {
    nonisolated(unsafe) static var status = 204
    nonisolated(unsafe) private static var paths: [String] = []
    private static let lock = NSLock()

    static var deletes: [String] { lock.withLock { paths } }
    static func reset() { lock.withLock { paths = [] } }

    override static func canInit(with request: URLRequest) -> Bool { request.url?.host == "delete.stub" }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        let isDelete = request.httpMethod == "DELETE"
        if isDelete { Self.lock.withLock { Self.paths.append(url.path) } }
        if let response = HTTPURLResponse(
            url: url, statusCode: isDelete ? Self.status : 404, httpVersion: "HTTP/1.1", headerFields: nil
        ) {
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
