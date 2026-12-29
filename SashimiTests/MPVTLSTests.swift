import XCTest
@testable import Sashimi

/// mpv's own https connections verify the server (mpv's default is
/// tls-verify=no). The CA file is the host's system trust anchor; a host
/// without one gets an empty CA file, so its load fails and the play falls
/// back to AVPlayer instead of trusting any certificate.
@MainActor
final class MPVTLSTests: XCTestCase {
    private func value(_ name: String, in properties: [(String, String)]) -> String? {
        properties.first { $0.0 == name }?.1
    }

    func testVerificationIsAlwaysOn() {
        let withCA = MPVTLS.properties(caFile: "/tmp/ca.pem")
        XCTAssertEqual(value("tls-verify", in: withCA), "yes")
        XCTAssertEqual(value("tls-ca-file", in: withCA), "/tmp/ca.pem")

        let without = MPVTLS.properties(caFile: nil)
        XCTAssertEqual(value("tls-verify", in: without), "yes", "no anchor never means no verification")
        XCTAssertEqual(value("tls-ca-file", in: without), "", "the last load's CA file is cleared")
    }

    func testPEMWrapsTheDERInBase64Lines() {
        let der = Data((0..<100).map { UInt8($0) })
        let pem = MPVTLS.pem(der: der)
        XCTAssertTrue(pem.hasPrefix("-----BEGIN CERTIFICATE-----\n"))
        XCTAssertTrue(pem.hasSuffix("\n-----END CERTIFICATE-----\n"))
        let body = pem.split(separator: "\n").dropFirst().dropLast().joined()
        XCTAssertEqual(Data(base64Encoded: body), der)
        XCTAssertTrue(pem.split(separator: "\n").allSatisfy { $0.count <= 64 || $0.hasPrefix("-----") })
    }

    func testPlainHttpGetsNoCAFile() async throws {
        let file = await MPVTLS.caFile(for: try XCTUnwrap(URL(string: "http://192.168.1.5:8096/Videos/1/stream")))
        XCTAssertNil(file)
    }

    /// A host the system can't vouch for (here: unreachable) gets no CA
    /// file, so mpv refuses it and the play falls back to AVPlayer.
    func testAHostWithNoTrustedAnchorGetsNoCAFile() async throws {
        let file = await MPVTLS.caFile(for: try XCTUnwrap(URL(string: "https://unreachable.invalid/stream")))
        XCTAssertNil(file, "an unverifiable host gets no CA file, so mpv refuses it")
    }
}
