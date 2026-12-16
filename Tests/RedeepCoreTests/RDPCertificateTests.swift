import XCTest
@testable import RedeepCore

final class RDPCertificateTests: XCTestCase {
    private func info(flags: UInt32 = 0, previous: RDPCertificateInfo.Previous? = nil) -> RDPCertificateInfo {
        RDPCertificateInfo(
            host: "host", port: 3389, commonName: "host",
            subject: "CN = host", issuer: "CN = host", fingerprint: "aa:bb",
            flags: flags, previous: previous
        )
    }

    func testDecisionValuesMatchFreeRDP() {
        XCTAssertEqual(RDPCertificateDecision.reject.rawValue, 0)
        XCTAssertEqual(RDPCertificateDecision.trustAlways.rawValue, 1)
        XCTAssertEqual(RDPCertificateDecision.trustOnce.rawValue, 2)
    }

    func testFlags() {
        XCTAssertFalse(info().hasChanged)
        XCTAssertFalse(info().nameMismatch)
        XCTAssertTrue(info(flags: 0x40).hasChanged)
        XCTAssertTrue(info(flags: 0x80).nameMismatch)
        XCTAssertTrue(info(flags: 0x20).isGateway)
        XCTAssertTrue(info(flags: 0x10).isRedirect)
        XCTAssertTrue(info(previous: .init(subject: "", issuer: "", fingerprint: "cc")).hasChanged)
    }

    func testPromptKeepsFirstAnswer() {
        let prompt = CertificatePrompt()
        prompt.resolve(.trustOnce)
        prompt.resolve(.reject)
        XCTAssertEqual(prompt.wait(), .trustOnce)
    }

    func testWithoutHandlerRejects() {
        let session = RDPSession()
        let done = expectation(description: "decision")
        DispatchQueue.global().async {
            XCTAssertEqual(session.requestCertificateDecision(self.info()), .reject)
            done.fulfill()
        }
        wait(for: [done], timeout: 2)
    }

    func testHandlerAnswerIsReturned() {
        let session = RDPSession()
        session.onCertificateVerify = { info, reply in
            XCTAssertEqual(info.fingerprint, "aa:bb")
            reply(.trustAlways)
        }
        let done = expectation(description: "decision")
        DispatchQueue.global().async {
            XCTAssertEqual(session.requestCertificateDecision(self.info()), .trustAlways)
            done.fulfill()
        }
        wait(for: [done], timeout: 2)
    }

    func testStopReleasesWaitingPrompt() {
        let session = RDPSession()
        let asked = expectation(description: "asked")
        session.onCertificateVerify = { _, _ in asked.fulfill() } // never answers
        let done = expectation(description: "decision")
        DispatchQueue.global().async {
            XCTAssertEqual(session.requestCertificateDecision(self.info()), .reject)
            done.fulfill()
        }
        wait(for: [asked], timeout: 2)
        session.stop()
        wait(for: [done], timeout: 2)
    }

    func testTrustOnceIsRememberedForTheSession() {
        let session = RDPSession()
        var asked = 0
        session.onCertificateVerify = { _, reply in
            asked += 1
            reply(.trustOnce)
        }
        let done = expectation(description: "decisions")
        DispatchQueue.global().async {
            XCTAssertEqual(session.requestCertificateDecision(self.info()), .trustOnce)
            XCTAssertEqual(session.requestCertificateDecision(self.info()), .trustOnce)
            done.fulfill()
        }
        wait(for: [done], timeout: 2)
        XCTAssertEqual(asked, 1)
    }

    func testOtherCertificateIsAskedAgain() {
        let session = RDPSession()
        var asked = 0
        session.onCertificateVerify = { _, reply in
            asked += 1
            reply(.trustOnce)
        }
        var other = info()
        other.fingerprint = "cc:dd"
        let done = expectation(description: "decisions")
        DispatchQueue.global().async {
            _ = session.requestCertificateDecision(self.info())
            _ = session.requestCertificateDecision(other)
            done.fulfill()
        }
        wait(for: [done], timeout: 2)
        XCTAssertEqual(asked, 2)
    }

    func testPromptAfterStopRejectsAtOnce() {
        let session = RDPSession()
        session.onCertificateVerify = { _, _ in XCTFail("must not ask after stop") }
        session.stop()
        XCTAssertEqual(session.requestCertificateDecision(info()), .reject)
    }
}
