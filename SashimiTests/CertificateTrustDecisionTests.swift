import XCTest
@testable import Sashimi

/// The TLS policy (`CertificateValidationDelegate.decide`). An exception the
/// viewer grants a host ("allow self-signed", "allow expired", "trusted
/// host") accepts only the certificate that host first presented, never any
/// certificate at all.
final class CertificateTrustDecisionTests: XCTestCase {
    private typealias Facts = CertificateValidationDelegate.TrustFacts

    private func decide(_ facts: Facts) -> CertificateValidationDelegate.TrustDecision {
        CertificateValidationDelegate.decide(facts)
    }

    func testASelfSignedAllowancePinsTheFirstCertificateAndRefusesAnother() {
        var facts = Facts(failure: .untrustedRoot, fingerprint: "aaa", selfSignedAllowed: true)
        XCTAssertEqual(decide(facts), .pinAndAccept("aaa"), "first use pins the server's own certificate")

        facts.pinned = "aaa"
        XCTAssertEqual(decide(facts), .accept)

        facts.fingerprint = "evil"
        XCTAssertEqual(decide(facts), .reject, "someone else's self-signed certificate for the same host")
    }

    func testAnExpiredAllowanceIsPinnedToo() {
        XCTAssertEqual(decide(Facts(failure: .expired, fingerprint: "bbb", expiredAllowed: true)), .pinAndAccept("bbb"))
        XCTAssertEqual(decide(Facts(failure: .expired, fingerprint: "evil", expiredAllowed: true, pinned: "bbb")), .reject)
    }

    func testWithoutAnExceptionAnUntrustedCertificateIsRefused() {
        XCTAssertEqual(decide(Facts(failure: .untrustedRoot, fingerprint: "aaa")), .reject)
        XCTAssertEqual(decide(Facts(failure: .expired, fingerprint: "aaa", selfSignedAllowed: true)), .reject,
                       "a self-signed allowance doesn't cover an expired certificate")
        XCTAssertEqual(decide(Facts(failure: .other, fingerprint: "aaa", selfSignedAllowed: true, expiredAllowed: true)), .reject)
        XCTAssertEqual(decide(Facts(failure: .untrustedRoot, fingerprint: nil, selfSignedAllowed: true)), .reject,
                       "a leaf that can't be read can't be pinned")
    }

    func testATrustedHostStaysPinnedForAnyFailure() {
        XCTAssertEqual(decide(Facts(failure: .other, fingerprint: "ccc", hostTrusted: true)), .pinAndAccept("ccc"))
        XCTAssertEqual(decide(Facts(failure: .other, fingerprint: "ccc", hostTrusted: true, pinned: "ccc")), .accept)
        XCTAssertEqual(decide(Facts(failure: .untrustedRoot, fingerprint: "evil", hostTrusted: true, pinned: "ccc")), .reject)
    }

    /// A pinned host that moved to a CA-issued certificate (renewed every
    /// couple of months) keeps working; the pin follows the valid leaf.
    func testACertificateTheSystemTrustsIsAcceptedAndRepinned() {
        XCTAssertEqual(decide(Facts(systemTrusted: true, fingerprint: "ca")), .accept)
        XCTAssertEqual(decide(Facts(systemTrusted: true, fingerprint: "ca", hostTrusted: true, pinned: "ca")), .accept)
        XCTAssertEqual(decide(Facts(systemTrusted: true, fingerprint: "renewed", hostTrusted: true, pinned: "old")),
                       .pinAndAccept("renewed"))
    }

    func testFailureCodesAreClassified() {
        func error(_ status: OSStatus) -> CFError {
            CFErrorCreate(nil, NSOSStatusErrorDomain as CFString, CFIndex(status), nil)
        }
        XCTAssertEqual(CertificateValidationDelegate.failure(of: error(errSecNotTrusted)), .untrustedRoot)
        XCTAssertEqual(CertificateValidationDelegate.failure(of: error(errSecCreateChainFailed)), .untrustedRoot)
        XCTAssertEqual(CertificateValidationDelegate.failure(of: error(errSecCertificateExpired)), .expired)
        XCTAssertEqual(CertificateValidationDelegate.failure(of: error(errSecHostNameMismatch)), .other)
        XCTAssertEqual(CertificateValidationDelegate.failure(of: nil), .other)
    }

    /// Turning the last exception off forgets the pin, so turning it on again
    /// accepts the server's renewed certificate; another exception keeps it.
    @MainActor
    func testThePinGoesWithTheLastException() {
        let settings = CertificateTrustSettings.shared
        let defaults = UserDefaults.standard
        let host = "pin.revoke.test"
        let originalPins = defaults.dictionary(forKey: CertificateTrustKeys.fingerprints)
        defer {
            settings.setSelfSignedAllowed(false, host: host)
            settings.setExpiredAllowed(false, host: host)
            if let originalPins { defaults.set(originalPins, forKey: CertificateTrustKeys.fingerprints) }
        }
        func pin() -> String? {
            (defaults.dictionary(forKey: CertificateTrustKeys.fingerprints) as? [String: String])?[host]
        }

        settings.setSelfSignedAllowed(true, host: host)
        settings.setExpiredAllowed(true, host: host)
        var pins = (defaults.dictionary(forKey: CertificateTrustKeys.fingerprints) as? [String: String]) ?? [:]
        pins[host] = "aaa"
        defaults.set(pins, forKey: CertificateTrustKeys.fingerprints)

        settings.setExpiredAllowed(false, host: host)
        XCTAssertEqual(pin(), "aaa", "the self-signed allowance still uses it")

        settings.setSelfSignedAllowed(false, host: host)
        XCTAssertNil(pin())
    }
}
