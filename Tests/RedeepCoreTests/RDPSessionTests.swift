import XCTest
@testable import RedeepCore

final class RDPConnectionConfigTests: XCTestCase {
    func testDefaults() {
        let config = RDPConnectionConfig(hostname: "example.local")
        XCTAssertEqual(config.hostname, "example.local")
        XCTAssertEqual(config.port, 3389)
        XCTAssertEqual(config.desktopWidth, 1280)
        XCTAssertEqual(config.desktopHeight, 800)
        XCTAssertEqual(config.colorDepth, 32)
        XCTAssertTrue(config.autoLogon)
        XCTAssertTrue(config.grabMouse)
        XCTAssertTrue(config.softwareGdi)
        XCTAssertFalse(config.acceptAllCertificates)
        XCTAssertFalse(config.fullscreen)
        XCTAssertFalse(config.adminSession)
    }

    func testSafeForLoggingRedactsPassword() {
        let config = RDPConnectionConfig(
            hostname: "host",
            password: "super-secret"
        )
        XCTAssertEqual(config.password, "super-secret")
        XCTAssertEqual(config.safeForLogging.password, "")
        XCTAssertEqual(config.safeForLogging.hostname, "host")
    }

    func testPortCanBeOverridden() {
        let config = RDPConnectionConfig(hostname: "host", port: 3390)
        XCTAssertEqual(config.port, 3390)
    }
}

final class RDPSessionTests: XCTestCase {
    func testSessionCreatesAndDestroys() throws {
        let session = RDPSession()
        let config = RDPConnectionConfig(
            hostname: "192.0.2.1",
            username: "user",
            password: "password"
        )

        // Starting is non-blocking; the connection will fail asynchronously.
        // We only verify that the session machinery works and destroys cleanly.
        session.start(config: config)

        // Give the worker thread a moment to get going.
        Thread.sleep(forTimeInterval: 0.3)

        session.destroy()
    }

    func testEmptyHostnameDoesNotCrash() {
        let session = RDPSession()
        // Empty hostname — creation should fail gracefully (onStateChange .failed).
        var gotFailed = false
        session.onStateChange = { state in
            if state == .failed { gotFailed = true }
        }
        session.start(config: RDPConnectionConfig(hostname: ""))
        Thread.sleep(forTimeInterval: 0.2)
        session.destroy()
        XCTAssertTrue(gotFailed)
    }

    func testClipboardTextSetAndClear() {
        let session = RDPSession()
        let config = RDPConnectionConfig(hostname: "192.0.2.1")
        session.start(config: config)

        // Safe at any point during the lifecycle — the advertisement is skipped
        // when the cliprdr channel is not open. No live server required.
        session.setClipboardText("hello clipboard")
        session.clearClipboard()
        session.setClipboardText("")
        session.destroy()
    }

    func testDoubleStartIsNoOp() {
        let session = RDPSession()
        let config = RDPConnectionConfig(hostname: "192.0.2.1")
        session.start(config: config)
        // A second start must be a no-op — not create a second session/worker.
        session.start(config: config)
        session.destroy()
    }

    func testDestroyReturnsQuickly() {
        let session = RDPSession()
        let config = RDPConnectionConfig(hostname: "192.0.2.1")
        session.start(config: config)

        // Give the worker a moment to reach the connect.
        Thread.sleep(forTimeInterval: 0.3)

        let start = Date()
        session.destroy()
        // destroy() must not block for the full TCP timeout — the stop event
        // aborts the in-progress connect and the wait is bounded.
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.0)
    }
}
