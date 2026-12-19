import XCTest
@testable import Sashimi

/// A token header must not follow a redirect to another server: artwork
/// (`SashimiImagePipeline`) and mpv's subtitle files (`EngineSubtitleFiles`).
final class CredentialRedirectTests: XCTestCase {
    private func url(_ string: String) throws -> URL {
        try XCTUnwrap(URL(string: string))
    }

    private func credentialed(_ target: URL) -> URLRequest {
        var request = URLRequest(url: target)
        request.setValue("jellyfin-token", forHTTPHeaderField: "X-Emby-Token")
        request.setValue("plex-token", forHTTPHeaderField: "X-Plex-Token")
        request.setValue("MediaBrowser Token=\"t\"", forHTTPHeaderField: "Authorization")
        request.setValue("image/*", forHTTPHeaderField: "Accept")
        return request
    }

    private func assertStripped(_ request: URLRequest, file: StaticString = #filePath, line: UInt = #line) {
        for header in ["X-Emby-Token", "X-Plex-Token", "Authorization"] {
            XCTAssertNil(request.value(forHTTPHeaderField: header), header, file: file, line: line)
        }
        XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "image/*", "other headers stay", file: file, line: line)
    }

    func testSameServerKeepsTheCredential() throws {
        let original = try url("https://media.example.test:8920/Items/1/Images/Primary")
        let next = credentialed(try url("https://MEDIA.example.test:8920/Items/1/Images/Primary?tag=2"))
        let kept = CredentialRedirectPolicy.redirected(next, from: original)
        XCTAssertEqual(kept.value(forHTTPHeaderField: "X-Emby-Token"), "jellyfin-token")
        XCTAssertEqual(kept.value(forHTTPHeaderField: "Authorization"), "MediaBrowser Token=\"t\"")
    }

    func testDefaultPortCountsAsTheSameServer() throws {
        let original = try url("https://media.example.test/Items/1")
        let next = credentialed(try url("https://media.example.test:443/Items/2"))
        XCTAssertEqual(CredentialRedirectPolicy.redirected(next, from: original)
            .value(forHTTPHeaderField: "X-Emby-Token"), "jellyfin-token")
    }

    /// A plain address that redirects to the same host's TLS port (Jellyfin's
    /// "require https") keeps working.
    func testUpgradeToHttpsOnTheSameHostKeepsTheCredential() throws {
        let original = try url("http://media.example.test:8096/Items/1")
        let next = credentialed(try url("https://media.example.test:8920/Items/1"))
        XCTAssertEqual(CredentialRedirectPolicy.redirected(next, from: original)
            .value(forHTTPHeaderField: "X-Emby-Token"), "jellyfin-token")
    }

    func testAnotherHostLosesTheCredential() throws {
        let original = try url("https://media.example.test/Items/1/Images/Primary")
        assertStripped(CredentialRedirectPolicy.redirected(
            credentialed(try url("https://cdn.elsewhere.test/poster.jpg")), from: original
        ))
        // A subdomain is another server too.
        assertStripped(CredentialRedirectPolicy.redirected(
            credentialed(try url("https://images.media.example.test/poster.jpg")), from: original
        ))
    }

    func testDowngradeAndOtherPortLoseTheCredential() throws {
        let original = try url("https://media.example.test/Items/1")
        assertStripped(CredentialRedirectPolicy.redirected(
            credentialed(try url("http://media.example.test/Items/1")), from: original
        ))
        assertStripped(CredentialRedirectPolicy.redirected(
            credentialed(try url("https://media.example.test:9443/Items/1")), from: original
        ))
    }

    func testUnknownOriginalLosesTheCredential() throws {
        assertStripped(CredentialRedirectPolicy.redirected(
            credentialed(try url("https://media.example.test/Items/1")), from: nil
        ))
    }

    /// The delegate the image pipeline's loader actually uses applies the
    /// policy, measured against the task's first request.
    func testImagePipelineDelegateStripsCrossServerRedirects() throws {
        let original = try url("https://media.example.test/Items/1/Images/Primary")
        let task = URLSession(configuration: .ephemeral).dataTask(with: credentialed(original))
        let response = try XCTUnwrap(HTTPURLResponse(url: original, statusCode: 302, httpVersion: nil, headerFields: nil))
        var delivered: URLRequest??
        SashimiImagePipeline.sessionDelegate.urlSession(
            URLSession.shared, task: task, willPerformHTTPRedirection: response,
            newRequest: credentialed(try url("https://tracker.elsewhere.test/pixel.gif"))
        ) { delivered = $0 }
        let request = try XCTUnwrap(try XCTUnwrap(delivered))
        assertStripped(request)
        XCTAssertEqual(request.url?.host, "tracker.elsewhere.test", "the redirect itself still happens")

        var sameServer: URLRequest??
        SashimiImagePipeline.sessionDelegate.urlSession(
            URLSession.shared, task: task, willPerformHTTPRedirection: response,
            newRequest: credentialed(try url("https://media.example.test/Items/1/Images/Primary?tag=9"))
        ) { sameServer = $0 }
        XCTAssertEqual(try XCTUnwrap(try XCTUnwrap(sameServer)).value(forHTTPHeaderField: "X-Emby-Token"), "jellyfin-token")
        task.cancel()
    }

    func testSubtitleFileNameKeepsOnlyASafeExtension() throws {
        XCTAssertTrue(EngineSubtitleFiles.fileName(for: try url("https://s.test/Videos/1/1/Subtitles/3/Stream.vtt")).hasSuffix(".vtt"))
        let plex = EngineSubtitleFiles.fileName(for: try url("https://s.test/library/streams/42"))
        XCTAssertFalse(plex.contains("."), plex)
        let odd = EngineSubtitleFiles.fileName(for: try url("https://s.test/a/b.%2E%2Fx"))
        XCTAssertFalse(odd.contains("/"), odd)
        XCTAssertNotEqual(EngineSubtitleFiles.fileName(for: nil), EngineSubtitleFiles.fileName(for: nil))
    }
}
