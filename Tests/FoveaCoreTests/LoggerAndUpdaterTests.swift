import XCTest
import Foundation
@testable import FoveaCore

final class LoggerAndUpdaterTests: XCTestCase {
    func testFileLoggerRotatesSanitizesAndExportsCombinedLog() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("fovea-logger-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let logger = FoveaFileLogger(
            logDirectory: tempDir,
            fileName: "fovea.log",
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
            FoveaFileLogger.sanitize("access_token=abcdef123456"),
            "access_token=ab****"
        )
        XCTAssertEqual(
            FoveaFileLogger.sanitize("token=\"xy9876\""),
            "token=\"xy****\""
        )

        let exportURL = tempDir.appendingPathComponent("exported.log")
        try logger.exportCombinedLog(header: "=== Header ===", to: exportURL)
        let exportedText = try String(contentsOf: exportURL, encoding: .utf8)
        XCTAssertTrue(exportedText.contains("=== Header ==="))
        XCTAssertTrue(exportedText.contains("[BUILD] Fovea"))
        XCTAssertTrue(exportedText.contains("event line number 10"))
        XCTAssertFalse(exportedText.contains("secret123456"))

        logger.clearLogs()
        XCTAssertEqual(logger.totalLogSizeBytes(), 0)
    }

    func testCategoryLoggerForwardsStructuredInterpolationsToFileLogger() {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("fovea-cat-logger-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fileLogger = FoveaFileLogger(
            logDirectory: tempDir,
            fileName: "fovea.log",
            debugEnabled: false,
            mirrorToOSLog: false
        )
        let ddcLogger = FoveaCategoryLogger(category: .ddc, fileLogger: fileLogger)

        var debugEvaluated = false
        ddcLogger.debug("debug ignored=\({ debugEvaluated = true; return 1 }(), privacy: .public)")
        XCTAssertFalse(debugEvaluated, "Debug log interpolation must stay lazy when debug is disabled")

        let displayID: UInt32 = 42
        let secret = "topsecret"
        ddcLogger.notice("pairing display \(displayID, privacy: .public) secret=\(secret, privacy: .private)")
        ddcLogger.error("write failed for display \(displayID, privacy: .public)")
        fileLogger.flush()

        let lines = fileLogger.readRecentLines(maxLines: 10)
        XCTAssertEqual(lines.count, 2)
        XCTAssertTrue(lines[0].contains("[NOTICE] [DDC] pairing display 42 secret=<private>"))
        XCTAssertTrue(lines[1].contains("[ERROR] [DDC] write failed for display 42"))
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
            "html_url": "https://github.com/27Aaron/Fovea/releases/tag/v2.0.0-rc.1",
            "draft": false,
            "prerelease": true,
            "assets": [
              { "name": "Fovea-2.0.0-rc.1-macOS.zip", "browser_download_url": "https://github.com/27Aaron/Fovea/releases/download/v2.0.0-rc.1/Fovea-2.0.0-rc.1-macOS.zip" }
            ]
          },
          {
            "tag_name": "v1.9.0-beta.1",
            "html_url": "https://github.com/27Aaron/Fovea/releases/tag/v1.9.0-beta.1",
            "draft": false,
            "prerelease": false,
            "assets": [
              { "name": "Fovea-1.9.0-macOS.zip", "browser_download_url": "https://github.com/27Aaron/Fovea/releases/download/v1.9.0-beta.1/Fovea-1.9.0-macOS.zip" }
            ]
          },
          {
            "tag_name": "v1.3.0",
            "html_url": "https://github.com/27Aaron/Fovea/releases/tag/v1.3.0",
            "draft": false,
            "prerelease": false,
            "assets": [
              { "name": "dSYM.zip", "browser_download_url": "https://github.com/27Aaron/Fovea/releases/download/v1.3.0/dSYM.zip" },
              { "name": "Fovea-1.3.0-macOS.zip", "browser_download_url": "https://github.com/27Aaron/Fovea/releases/download/v1.3.0/Fovea-1.3.0-macOS.zip" },
              { "name": "SHA256SUMS.txt", "browser_download_url": "https://github.com/27Aaron/Fovea/releases/download/v1.3.0/SHA256SUMS.txt" }
            ]
          },
          {
            "tag_name": "v1.2.0",
            "html_url": "https://github.com/27Aaron/Fovea/releases/tag/v1.2.0",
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
                downloadURL: URL(string: "https://github.com/27Aaron/Fovea/releases/download/v1.3.0/Fovea-1.3.0-macOS.zip")!,
                checksumURL: URL(string: "https://github.com/27Aaron/Fovea/releases/download/v1.3.0/SHA256SUMS.txt")!,
                assetName: "Fovea-1.3.0-macOS.zip",
                releasePageURL: URL(string: "https://github.com/27Aaron/Fovea/releases/tag/v1.3.0")!
            )
        )

        XCTAssertFalse(UpdateChecker.isTrustedReleaseURL(URL(string: "http://github.com/27Aaron/Fovea")!))
        XCTAssertFalse(UpdateChecker.isTrustedReleaseURL(URL(string: "https://evil.example/Fovea.zip")!))
        XCTAssertTrue(UpdateChecker.isTrustedReleaseURL(URL(string: "https://objects.githubusercontent.com/test.zip")!))
        XCTAssertNil(AppUpdater.sanitizeFileNameComponent("../evil.zip"))
        XCTAssertNil(AppUpdater.sanitizeFileNameComponent("sub/evil.zip"))
        XCTAssertEqual(AppUpdater.sanitizeFileNameComponent("Fovea-1.3.0-macOS.zip"), "Fovea-1.3.0-macOS.zip")

        let upToDate = try UpdateChecker.resolveLatestMacRelease(from: json, currentVersion: "1.3.0")
        XCTAssertEqual(upToDate, .upToDate(current: "1.3.0"))
    }

    func testUpdaterEligibilitySHA256CodesignAndInstallScript() throws {
        // Eligibility checks reject translocation, DMG volumes, and raw CLI binaries.
        if case .ineligible = AppUpdater.evaluateInstallEligibility(
            bundleURL: URL(fileURLWithPath: "/private/var/folders/xx/AppTranslocation/ABC/d/Fovea.app")
        ) {
            // Expected
        } else {
            XCTFail("AppTranslocation bundle must be ineligible")
        }

        if case .ineligible = AppUpdater.evaluateInstallEligibility(
            bundleURL: URL(fileURLWithPath: "/Volumes/Fovea/Fovea.app")
        ) {
            // Expected
        } else {
            XCTFail("Read-only /Volumes bundle must be ineligible")
        }

        let writableApps = AppUpdater.evaluateInstallEligibility(
            bundleURL: URL(fileURLWithPath: "/Applications/Fovea.app"),
            isWritable: { _ in true }
        )
        XCTAssertEqual(
            writableApps,
            .eligible(targetAppURL: URL(fileURLWithPath: "/Applications/Fovea.app"), requiresAdminPrivileges: false)
        )

        // Streaming SHA-256 calculation & SHA256SUMS parsing.
        let tempFile = FileManager.default.temporaryDirectory.appendingPathComponent("fovea-sha-\(UUID().uuidString).bin")
        defer { try? FileManager.default.removeItem(at: tempFile) }
        try "fovea-update-payload".data(using: .utf8)!.write(to: tempFile)
        let digest = try AppUpdater.sha256Hex(ofFile: tempFile)
        XCTAssertEqual(digest.count, 64)
        let sums = """
        # checksums
        \(digest)  *./Fovea-1.3.0-macOS.zip
        """
        XCTAssertEqual(AppUpdater.parseSHA256Sums(sums, matchingFileName: "Fovea-1.3.0-macOS.zip"), digest)
        XCTAssertNil(AppUpdater.parseSHA256Sums(sums, matchingFileName: "Other.zip"))

        // Code sign identity parsing and TCC transition assessment.
        let teamA = AppUpdater.parseCodeSignIdentity(
            codesignDetails: "Authority=Apple Development\nTeamIdentifier=ABC1234567\n",
            designatedRequirement: #"designated => identifier "com.fovea.app" and certificate leaf[subject.OU] = "ABC1234567""#
        )
        let adHoc = AppUpdater.parseCodeSignIdentity(
            codesignDetails: "Signature=adhoc\n",
            designatedRequirement: "designated => cdhash H\"deadbeef\""
        )
        XCTAssertEqual(teamA, .appleTeam(teamID: "ABC1234567"))
        XCTAssertEqual(adHoc, .adHoc)
        XCTAssertEqual(AppUpdater.assessSignatureTransition(current: teamA, incoming: teamA), .preserved)
        let teamB = CodeSignIdentityKind.appleTeam(teamID: "XYZ9876543")
        if case .rejected = AppUpdater.assessSignatureTransition(current: teamA, incoming: teamB) {
            // Expected rejection when switching Apple teams.
        } else {
            XCTFail("Expected rejection when transitioning across Apple teams")
        }
        if case .rejected = AppUpdater.assessSignatureTransition(current: teamA, incoming: adHoc) {
            // Expected rejection when downgrading from Apple team cert to ad-hoc.
        } else {
            XCTFail("Expected rejection when transitioning from stable team cert to ad-hoc")
        }
        let selfSigned = CodeSignIdentityKind.selfSigned(leafHash: "abcdef")
        if case .warning = AppUpdater.assessSignatureTransition(current: selfSigned, incoming: adHoc) {
            // Expected warning when downgrading from self-signed to ad-hoc.
        } else {
            XCTFail("Expected warning when transitioning from self-signed cert to ad-hoc")
        }

        // Atomic swap script quotes paths safely and preserves backup rollback.
        let script = AppUpdater.buildInstallScript(
            pid: 4242,
            stagedAppPath: "/tmp/staged/Fovea.app",
            targetAppPath: "/Applications/Fovea.app",
            workDirPath: "/tmp/work",
            requiresAdminPrivileges: false
        )
        XCTAssertTrue(script.contains("OLD_PID=4242"))
        XCTAssertTrue(script.contains("mv '/tmp/staged/Fovea.app' '/Applications/Fovea.app'"))
        XCTAssertTrue(script.contains("mv '/Applications/.Fovea.app.backup.4242' '/Applications/Fovea.app'"))
        XCTAssertTrue(script.contains("/usr/bin/open -n '/Applications/Fovea.app'"))
    }

    func testPrivilegedInstallScriptPassesZshAndInnerShellSyntaxChecks() throws {
        let script = AppUpdater.buildInstallScript(
            pid: 9876,
            stagedAppPath: "/tmp/staged dir/Fovea $v2.app",
            targetAppPath: "/Applications/Fovea's App.app",
            workDirPath: "/tmp/work dir",
            requiresAdminPrivileges: true
        )

        XCTAssertTrue(script.contains("/usr/bin/osascript - <<'FOVEA_APPLESCRIPT'"))
        XCTAssertFalse(script.contains("then;"))
        XCTAssertFalse(script.contains("else;"))

        let scriptURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("fovea-install-syntax-\(UUID().uuidString).zsh")
        defer { try? FileManager.default.removeItem(at: scriptURL) }
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)

        let zshCheck = Process()
        zshCheck.executableURL = URL(fileURLWithPath: "/bin/zsh")
        zshCheck.arguments = ["-n", scriptURL.path]
        try zshCheck.run()
        zshCheck.waitUntilExit()
        XCTAssertEqual(zshCheck.terminationStatus, 0, "Outer privileged install script must pass zsh -n")

        // Decode the AppleScript string literal and verify the embedded shell script passes sh -n.
        guard let line = script.split(separator: "\n").first(where: { $0.hasPrefix("do shell script \"") }),
              let suffixRange = line.range(of: "\" with administrator privileges") else {
            XCTFail("Missing AppleScript do shell script line")
            return
        }
        let startIdx = line.index(line.startIndex, offsetBy: "do shell script \"".count)
        let escapedBody = String(line[startIdx..<suffixRange.lowerBound])
        var decoded = ""
        var idx = escapedBody.startIndex
        while idx < escapedBody.endIndex {
            let ch = escapedBody[idx]
            if ch == "\\", escapedBody.index(after: idx) < escapedBody.endIndex {
                let nextIdx = escapedBody.index(after: idx)
                switch escapedBody[nextIdx] {
                case "n": decoded.append("\n")
                case "r": decoded.append("\r")
                case "t": decoded.append("\t")
                case "\"": decoded.append("\"")
                case "\\": decoded.append("\\")
                default:
                    decoded.append(ch)
                    decoded.append(escapedBody[nextIdx])
                }
                idx = escapedBody.index(after: nextIdx)
            } else {
                decoded.append(ch)
                idx = escapedBody.index(after: idx)
            }
        }

        let shCheck = Process()
        shCheck.executableURL = URL(fileURLWithPath: "/bin/sh")
        shCheck.arguments = ["-n", "-c", decoded]
        try shCheck.run()
        shCheck.waitUntilExit()
        XCTAssertEqual(shCheck.terminationStatus, 0, "Inner privileged shell script must pass sh -n")
    }

    func testChecksumManifestVerificationIsFailClosed() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("fovea-checksum-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let tempFile = tempDir.appendingPathComponent("Fovea-1.4.0-macOS.zip")
        try "fovea-release-archive".data(using: .utf8)!.write(to: tempFile)
        let digest = try AppUpdater.sha256Hex(ofFile: tempFile)

        let validManifest = "\(digest)  Fovea-1.4.0-macOS.zip\n".data(using: .utf8)!
        XCTAssertNoThrow(
            try AppUpdater.verifyChecksumManifest(data: validManifest, httpStatusCode: 200, archiveURL: tempFile)
        )

        XCTAssertThrowsError(
            try AppUpdater.verifyChecksumManifest(data: validManifest, httpStatusCode: 404, archiveURL: tempFile)
        ) { error in
            guard case AppUpdateError.checksumVerificationFailed = error else {
                XCTFail("Expected checksumVerificationFailed for HTTP 404, got \(error)")
                return
            }
        }

        let missingEntry = "\(digest)  Fovea-9.9.9-macOS.zip\n".data(using: .utf8)!
        XCTAssertThrowsError(
            try AppUpdater.verifyChecksumManifest(data: missingEntry, httpStatusCode: 200, archiveURL: tempFile)
        ) { error in
            guard case AppUpdateError.checksumVerificationFailed = error else {
                XCTFail("Expected checksumVerificationFailed when filename is absent, got \(error)")
                return
            }
        }

        let wrongHash = "\(String(repeating: "0", count: 64))  Fovea-1.4.0-macOS.zip\n".data(using: .utf8)!
        XCTAssertThrowsError(
            try AppUpdater.verifyChecksumManifest(data: wrongHash, httpStatusCode: 200, archiveURL: tempFile)
        ) { error in
            guard case AppUpdateError.checksumMismatch = error else {
                XCTFail("Expected checksumMismatch on hash difference, got \(error)")
                return
            }
        }
    }
}
