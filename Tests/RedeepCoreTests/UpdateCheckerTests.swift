import XCTest
@testable import RedeepCore

final class AppVersionTests: XCTestCase {
    func testParsesTagWithLeadingV() {
        XCTAssertEqual(AppVersion("v0.9.3")?.components, [0, 9, 3])
        XCTAssertEqual(AppVersion("1.2.0-beta1")?.preRelease, "beta1")
        XCTAssertNil(AppVersion("latest"))
        XCTAssertNil(AppVersion(""))
    }

    func testNumericOrdering() throws {
        let v093 = try XCTUnwrap(AppVersion("0.9.3"))
        let v0910 = try XCTUnwrap(AppVersion("0.9.10"))
        let v100 = try XCTUnwrap(AppVersion("1.0.0"))
        XCTAssertLessThan(v093, v0910)
        XCTAssertLessThan(v0910, v100)
        XCTAssertEqual(AppVersion("1.2"), AppVersion("1.2.0"))
    }

    func testPreReleaseSortsBeforeRelease() throws {
        let beta = try XCTUnwrap(AppVersion("1.0.0-beta2"))
        let release = try XCTUnwrap(AppVersion("1.0.0"))
        XCTAssertLessThan(beta, release)
        XCTAssertLessThan(try XCTUnwrap(AppVersion("1.0.0-beta2")), try XCTUnwrap(AppVersion("1.0.0-beta10")))
    }
}

final class UpdateCheckerTests: XCTestCase {
    private let releaseJSON = """
    {
      "tag_name": "v0.9.4",
      "name": "v0.9.4",
      "body": "## Changes",
      "html_url": "https://github.com/stblassitude/redeep/releases/tag/v0.9.4",
      "draft": false,
      "prerelease": false,
      "assets": [
        {"name": "SHA256SUMS", "browser_download_url": "https://example.com/SHA256SUMS", "size": 89},
        {"name": "redeep-0.9.4-macos-unsigned.zip", "browser_download_url": "https://example.com/u.zip", "size": 1},
        {"name": "redeep-0.9.4-macos.zip", "browser_download_url": "https://example.com/s.zip", "size": 2}
      ]
    }
    """

    private func release() throws -> GitHubRelease {
        try JSONDecoder().decode(GitHubRelease.self, from: Data(releaseJSON.utf8))
    }

    func testDecodesReleaseAndPrefersSignedArchive() throws {
        let release = try release()
        XCTAssertEqual(release.version, AppVersion("0.9.4"))
        XCTAssertEqual(release.macOSArchive?.name, "redeep-0.9.4-macos.zip")
        XCTAssertEqual(release.checksums?.name, "SHA256SUMS")
    }

    func testNewerReleaseIsAvailable() throws {
        let result = try UpdateChecker.evaluate(release(), currentVersion: XCTUnwrap(AppVersion("0.9.3")))
        guard case .available(_, let version) = result else {
            return XCTFail("expected an available update, got \(result)")
        }
        XCTAssertEqual(version, AppVersion("0.9.4"))
    }

    func testSameOrNewerVersionIsUpToDate() throws {
        XCTAssertEqual(
            try UpdateChecker.evaluate(release(), currentVersion: XCTUnwrap(AppVersion("0.9.4"))),
            .upToDate(latest: try XCTUnwrap(AppVersion("0.9.4")))
        )
        XCTAssertEqual(
            try UpdateChecker.evaluate(release(), currentVersion: XCTUnwrap(AppVersion("1.0.0"))),
            .upToDate(latest: try XCTUnwrap(AppVersion("0.9.4")))
        )
    }

    func testAutomaticCheckAtMostOncePerDay() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertTrue(UpdateChecker.isAutomaticCheckDue(lastCheck: nil, now: now))
        XCTAssertFalse(UpdateChecker.isAutomaticCheckDue(lastCheck: now.addingTimeInterval(-3600), now: now))
        XCTAssertTrue(UpdateChecker.isAutomaticCheckDue(lastCheck: now.addingTimeInterval(-86_400), now: now))
        // A last-check time in the future (clock changed) does not block checks.
        XCTAssertTrue(UpdateChecker.isAutomaticCheckDue(lastCheck: now.addingTimeInterval(3600), now: now))
    }

    func testParsesChecksums() {
        let digest = String(repeating: "ab", count: 32)
        let sums = UpdateChecker.parseChecksums("""
        \(digest)  redeep-0.9.4-macos.zip
        \(digest.uppercased()) *other.zip
        garbage line
        """)
        XCTAssertEqual(sums["redeep-0.9.4-macos.zip"], digest)
        XCTAssertEqual(sums["other.zip"], digest)
        XCTAssertEqual(sums.count, 2)
    }
}
