import XCTest
@testable import RedeepCore

final class RDPConnectErrorTests: XCTestCase {
    /// FreeRDP's connect-class code for an ERRCONNECT_* type.
    private func connect(_ type: UInt32) -> UInt32 { 2 << 16 | type }

    func testTimeoutNamesHostAndSeconds() {
        let error = RDPConnectError(code: connect(0x06), timedOut: true, timeoutMilliseconds: 15000)
        let message = error.message(hostname: "reaper", port: 3389)
        XCTAssertTrue(message.hasPrefix("The connection to reaper:3389 timed out after 15 seconds."), message)
    }

    func testRefusedIsNotReportedAsTimeout() {
        let error = RDPConnectError(code: connect(0x06), timedOut: false, timeoutMilliseconds: 15000)
        let message = error.message(hostname: "reaper", port: 3389)
        XCTAssertTrue(message.contains("refused the connection"), message)
        XCTAssertFalse(message.contains("timed out"), message)
    }

    func testDNSFailure() {
        let error = RDPConnectError(code: connect(0x05))
        XCTAssertEqual(error.message(hostname: "nohost", port: 3389), "The host name “nohost” could not be found.")
    }

    func testWrongPassword() {
        let error = RDPConnectError(code: connect(0x15))
        XCTAssertEqual(error.message(hostname: "reaper", port: 3389), "reaper rejected the user name or password.")
    }

    func testCancelled() {
        XCTAssertTrue(RDPConnectError(code: connect(0x0B)).isCancelled)
        XCTAssertFalse(RDPConnectError(code: connect(0x06)).isCancelled)
    }

    func testUnmappedCodeFallsBackToFreeRDPText() {
        let error = RDPConnectError(code: 1 << 16 | 0x0C, freeRDPDescription: "Server out of memory.")
        XCTAssertEqual(error.message(hostname: "reaper", port: 3390), "Could not connect to reaper:3390: Server out of memory.")
    }
}
