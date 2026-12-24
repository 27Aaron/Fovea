import XCTest
import Foundation
@testable import TemotoCore

final class LoggerAndUpdaterTests: XCTestCase {
    func testFileLoggerRotatesSanitizesAndExportsCombinedLog() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("temoto-logger-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let logger = TemotoFileLogger(
            logDirectory: tempDir,
            fileName: "temoto.log",
            maxFileSizeBytes: 260,
            maxBackupCount: 2,
            debugEnabled: true,
            mirrorToOSLog: false
        )

        for idx in 1...10 {
            logger.info("event line number \(idx) auth_token=\"secret123456\" payload text to rotate", category: .display)
        }
        logger.flush()

        let files = logger.logFileURLsOldestFirst()
        XCTAssertEqual(files.count, 3)
        XCTAssertGreaterThan(logger.totalLogSizeBytes(), 0)

        let recent = logger.readRecentLines(maxLines: 5)
        XCTAssertEqual(recent.count, 5)
        XCTAssertTrue(recent.last?.contains("event line number 10") == true)
        XCTAssertTrue(recent.last?.contains("auth_token=\"se****\"") == true)

        XCTAssertEqual(
            TemotoFileLogger.sanitize("access_token=abcdef123456"),
            "access_token=ab****"
        )
        XCTAssertEqual(
            TemotoFileLogger.sanitize("token=\"xy9876\""),
            "token=\"xy****\""
        )

        let exportURL = tempDir.appendingPathComponent("exported.log")
        try logger.exportCombinedLog(header: "=== Header ===", to: exportURL)
        let exportedText = try String(contentsOf: exportURL, encoding: .utf8)
        XCTAssertTrue(exportedText.contains("=== Header ==="))
        XCTAssertTrue(exportedText.contains("[BUILD] Temoto"))
        XCTAssertTrue(exportedText.contains("event line number 10"))
        XCTAssertFalse(exportedText.contains("secret123456"))

        logger.clearLogs()
        XCTAssertEqual(logger.totalLogSizeBytes(), 0)
    }

    func testSemVerAndGitHubReleaseResolution() throws {
        XCTAssertEqual(SemVer.parse("v1.2.3"), SemVer(major: 1, minor: 2, patch: 3))
        XCTAssertEqual(SemVer.parse("macos-v2.0.1+42"), SemVer(major: 2, minor: 0, patch: 1))
        XCTAssertNil(SemVer.parse("1.2.3-beta.1"))
        XCTAssertLessThan(SemVer(major: 0, minor: 9, patch: 9), SemVer(major: 1, minor: 0, patch: 0))

        let json = """
        [
          {
            "tag_name": "v2.0.0-rc.1",
            "html_url": "https://github.com/27Aaron/Temoto/releases/tag/v2.0.0-rc.1",
            "draft": false,
            "prerelease": true,
            "assets": [
              { "name": "Temoto-2.0.0-rc.1-macOS.zip", "browser_download_url": "https://example.com/rc.zip" }
            ]
          },
          {
            "tag_name": "v1.3.0",
            "html_url": "https://github.com/27Aaron/Temoto/releases/tag/v1.3.0",
            "draft": false,
            "prerelease": false,
            "assets": [
              { "name": "Temoto-1.3.0-macOS.zip", "browser_download_url": "https://example.com/Temoto-1.3.0-macOS.zip" },
              { "name": "SHA256SUMS.txt", "browser_download_url": "https://example.com/SHA256SUMS.txt" }
            ]
          },
          {
            "tag_name": "v1.2.0",
            "html_url": "https://github.com/27Aaron/Temoto/releases/tag/v1.2.0",
            "draft": false,
            "prerelease": false,
            "assets": []
          }
        ]
        """.data(using: .utf8)!

        let available = try UpdateChecker.resolveLatestMacRelease(from: json, currentVersion: "1.2.0")
        XCTAssertEqual(
            available,
            .available(
                version: "1.3.0",
                downloadURL: URL(string: "https://example.com/Temoto-1.3.0-macOS.zip")!,
                checksumURL: URL(string: "https://example.com/SHA256SUMS.txt")!,
                assetName: "Temoto-1.3.0-macOS.zip",
                releasePageURL: URL(string: "https://github.com/27Aaron/Temoto/releases/tag/v1.3.0")!
            )
        )

        let upToDate = try UpdateChecker.resolveLatestMacRelease(from: json, currentVersion: "1.3.0")
        XCTAssertEqual(upToDate, .upToDate(current: "1.3.0"))
    }

    func testUpdaterEligibilitySHA256CodesignAndInstallScript() throws {
        // Eligibility checks reject translocation, DMG volumes, and raw CLI binaries.
        if case .ineligible = AppUpdater.evaluateInstallEligibility(
            bundleURL: URL(fileURLWithPath: "/private/var/folders/xx/AppTranslocation/ABC/d/Temoto.app")
        ) {
            // Expected
        } else {
            XCTFail("AppTranslocation bundle must be ineligible")
        }

        if case .ineligible = AppUpdater.evaluateInstallEligibility(
            bundleURL: URL(fileURLWithPath: "/Volumes/Temoto/Temoto.app")
        ) {
            // Expected
        } else {
            XCTFail("Read-only /Volumes bundle must be ineligible")
        }

        let writableApps = AppUpdater.evaluateInstallEligibility(
            bundleURL: URL(fileURLWithPath: "/Applications/Temoto.app"),
            isWritable: { _ in true }
        )
        XCTAssertEqual(
            writableApps,
            .eligible(targetAppURL: URL(fileURLWithPath: "/Applications/Temoto.app"), requiresAdminPrivileges: false)
        )

        // Streaming SHA-256 calculation & SHA256SUMS parsing.
        let tempFile = FileManager.default.temporaryDirectory.appendingPathComponent("temoto-sha-\(UUID().uuidString).bin")
        defer { try? FileManager.default.removeItem(at: tempFile) }
        try "temoto-update-payload".data(using: .utf8)!.write(to: tempFile)
        let digest = try AppUpdater.sha256Hex(ofFile: tempFile)
        XCTAssertEqual(digest.count, 64)
        let sums = """
        # checksums
        \(digest)  *./Temoto-1.3.0-macOS.zip
        """
        XCTAssertEqual(AppUpdater.parseSHA256Sums(sums, matchingFileName: "Temoto-1.3.0-macOS.zip"), digest)
        XCTAssertNil(AppUpdater.parseSHA256Sums(sums, matchingFileName: "Other.zip"))

        // Code sign identity parsing and TCC transition assessment.
        let teamA = AppUpdater.parseCodeSignIdentity(
            codesignDetails: "Authority=Apple Development\nTeamIdentifier=ABC1234567\n",
            designatedRequirement: #"designated => identifier "com.temoto.app" and certificate leaf[subject.OU] = "ABC1234567""#
        )
        let adHoc = AppUpdater.parseCodeSignIdentity(
            codesignDetails: "Signature=adhoc\n",
            designatedRequirement: "designated => cdhash H\"deadbeef\""
        )
        XCTAssertEqual(teamA, .appleTeam(teamID: "ABC1234567"))
        XCTAssertEqual(adHoc, .adHoc)
        XCTAssertEqual(AppUpdater.assessSignatureTransition(current: teamA, incoming: teamA), .preserved)
        if case .warning = AppUpdater.assessSignatureTransition(current: teamA, incoming: adHoc) {
            // Expected warning when downgrading to ad-hoc.
        } else {
            XCTFail("Expected warning when transitioning from stable team cert to ad-hoc")
        }

        // Atomic swap script quotes paths safely and preserves backup rollback.
        let script = AppUpdater.buildInstallScript(
            pid: 4242,
            stagedAppPath: "/tmp/staged/Temoto.app",
            targetAppPath: "/Applications/Temoto.app",
            workDirPath: "/tmp/work",
            requiresAdminPrivileges: false
        )
        XCTAssertTrue(script.contains("OLD_PID=4242"))
        XCTAssertTrue(script.contains("mv '/tmp/staged/Temoto.app' '/Applications/Temoto.app'"))
        XCTAssertTrue(script.contains("mv '/Applications/.Temoto.app.backup.4242' '/Applications/Temoto.app'"))
        XCTAssertTrue(script.contains("/usr/bin/open -n '/Applications/Temoto.app'"))
    }
}
