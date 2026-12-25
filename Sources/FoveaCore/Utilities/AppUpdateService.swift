import Foundation
import CryptoKit

public struct SemVer: Comparable, Equatable, CustomStringConvertible, Sendable {
    public let major: Int
    public let minor: Int
    public let patch: Int

    public init(major: Int, minor: Int, patch: Int) {
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    public var description: String {
        "\(major).\(minor).\(patch)"
    }

    public static func < (lhs: SemVer, rhs: SemVer) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        return lhs.patch < rhs.patch
    }

    /// Parses stable `major.minor.patch` versions with optional `v` or `macos-v` prefix; rejects prereleases.
    public static func parse(_ raw: String) -> SemVer? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.lowercased().hasPrefix("macos-v") {
            text = String(text.dropFirst("macos-v".count))
        } else if text.hasPrefix("v") || text.hasPrefix("V") {
            text = String(text.dropFirst())
        }
        if let plusIndex = text.firstIndex(of: "+") {
            text = String(text[..<plusIndex])
        }
        guard !text.contains("-") else { return nil }

        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3,
              parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) }),
              let major = Int(parts[0]),
              let minor = Int(parts[1]),
              let patch = Int(parts[2]),
              major >= 0, minor >= 0, patch >= 0 else {
            return nil
        }
        return SemVer(major: major, minor: minor, patch: patch)
    }

    public static func parseReleaseTag(_ tagName: String) -> SemVer? {
        let trimmed = tagName.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        if lower.hasPrefix("macos-v") {
            return parse(String(trimmed.dropFirst("macos-v".count)))
        }
        if lower.hasPrefix("v") {
            return parse(String(trimmed.dropFirst()))
        }
        return parse(trimmed)
    }

    public static func parseMacAssetVersion(_ assetName: String) -> SemVer? {
        let trimmed = assetName.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        let suffixes = ["-macos.zip", "-macos.dmg", ".zip", ".dmg"]
        guard let matchedSuffix = suffixes.first(where: { lower.hasSuffix($0) }) else {
            return nil
        }
        let stem = String(trimmed.dropLast(matchedSuffix.count))
        if let dashIndex = stem.lastIndex(of: "-") {
            let candidate = String(stem[stem.index(after: dashIndex)...])
            if let ver = parse(candidate) {
                return ver
            }
        }
        return parse(stem)
    }
}

public enum UpdateCheckResult: Equatable, Sendable {
    case upToDate(current: String)
    case available(
        version: String,
        downloadURL: URL,
        checksumURL: URL?,
        assetName: String?,
        releasePageURL: URL
    )
}

public enum UpdateCheckError: LocalizedError, Equatable, Sendable {
    case invalidCurrentVersion(String)
    case invalidResponseJSON
    case httpError(statusCode: Int)
    case networkFailure(String)

    public var errorDescription: String? {
        switch self {
        case .invalidCurrentVersion(let raw):
            return "当前版本号格式无效（\(raw)）"
        case .invalidResponseJSON:
            return "无法解析 GitHub Releases 版本数据"
        case .httpError(let code):
            if code == 403 || code == 429 {
                return "GitHub API 访问受限（HTTP \(code)），请稍后再试"
            }
            if code == 404 {
                return "暂未发布公开正式版 Release"
            }
            return "GitHub 返回异常状态（HTTP \(code)）"
        case .networkFailure(let detail):
            return detail.isEmpty ? "网络连接失败，请检查网络后重试" : detail
        }
    }
}

public enum UpdateChecker {
    public static let releasesEndpoint = URL(
        string: "https://api.github.com/repos/27Aaron/Fovea/releases?per_page=15"
    )!
    public static let fallbackReleasePageURL = URL(
        string: "https://github.com/27Aaron/Fovea/releases"
    )!
    public static let requestTimeout: TimeInterval = 8.0
    public static let backgroundCheckInterval: TimeInterval = 24 * 60 * 60
    private static let lastBackgroundCheckKey = "fovea.updater.lastBackgroundCheckAt"

    /// Performs a silent, throttled (once per 24h) release check in the background without modal alerts.
    @MainActor
    public static func checkInBackgroundIfDue(
        defaults: UserDefaults = .standard,
        now: Date = Date(),
        onAvailable: (@MainActor (String) -> Void)? = nil
    ) {
        if let last = defaults.object(forKey: lastBackgroundCheckKey) as? Date,
           now.timeIntervalSince(last) < backgroundCheckInterval {
            return
        }
        defaults.set(now, forKey: lastBackgroundCheckKey)
        Task { @MainActor in
            let result = await checkForUpdates()
            if case .success(.available(let version, _, _, _, _)) = result {
                FoveaFileLogger.shared.info("Background update check found v\(version)", category: .updater)
                onAvailable?(version)
            }
        }
    }

    public static var currentAppVersion: String {
        if let raw = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
           let parsed = SemVer.parse(raw) {
            return parsed.description
        }
        return "0.1.0"
    }

    private struct GitHubReleasePayload: Decodable {
        let tagName: String
        let htmlURL: String?
        let draft: Bool?
        let prerelease: Bool?
        let assets: [GitHubAssetPayload]?

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case htmlURL = "html_url"
            case draft
            case prerelease
            case assets
        }
    }

    private struct GitHubAssetPayload: Decodable {
        let name: String
        let browserDownloadURL: String

        enum CodingKeys: String, CodingKey {
            case name
            case browserDownloadURL = "browser_download_url"
        }
    }

    private struct CandidateRelease {
        let version: SemVer
        let hasZipAsset: Bool
        let downloadURL: URL
        let checksumURL: URL?
        let assetName: String?
        let releasePageURL: URL
    }

    private static let trustedReleaseHosts: Set<String> = [
        "github.com",
        "api.github.com",
        "objects.githubusercontent.com",
        "release-assets.githubusercontent.com",
        "github-releases.githubusercontent.com",
        "raw.githubusercontent.com"
    ]

    public static func isTrustedReleaseURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(),
              !host.isEmpty else {
            return false
        }
        return trustedReleaseHosts.contains(host)
    }

    private static func isPrereleaseTag(_ tagName: String) -> Bool {
        var text = tagName.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.lowercased().hasPrefix("macos-v") {
            text = String(text.dropFirst("macos-v".count))
        } else if text.hasPrefix("v") || text.hasPrefix("V") {
            text = String(text.dropFirst())
        }
        if let plusIndex = text.firstIndex(of: "+") {
            text = String(text[..<plusIndex])
        }
        return text.contains("-")
    }

    private static func preferredAsset(
        in assets: [GitHubAssetPayload],
        fileExtension: String
    ) -> GitHubAssetPayload? {
        let suffix = ".\(fileExtension.lowercased())"
        let eligible = assets.filter { asset in
            let lower = asset.name.lowercased()
            return lower.hasSuffix(suffix) && !isNonMacAsset(asset.name)
        }
        if let named = eligible.first(where: {
            let lower = $0.name.lowercased()
            return lower.contains("fovea") && lower.contains("macos")
        }) {
            return named
        }
        if let macAsset = eligible.first(where: { $0.name.lowercased().contains("macos") }) {
            return macAsset
        }
        return eligible.first(where: { $0.name.lowercased().contains("fovea") }) ?? eligible.first
    }

    public static func resolveLatestMacRelease(
        from jsonData: Data,
        currentVersion: String
    ) throws -> UpdateCheckResult {
        guard let currentSemVer = SemVer.parse(currentVersion) else {
            throw UpdateCheckError.invalidCurrentVersion(currentVersion)
        }

        let releases: [GitHubReleasePayload]
        do {
            releases = try JSONDecoder().decode([GitHubReleasePayload].self, from: jsonData)
        } catch {
            throw UpdateCheckError.invalidResponseJSON
        }

        var best: CandidateRelease?

        for release in releases {
            if release.draft == true || release.prerelease == true || isPrereleaseTag(release.tagName) {
                continue
            }

            let assets = release.assets ?? []
            let zipAsset = preferredAsset(in: assets, fileExtension: "zip")
            let dmgAsset = preferredAsset(in: assets, fileExtension: "dmg")
            let chosenAsset = zipAsset ?? dmgAsset

            let tagVersion = SemVer.parseReleaseTag(release.tagName)
            let assetVersion = chosenAsset.flatMap { SemVer.parseMacAssetVersion($0.name) }
            guard chosenAsset != nil || tagVersion != nil else { continue }

            if chosenAsset == nil,
               !assets.isEmpty,
               assets.allSatisfy({ isNonMacAsset($0.name) }) {
                continue
            }

            guard let resolvedVersion = tagVersion ?? assetVersion else { continue }

            let parsedPageURL = release.htmlURL.flatMap(URL.init(string:))
            let pageURL = parsedPageURL.flatMap { isTrustedReleaseURL($0) ? $0 : nil } ?? fallbackReleasePageURL

            let parsedDownloadURL = chosenAsset.flatMap { URL(string: $0.browserDownloadURL) }
            if chosenAsset != nil, parsedDownloadURL.map(isTrustedReleaseURL) != true {
                continue
            }
            let downloadURL = parsedDownloadURL ?? pageURL

            let checksumAsset = assets.first { asset in
                let lower = asset.name.lowercased()
                return lower == "sha256sums.txt" || lower.hasSuffix("-sha256sums.txt")
            }
            let checksumURL = checksumAsset
                .flatMap { URL(string: $0.browserDownloadURL) }
                .flatMap { isTrustedReleaseURL($0) ? $0 : nil }

            let candidate = CandidateRelease(
                version: resolvedVersion,
                hasZipAsset: zipAsset != nil,
                downloadURL: downloadURL,
                checksumURL: checksumURL,
                assetName: chosenAsset?.name,
                releasePageURL: pageURL
            )

            if let existing = best {
                if candidate.version > existing.version {
                    best = candidate
                } else if candidate.version == existing.version,
                          candidate.hasZipAsset && !existing.hasZipAsset {
                    best = candidate
                }
            } else {
                best = candidate
            }
        }

        guard let latest = best, latest.version > currentSemVer else {
            return .upToDate(current: currentSemVer.description)
        }

        return .available(
            version: latest.version.description,
            downloadURL: latest.downloadURL,
            checksumURL: latest.checksumURL,
            assetName: latest.assetName,
            releasePageURL: latest.releasePageURL
        )
    }

    private static func isNonMacAsset(_ name: String) -> Bool {
        let lower = name.lowercased()
        return lower.contains("windows")
            || lower.hasSuffix(".exe")
            || lower.hasSuffix(".msi")
            || lower.hasSuffix(".apk")
            || lower.hasSuffix("sha256sums.txt")
            || lower.hasSuffix(".sha256")
    }

    public static func makeRequest(
        endpoint: URL = releasesEndpoint,
        currentVersion: String = currentAppVersion
    ) -> URLRequest {
        var request = URLRequest(
            url: endpoint,
            cachePolicy: .reloadIgnoringLocalCacheData,
            timeoutInterval: requestTimeout
        )
        request.httpMethod = "GET"
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("Fovea-macOS/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        return request
    }

    public static func checkForUpdates(
        currentVersion: String = currentAppVersion,
        session: URLSession = .shared
    ) async -> Result<UpdateCheckResult, UpdateCheckError> {
        let request = makeRequest(currentVersion: currentVersion)
        do {
            let (data, response) = try await session.data(for: request)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                return .failure(.httpError(statusCode: http.statusCode))
            }
            let result = try resolveLatestMacRelease(from: data, currentVersion: currentVersion)
            return .success(result)
        } catch let checkError as UpdateCheckError {
            return .failure(checkError)
        } catch let urlError as URLError {
            switch urlError.code {
            case .timedOut:
                return .failure(.networkFailure("连接 GitHub 超时（8 秒），请检查网络后重试"))
            case .notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .cannotConnectToHost:
                return .failure(.networkFailure("无法连接 GitHub，请检查网络或代理设置"))
            default:
                return .failure(.networkFailure(urlError.localizedDescription))
            }
        } catch {
            return .failure(.networkFailure(error.localizedDescription))
        }
    }
}

public enum InstallEligibility: Equatable, Sendable {
    case eligible(targetAppURL: URL, requiresAdminPrivileges: Bool)
    case ineligible(reason: String)
}

public enum CodeSignIdentityKind: Equatable, Sendable {
    case adHoc
    case appleTeam(teamID: String)
    case selfSigned(leafHash: String)
    case unknown
}

public enum SignatureTransitionAssessment: Equatable, Sendable {
    case preserved
    case warning(reason: String)
    case rejected(reason: String)
}

public enum AppUpdateError: LocalizedError, Equatable, Sendable {
    case ineligible(String)
    case cancelled
    case downloadFailed(String)
    case checksumVerificationFailed(String)
    case checksumMismatch(expected: String, actual: String)
    case extractionFailed(String)
    case invalidAppBundle(String)
    case signatureVerificationFailed(String)
    case helperLaunchFailed(String)

    public var errorDescription: String? {
        switch self {
        case .ineligible(let reason):
            return reason
        case .cancelled:
            return "已取消更新下载"
        case .downloadFailed(let detail):
            return "下载更新包失败：\(detail)"
        case .checksumVerificationFailed(let detail):
            return "校验更新包 SHA-256 失败：\(detail)"
        case .checksumMismatch:
            return "更新包 SHA-256 校验不一致，已中止安装"
        case .extractionFailed(let detail):
            return "解压更新包失败：\(detail)"
        case .invalidAppBundle(let detail):
            return "更新包校验失败：\(detail)"
        case .signatureVerificationFailed(let detail):
            return "新版应用签名校验失败：\(detail)"
        case .helperLaunchFailed(let detail):
            return "无法启动自动覆盖安装助手：\(detail)"
        }
    }
}

public struct PreparedAppUpdate: Equatable, Sendable {
    public let version: String
    public let stagedAppURL: URL
    public let targetAppURL: URL
    public let workDirURL: URL
    public let requiresAdminPrivileges: Bool
    public let signatureAssessment: SignatureTransitionAssessment
}

public enum AppUpdater {
    public static let expectedBundleIdentifier = "com.fovea.app"
    public static let expectedExecutableName = "Fovea"

    public static func evaluateInstallEligibility(
        bundleURL: URL = Bundle.main.bundleURL,
        fileManager: FileManager = .default,
        isWritable: ((String) -> Bool)? = nil
    ) -> InstallEligibility {
        let standardized = bundleURL.standardizedFileURL
        let path = standardized.path

        guard standardized.pathExtension.lowercased() == "app" else {
            return .ineligible(reason: "当前并非以 .app 应用包运行，请使用手动下载安装")
        }
        if path.contains("/AppTranslocation/") {
            return .ineligible(reason: "应用正在系统临时隔离路径运行，请先将其移入「应用程序」文件夹后再更新")
        }
        if path.hasPrefix("/Volumes/") {
            return .ineligible(reason: "应用正在只读磁盘映像中运行，请先拖入「应用程序」文件夹后再更新")
        }

        let parentPath = standardized.deletingLastPathComponent().path
        let checkWritable = isWritable ?? { fileManager.isWritableFile(atPath: $0) }
        let targetWritable = checkWritable(parentPath) && (!fileManager.fileExists(atPath: path) || checkWritable(path))
        return .eligible(targetAppURL: standardized, requiresAdminPrivileges: !targetWritable)
    }

    public static func parseSHA256Sums(_ text: String, matchingFileName: String?) -> String? {
        var entries: [(hash: String, name: String)] = []
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            guard let splitIndex = line.firstIndex(where: { $0 == " " || $0 == "\t" }) else { continue }

            let hash = String(line[..<splitIndex]).lowercased()
            guard hash.count == 64, hash.allSatisfy(\.isHexDigit) else { continue }

            var remainder = String(line[splitIndex...]).trimmingCharacters(in: .whitespaces)
            if remainder.hasPrefix("*") { remainder.removeFirst() }
            if remainder.hasPrefix("./") { remainder.removeFirst(2) }
            let baseName = URL(fileURLWithPath: remainder).lastPathComponent
            entries.append((hash: hash, name: baseName))
        }

        guard !entries.isEmpty else { return nil }
        if let target = matchingFileName, !target.isEmpty {
            let targetBase = URL(fileURLWithPath: target).lastPathComponent.lowercased()
            return entries.first(where: { $0.name.lowercased() == targetBase })?.hash
        }
        return entries.count == 1 ? entries[0].hash : nil
    }

    public static func sha256Hex(ofFile url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 65_536) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    public static func parseCodeSignIdentity(
        codesignDetails: String,
        designatedRequirement: String
    ) -> CodeSignIdentityKind {
        let detailsLower = codesignDetails.lowercased()
        let dr = designatedRequirement

        if detailsLower.contains("signature=adhoc") || dr.contains("cdhash ") {
            return .adHoc
        }
        if let ou = firstRegexMatch(in: dr, pattern: #"subject\.OU\]\s*=\s*"([A-Za-z0-9]+)""#) {
            return .appleTeam(teamID: ou)
        }
        if let team = firstRegexMatch(in: codesignDetails, pattern: #"(?m)^TeamIdentifier=([A-Za-z0-9]+)$"#),
           team.lowercased() != "not" {
            return .appleTeam(teamID: team)
        }
        if let leaf = firstRegexMatch(in: dr, pattern: #"certificate leaf\s*=\s*H"([0-9A-Fa-f]+)""#) {
            return .selfSigned(leafHash: leaf.lowercased())
        }
        return .unknown
    }

    public static func assessSignatureTransition(
        current: CodeSignIdentityKind,
        incoming: CodeSignIdentityKind
    ) -> SignatureTransitionAssessment {
        switch (current, incoming) {
        case (.appleTeam(let a), .appleTeam(let b)) where a == b:
            return .preserved
        case (.appleTeam(let a), .appleTeam(let b)):
            return .rejected(
                reason: "新版安装包的开发者团队标识（\(b)）与当前版本（\(a)）不一致，已阻止覆盖安装。"
            )
        case (.appleTeam, .adHoc), (.appleTeam, .selfSigned), (.appleTeam, .unknown):
            return .rejected(
                reason: "当前版本使用 Apple 开发者证书签名，拒绝降级覆盖为非同团队或临时签名安装包。"
            )
        case (.selfSigned(let a), .selfSigned(let b)) where a == b:
            return .preserved
        case (.selfSigned, .adHoc):
            return .warning(
                reason: "新版安装包使用临时（ad-hoc）签名，而当前版本使用固定证书签名。覆盖安装后，macOS 辅助功能权限可能需要重新授权一次。"
            )
        case (.selfSigned, _):
            return .warning(
                reason: "新版安装包与当前版本的代码签名证书不一致。覆盖安装后，macOS 辅助功能权限可能需要重新授权一次。"
            )
        case (.adHoc, .appleTeam), (.adHoc, .adHoc), (.unknown, .appleTeam), (.unknown, .adHoc):
            return .preserved
        case (.adHoc, .selfSigned), (.adHoc, .unknown), (.unknown, .selfSigned), (.unknown, .unknown):
            return .warning(
                reason: "新版安装包的代码签名来源未知或与当前签名不同，请确认发布来源后继续。"
            )
        }
    }

    public static func shellSingleQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    public static func sanitizeFileNameComponent(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed != ".",
              trimmed != "..",
              !trimmed.contains("/"),
              !trimmed.contains("\\"),
              !trimmed.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else {
            return nil
        }
        return trimmed
    }

    public static func buildInstallScript(
        pid: Int32,
        stagedAppPath: String,
        targetAppPath: String,
        workDirPath: String,
        requiresAdminPrivileges: Bool
    ) -> String {
        let qStaged = shellSingleQuote(stagedAppPath)
        let qTarget = shellSingleQuote(targetAppPath)
        let qWorkDir = shellSingleQuote(workDirPath)
        let targetParent = URL(fileURLWithPath: targetAppPath).deletingLastPathComponent().path
        let targetName = URL(fileURLWithPath: targetAppPath).lastPathComponent
        let backupPath = URL(fileURLWithPath: targetParent)
            .appendingPathComponent(".\(targetName).backup.\(pid)")
            .path
        let qBackup = shellSingleQuote(backupPath)

        let replaceBlock: String
        if requiresAdminPrivileges {
            // Copy into a root-owned 0700 directory and re-verify signature inside the privileged step
            // to close the TOCTOU window between user-space staging and admin approval.
            let privilegedCore = """
            set -euo pipefail
            umask 022
            ROOT_STAGE="$(/usr/bin/mktemp -d /tmp/fovea-root-stage.XXXXXX)"
            trap '/bin/rm -rf "$ROOT_STAGE"' EXIT
            /bin/chmod 0700 "$ROOT_STAGE"
            ROOT_APP="$ROOT_STAGE/Fovea.app"
            /usr/bin/ditto \(qStaged) "$ROOT_APP"
            /usr/sbin/chown -R root:admin "$ROOT_APP"
            /usr/bin/codesign --verify --deep --strict "$ROOT_APP"
            /usr/bin/xattr -dr com.apple.quarantine "$ROOT_APP" 2>/dev/null || true
            /bin/rm -rf \(qBackup)
            if [ -e \(qTarget) ]; then
              /bin/mv \(qTarget) \(qBackup)
            fi
            if /bin/mv "$ROOT_APP" \(qTarget); then
              /bin/rm -rf \(qBackup)
            else
              /bin/rm -rf \(qTarget) 2>/dev/null || true
              if [ -e \(qBackup) ]; then
                /bin/mv \(qBackup) \(qTarget)
              fi
              exit 1
            fi
            """
            let escapedForAppleScript = HiDPIOverrideCommand.appleScriptLiteral(privilegedCore)
            replaceBlock = """
            /usr/bin/osascript - <<'FOVEA_APPLESCRIPT' || true
            do shell script "\(escapedForAppleScript)" with administrator privileges
            FOVEA_APPLESCRIPT
            """
        } else {
            replaceBlock = """
            if (
              rm -rf \(qBackup)
              if [ -e \(qTarget) ]; then
                mv \(qTarget) \(qBackup)
              fi
              if mv \(qStaged) \(qTarget); then
                xattr -dr com.apple.quarantine \(qTarget) 2>/dev/null || true
                rm -rf \(qBackup)
              else
                rm -rf \(qTarget) 2>/dev/null || true
                if [ -e \(qBackup) ]; then
                  mv \(qBackup) \(qTarget)
                fi
                exit 1
              fi
            ); then
              :
            fi
            """
        }

        return """
        #!/bin/zsh
        set -euo pipefail

        cleanup() {
          rm -rf \(qWorkDir) 2>/dev/null || true
          rm -f "$0" 2>/dev/null || true
        }
        trap cleanup EXIT

        OLD_PID=\(pid)
        for _ in {1..50}; do
          if ! kill -0 "$OLD_PID" 2>/dev/null; then
            break
          fi
          sleep 0.2
        done

        if kill -0 "$OLD_PID" 2>/dev/null; then
          kill -TERM "$OLD_PID" 2>/dev/null || true
          sleep 1
        fi

        \(replaceBlock)

        /usr/bin/open -n \(qTarget) || true
        """
    }

    public static func verifyChecksumManifest(
        data: Data,
        httpStatusCode: Int?,
        archiveURL: URL
    ) throws {
        if let code = httpStatusCode, !(200...299).contains(code) {
            throw AppUpdateError.checksumVerificationFailed("校验文件下载返回 HTTP \(code)")
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw AppUpdateError.checksumVerificationFailed("校验文件编码无效")
        }
        let fileName = archiveURL.lastPathComponent
        guard let expectedHash = parseSHA256Sums(text, matchingFileName: fileName) else {
            throw AppUpdateError.checksumVerificationFailed("校验文件中未找到 \(fileName) 对应的哈希记录")
        }
        let actualHash = try sha256Hex(ofFile: archiveURL)
        guard actualHash == expectedHash else {
            throw AppUpdateError.checksumMismatch(expected: expectedHash, actual: actualHash)
        }
    }

    public static func inspectCodeSignIdentity(at appURL: URL) -> CodeSignIdentityKind {
        let details = runProcess("/usr/bin/codesign", arguments: ["-dvvv", appURL.path])
        let dr = runProcess("/usr/bin/codesign", arguments: ["-dr", "-", appURL.path])
        return parseCodeSignIdentity(
            codesignDetails: details.combinedOutput,
            designatedRequirement: dr.combinedOutput
        )
    }

    public static func verifyAppBundle(at appURL: URL) throws {
        let resourceValues = try? appURL.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard resourceValues?.isDirectory == true, resourceValues?.isSymbolicLink != true else {
            throw AppUpdateError.invalidAppBundle("应用包路径无效或为符号链接")
        }

        let infoPlistURL = appURL.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: infoPlistURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            throw AppUpdateError.invalidAppBundle("缺少或无法读取 Contents/Info.plist")
        }

        let bundleID = plist["CFBundleIdentifier"] as? String ?? ""
        guard bundleID == expectedBundleIdentifier else {
            throw AppUpdateError.invalidAppBundle("应用标识不匹配（期望 \(expectedBundleIdentifier)，实际 \(bundleID)）")
        }

        let executableName = plist["CFBundleExecutable"] as? String ?? ""
        guard executableName == expectedExecutableName else {
            throw AppUpdateError.invalidAppBundle("可执行文件名不匹配（期望 \(expectedExecutableName)，实际 \(executableName)）")
        }

        let executableURL = appURL.appendingPathComponent("Contents/MacOS/\(expectedExecutableName)")
        guard FileManager.default.isExecutableFile(atPath: executableURL.path) else {
            throw AppUpdateError.invalidAppBundle("缺少可执行文件 Contents/MacOS/\(expectedExecutableName)")
        }

        let verifyResult = runProcess("/usr/bin/codesign", arguments: ["--verify", "--deep", "--strict", appURL.path])
        guard verifyResult.exitCode == 0 else {
            let reason = verifyResult.combinedOutput.trimmingCharacters(in: .whitespacesAndNewlines)
            throw AppUpdateError.signatureVerificationFailed(reason.isEmpty ? "退出码 \(verifyResult.exitCode)" : reason)
        }

        let details = runProcess("/usr/bin/codesign", arguments: ["-dvvv", appURL.path])
        guard details.exitCode == 0,
              let signedID = firstRegexMatch(in: details.combinedOutput, pattern: #"(?m)^Identifier=(.+)$"#),
              signedID.trimmingCharacters(in: .whitespacesAndNewlines) == expectedBundleIdentifier else {
            throw AppUpdateError.signatureVerificationFailed("代码签名 Identifier 与 \(expectedBundleIdentifier) 不一致")
        }
    }

    public static func launchInstallerHelper(for prepared: PreparedAppUpdate) throws {
        let scriptContent = buildInstallScript(
            pid: ProcessInfo.processInfo.processIdentifier,
            stagedAppPath: prepared.stagedAppURL.path,
            targetAppPath: prepared.targetAppURL.path,
            workDirPath: prepared.workDirURL.path,
            requiresAdminPrivileges: prepared.requiresAdminPrivileges
        )

        let scriptURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("fovea-update-\(UUID().uuidString).sh")
        do {
            try scriptContent.write(to: scriptURL, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)
        } catch {
            throw AppUpdateError.helperLaunchFailed(error.localizedDescription)
        }

        let launcher = Process()
        launcher.executableURL = URL(fileURLWithPath: "/bin/zsh")
        launcher.arguments = [
            "-c",
            "nohup /bin/zsh \(shellSingleQuote(scriptURL.path)) >/dev/null 2>&1 </dev/null &"
        ]
        launcher.standardOutput = FileHandle.nullDevice
        launcher.standardError = FileHandle.nullDevice

        do {
            try launcher.run()
            launcher.waitUntilExit()
            guard launcher.terminationStatus == 0 else {
                throw AppUpdateError.helperLaunchFailed("启动器返回状态码 \(launcher.terminationStatus)")
            }
        } catch let err as AppUpdateError {
            throw err
        } catch {
            throw AppUpdateError.helperLaunchFailed(error.localizedDescription)
        }
    }

    fileprivate struct ProcessOutput {
        let exitCode: Int32
        let combinedOutput: String
    }

    fileprivate static func runProcess(
        _ executablePath: String,
        arguments: [String],
        timeout: TimeInterval = 60
    ) -> ProcessOutput {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executablePath)
        proc.arguments = arguments

        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe

        do {
            try proc.run()
        } catch {
            return ProcessOutput(exitCode: -1, combinedOutput: error.localizedDescription)
        }

        let readGroup = DispatchGroup()
        let outputLock = NSLock()
        var outputData = Data()
        readGroup.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            outputLock.withLock { outputData = data }
            readGroup.leave()
        }

        let exitSem = DispatchSemaphore(value: 0)
        proc.terminationHandler = { _ in exitSem.signal() }
        if !proc.isRunning {
            exitSem.signal()
        }

        let clampedTimeout = timeout.isFinite ? max(0.5, timeout) : 60
        let timedOut = exitSem.wait(timeout: .now() + clampedTimeout) == .timedOut
        if timedOut {
            proc.terminate()
            _ = exitSem.wait(timeout: .now() + 2.0)
            if proc.isRunning {
                kill(proc.processIdentifier, SIGKILL)
            }
            _ = readGroup.wait(timeout: .now() + 1.0)
            return ProcessOutput(exitCode: -1, combinedOutput: "子进程执行超时（\(Int(clampedTimeout))s）")
        }

        _ = readGroup.wait(timeout: .now() + 2.0)
        let data = outputLock.withLock { outputData }
        let text = String(data: data, encoding: .utf8) ?? ""
        return ProcessOutput(exitCode: proc.terminationStatus, combinedOutput: text)
    }

    private static func firstRegexMatch(in text: String, pattern: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: range),
              match.numberOfRanges > 1,
              let captureRange = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return String(text[captureRange])
    }
}

public final class AppUpdateDownloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let stateLock = NSLock()
    private var session: URLSession?
    private var downloadTask: URLSessionDownloadTask?
    private var progressHandler: (@Sendable (Double) -> Void)?
    private var completion: (@Sendable (Result<URL, Error>) -> Void)?
    private var destinationURL: URL?
    private var isCancelled = false

    public func download(
        from url: URL,
        to destinationURL: URL,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                stateLock.lock()
                if isCancelled || Task.isCancelled {
                    stateLock.unlock()
                    continuation.resume(throwing: AppUpdateError.cancelled)
                    return
                }
                if completion != nil {
                    stateLock.unlock()
                    continuation.resume(throwing: AppUpdateError.downloadFailed("已有正在进行的更新下载任务"))
                    return
                }
                self.destinationURL = destinationURL
                self.progressHandler = onProgress
                self.completion = { result in
                    switch result {
                    case .success(let savedURL):
                        continuation.resume(returning: savedURL)
                    case .failure(let error):
                        continuation.resume(throwing: error)
                    }
                }

                let config = URLSessionConfiguration.ephemeral
                config.timeoutIntervalForRequest = 30
                config.timeoutIntervalForResource = 300
                let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
                self.session = session

                var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
                request.setValue("Fovea-macOS/\(UpdateChecker.currentAppVersion)", forHTTPHeaderField: "User-Agent")

                let task = session.downloadTask(with: request)
                self.downloadTask = task
                stateLock.unlock()

                task.resume()
            }
        } onCancel: {
            self.cancel()
        }
    }

    public func cancel() {
        stateLock.lock()
        isCancelled = true
        let task = downloadTask
        let activeSession = session
        let cb = completion
        completion = nil
        progressHandler = nil
        downloadTask = nil
        session = nil
        stateLock.unlock()
        task?.cancel()
        activeSession?.invalidateAndCancel()
        cb?(.failure(AppUpdateError.cancelled))
    }

    public func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let nextURL = request.url, nextURL.scheme?.lowercased() == "https" else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }

    public func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let ratio = min(max(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite), 0), 1)
        stateLock.lock()
        let handler = progressHandler
        stateLock.unlock()
        handler?(ratio)
    }

    public func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        stateLock.lock()
        let dest = destinationURL
        stateLock.unlock()
        guard let dest else {
            finish(.failure(AppUpdateError.downloadFailed("未指定保存路径")))
            return
        }
        if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            finish(.failure(AppUpdateError.downloadFailed("服务器返回 HTTP \(http.statusCode)")))
            return
        }
        do {
            let fm = FileManager.default
            if fm.fileExists(atPath: dest.path) {
                try fm.removeItem(at: dest)
            }
            try fm.moveItem(at: location, to: dest)
            finish(.success(dest))
        } catch {
            finish(.failure(AppUpdateError.downloadFailed(error.localizedDescription)))
        }
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        stateLock.lock()
        let cancelled = isCancelled
        stateLock.unlock()
        if cancelled || (error as? URLError)?.code == .cancelled {
            finish(.failure(AppUpdateError.cancelled))
        } else {
            finish(.failure(AppUpdateError.downloadFailed(error.localizedDescription)))
        }
    }

    private func finish(_ result: Result<URL, Error>) {
        stateLock.lock()
        guard let cb = completion else {
            stateLock.unlock()
            return
        }
        completion = nil
        progressHandler = nil
        downloadTask = nil
        let activeSession = session
        session = nil
        stateLock.unlock()
        activeSession?.finishTasksAndInvalidate()
        cb(result)
    }

    public func downloadAndPrepare(
        version: String,
        downloadURL: URL,
        checksumURL: URL?,
        assetName: String?,
        currentBundleURL: URL = Bundle.main.bundleURL,
        onProgress: @escaping @Sendable (Double) -> Void,
        onPhaseVerify: @escaping @Sendable () -> Void
    ) async throws -> PreparedAppUpdate {
        let eligibility = AppUpdater.evaluateInstallEligibility(bundleURL: currentBundleURL)
        let targetAppURL: URL
        let requiresAdmin: Bool
        switch eligibility {
        case .eligible(let url, let admin):
            targetAppURL = url
            requiresAdmin = admin
        case .ineligible(let reason):
            throw AppUpdateError.ineligible(reason)
        }

        guard UpdateChecker.isTrustedReleaseURL(downloadURL) else {
            throw AppUpdateError.ineligible("更新下载地址不在受信任的 GitHub HTTPS 域名白名单中")
        }
        guard let checksumURL else {
            throw AppUpdateError.checksumVerificationFailed("发布包缺少 SHA256SUMS.txt 校验文件，请手动下载安装")
        }
        guard UpdateChecker.isTrustedReleaseURL(checksumURL) else {
            throw AppUpdateError.checksumVerificationFailed("校验文件地址不在受信任的 GitHub HTTPS 域名白名单中")
        }
        guard let safeVersion = AppUpdater.sanitizeFileNameComponent(version) else {
            throw AppUpdateError.ineligible("更新版本号包含非法路径字符")
        }

        let fm = FileManager.default
        let cachesRoot = fm.urls(for: .cachesDirectory, in: .userDomainMask).first ?? fm.temporaryDirectory
        let workDir = cachesRoot
            .appendingPathComponent("com.fovea.app/Updates/\(safeVersion)-\(UUID().uuidString)", isDirectory: true)
            .standardizedFileURL
        try fm.createDirectory(at: workDir, withIntermediateDirectories: true)

        let rawArchiveName = assetName ?? downloadURL.lastPathComponent
        let defaultArchiveName = "Fovea-\(safeVersion)-macOS.zip"
        let resolvedArchiveName: String
        if rawArchiveName.isEmpty {
            resolvedArchiveName = defaultArchiveName
        } else {
            guard let safeName = AppUpdater.sanitizeFileNameComponent(rawArchiveName) else {
                try? fm.removeItem(at: workDir)
                throw AppUpdateError.ineligible("更新归档文件名包含非法路径字符")
            }
            resolvedArchiveName = safeName
        }
        guard resolvedArchiveName.lowercased().hasSuffix(".zip") else {
            try? fm.removeItem(at: workDir)
            throw AppUpdateError.ineligible("当前发布包并非 .zip 归档，请手动下载安装")
        }
        let archiveURL = workDir.appendingPathComponent(resolvedArchiveName).standardizedFileURL
        guard archiveURL.path.hasPrefix(workDir.path + "/") else {
            try? fm.removeItem(at: workDir)
            throw AppUpdateError.ineligible("更新归档目标路径越界")
        }

        do {
            _ = try await download(from: downloadURL, to: archiveURL, onProgress: onProgress)
            onPhaseVerify()

            var req = URLRequest(url: checksumURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
            req.setValue("Fovea-macOS/\(UpdateChecker.currentAppVersion)", forHTTPHeaderField: "User-Agent")
            let data: Data
            let resp: URLResponse
            do {
                (data, resp) = try await URLSession.shared.data(for: req)
            } catch {
                throw AppUpdateError.checksumVerificationFailed(error.localizedDescription)
            }
            let statusCode = (resp as? HTTPURLResponse)?.statusCode
            try Task.checkCancellation()

            let prepared: PreparedAppUpdate = try await Self.runOffCooperativePool {
                let fm = FileManager.default
                try AppUpdater.verifyChecksumManifest(
                    data: data,
                    httpStatusCode: statusCode,
                    archiveURL: archiveURL
                )

                let extractDir = workDir.appendingPathComponent("extracted", isDirectory: true)
                try fm.createDirectory(at: extractDir, withIntermediateDirectories: true)
                let unzip = AppUpdater.runProcess("/usr/bin/ditto", arguments: ["-x", "-k", archiveURL.path, extractDir.path])
                guard unzip.exitCode == 0 else {
                    throw AppUpdateError.extractionFailed(unzip.combinedOutput.trimmingCharacters(in: .whitespacesAndNewlines))
                }

                let extractedItems = (try? fm.contentsOfDirectory(
                    at: extractDir,
                    includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey]
                )) ?? []
                guard let extractedApp = extractedItems.first(where: { item in
                    guard item.pathExtension.lowercased() == "app" else { return false }
                    let vals = try? item.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                    return vals?.isDirectory == true && vals?.isSymbolicLink != true
                }) else {
                    throw AppUpdateError.invalidAppBundle("压缩包内未找到有效的 .app 应用包")
                }

                try AppUpdater.verifyAppBundle(at: extractedApp)

                let currentSign = AppUpdater.inspectCodeSignIdentity(at: targetAppURL)
                let incomingSign = AppUpdater.inspectCodeSignIdentity(at: extractedApp)
                let assessment = AppUpdater.assessSignatureTransition(current: currentSign, incoming: incomingSign)
                if case .rejected(let reason) = assessment {
                    throw AppUpdateError.signatureVerificationFailed(reason)
                }

                let stagedURL = workDir.appendingPathComponent("Fovea.app", isDirectory: true)
                if fm.fileExists(atPath: stagedURL.path) {
                    try fm.removeItem(at: stagedURL)
                }
                try fm.moveItem(at: extractedApp, to: stagedURL)

                return PreparedAppUpdate(
                    version: safeVersion,
                    stagedAppURL: stagedURL,
                    targetAppURL: targetAppURL,
                    workDirURL: workDir,
                    requiresAdminPrivileges: requiresAdmin,
                    signatureAssessment: assessment
                )
            }
            return prepared
        } catch is CancellationError {
            try? fm.removeItem(at: workDir)
            throw AppUpdateError.cancelled
        } catch {
            try? fm.removeItem(at: workDir)
            throw error
        }
    }

    private static func runOffCooperativePool<T: Sendable>(
        _ work: @escaping @Sendable () throws -> T
    ) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    continuation.resume(returning: try work())
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}
