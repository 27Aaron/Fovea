import XCTest
import Foundation
import CTemotoBridge

final class ArchitectureGuardTests: XCTestCase {
    private static var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    func testCGSDisplayModeDescriptionABISize() {
        XCTAssertEqual(MemoryLayout<CGSDisplayModeDescription>.size, 212)
    }

    func testInfoPlistBundleMetadata() throws {
        let plistURL = Self.repoRoot.appendingPathComponent("Resources/Info.plist")
        let data = try Data(contentsOf: plistURL)
        let parsed = try PropertyListSerialization.propertyList(from: data, format: nil)
        let dict = try XCTUnwrap(parsed as? [String: Any])

        XCTAssertEqual(dict["LSUIElement"] as? Bool, true)
        XCTAssertEqual(dict["NSHighResolutionCapable"] as? Bool, true)
        XCTAssertEqual(dict["CFBundleIdentifier"] as? String, "com.temoto.app")
    }

    func testZeroSwiftUIImportsAcrossSources() throws {
        let files = try Self.sourceFiles(under: "Sources", extensions: ["swift"])
        XCTAssertFalse(files.isEmpty)
        let pattern = try NSRegularExpression(pattern: #"\bimport\s+SwiftUI\b"#)

        for file in files {
            let source = try String(contentsOf: file, encoding: .utf8)
            for segment in Self.lexSwift(source) where segment.kind == .code {
                let range = NSRange(segment.text.startIndex..<segment.text.endIndex, in: segment.text)
                if pattern.firstMatch(in: segment.text, range: range) != nil {
                    XCTFail("Forbidden SwiftUI import in \(Self.relativePath(file)):\(segment.startLine)")
                }
            }
        }
    }

    func testZeroStockNSPopUpButtonInUI() throws {
        let files = try Self.sourceFiles(under: "Sources/Temoto", extensions: ["swift"])
        XCTAssertFalse(files.isEmpty)
        let pattern = try NSRegularExpression(pattern: #"\bNSPopUpButton\b"#)

        for file in files {
            let source = try String(contentsOf: file, encoding: .utf8)
            for segment in Self.lexSwift(source) where segment.kind == .code {
                let range = NSRange(segment.text.startIndex..<segment.text.endIndex, in: segment.text)
                if pattern.firstMatch(in: segment.text, range: range) != nil {
                    XCTFail("Stock NSPopUpButton in \(Self.relativePath(file)):\(segment.startLine)")
                }
            }
        }
    }

    func testAlignmentOverlayRemainsZeroTCC() throws {
        let files = try Self.sourceFiles(under: "Sources/Temoto/Alignment", extensions: ["swift"])
        XCTAssertFalse(files.isEmpty)
        let pattern = try NSRegularExpression(
            pattern: #"\b(AXIsProcessTrusted\w*|CGEventTap\w*|addGlobalMonitorForEvents|ApplicationServices)\b"#
        )

        for file in files {
            let source = try String(contentsOf: file, encoding: .utf8)
            for segment in Self.lexSwift(source) where segment.kind == .code {
                let range = NSRange(segment.text.startIndex..<segment.text.endIndex, in: segment.text)
                if let match = pattern.firstMatch(in: segment.text, range: range),
                   let tokenRange = Range(match.range, in: segment.text) {
                    XCTFail(
                        "Forbidden TCC/AX API '\(segment.text[tokenRange])' in \(Self.relativePath(file)):\(segment.startLine)"
                    )
                }
            }
        }
    }

    func testCommentsContainNoMarkBannersOrCJKAcrossSources() throws {
        let files = try Self.sourceFiles(under: "Sources", extensions: ["swift", "h", "m"])
        XCTAssertFalse(files.isEmpty)
        let markRegex = try NSRegularExpression(pattern: #"^\s*//\s*MARK\s*:"#)

        for file in files {
            let source = try String(contentsOf: file, encoding: .utf8)
            let isSwift = file.pathExtension == "swift"
            for segment in Self.lex(source, isSwift: isSwift) where segment.kind == .comment {
                let lines = segment.text.split(separator: "\n", omittingEmptySubsequences: false)
                for (offset, rawLine) in lines.enumerated() {
                    let lineText = String(rawLine)
                    let lineNo = segment.startLine + offset
                    let nsRange = NSRange(lineText.startIndex..<lineText.endIndex, in: lineText)
                    if markRegex.firstMatch(in: lineText, range: nsRange) != nil {
                        XCTFail("Decorative MARK banner in \(Self.relativePath(file)):\(lineNo)")
                    }
                    if Self.containsCJK(lineText) {
                        XCTFail("Non-English CJK comment in \(Self.relativePath(file)):\(lineNo): \(lineText.trimmingCharacters(in: .whitespaces))")
                    }
                }
            }
        }
    }

    func testTemotoSpaceConstantsAreStrictMultiplesOfFour() throws {
        let tokensURL = Self.repoRoot.appendingPathComponent("Sources/Temoto/Components/TemotoDesignTokens.swift")
        let source = try String(contentsOf: tokensURL, encoding: .utf8)

        let blockPattern = try NSRegularExpression(
            pattern: #"enum\s+TemotoSpace\s*\{([^}]*)\}"#,
            options: [.dotMatchesLineSeparators]
        )
        let fullRange = NSRange(source.startIndex..<source.endIndex, in: source)
        let blockMatch = try XCTUnwrap(blockPattern.firstMatch(in: source, range: fullRange))
        let bodyRange = try XCTUnwrap(Range(blockMatch.range(at: 1), in: source))
        let body = String(source[bodyRange])

        let entryPattern = try NSRegularExpression(
            pattern: #"static\s+let\s+(x\d+)\s*:\s*CGFloat\s*=\s*(\d+(?:\.\d+)?)"#
        )
        let bodyNSRange = NSRange(body.startIndex..<body.endIndex, in: body)
        let matches = entryPattern.matches(in: body, range: bodyNSRange)

        var parsed: [String: Int] = [:]
        for match in matches {
            let keyRange = try XCTUnwrap(Range(match.range(at: 1), in: body))
            let valRange = try XCTUnwrap(Range(match.range(at: 2), in: body))
            let key = String(body[keyRange])
            let rawValue = try XCTUnwrap(Double(body[valRange]))
            let intValue = Int(rawValue)
            XCTAssertEqual(Double(intValue), rawValue, "TemotoSpace.\(key) must be an integer")
            XCTAssertEqual(intValue % 4, 0, "TemotoSpace.\(key)=\(intValue) must be a multiple of 4")
            parsed[key] = intValue
        }

        XCTAssertEqual(
            parsed,
            ["x1": 4, "x2": 8, "x3": 12, "x4": 16, "x5": 20, "x6": 24]
        )
    }

    func testSettingsWindowPreservesFixedDimensions() throws {
        let settingsURL = Self.repoRoot.appendingPathComponent("Sources/Temoto/Settings/SettingsWindowController.swift")
        let source = try String(contentsOf: settingsURL, encoding: .utf8)
        let codeOnly = Self.lexSwift(source)
            .filter { $0.kind == .code }
            .map(\.text)
            .joined()

        let fixedSizePattern = try NSRegularExpression(
            pattern: #"NSSize\s*\(\s*width\s*:\s*560\s*,\s*height\s*:\s*416\s*\)"#
        )
        let resizePattern = try NSRegularExpression(pattern: #"\bresizeWindow\b"#)
        let nsRange = NSRange(codeOnly.startIndex..<codeOnly.endIndex, in: codeOnly)

        XCTAssertNotNil(
            fixedSizePattern.firstMatch(in: codeOnly, range: nsRange),
            "SettingsWindowController must declare fixed 560x416 content size"
        )
        XCTAssertNil(
            resizePattern.firstMatch(in: codeOnly, range: nsRange),
            "SettingsWindowController must not re-introduce per-tab resizeWindow"
        )
    }

    private enum SegmentKind {
        case code
        case comment
    }

    private struct Segment {
        let kind: SegmentKind
        let startLine: Int
        let text: String
    }

    private static func relativePath(_ url: URL) -> String {
        let rootPath = repoRoot.path
        if url.path.hasPrefix(rootPath + "/") {
            return String(url.path.dropFirst(rootPath.count + 1))
        }
        return url.path
    }

    private static func sourceFiles(under subpath: String, extensions: Set<String>) throws -> [URL] {
        let base = repoRoot.appendingPathComponent(subpath)
        guard let enumerator = FileManager.default.enumerator(
            at: base,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        var results: [URL] = []
        for case let url as URL in enumerator {
            if extensions.contains(url.pathExtension) {
                results.append(url)
            }
        }
        return results.sorted { $0.path < $1.path }
    }

    private static func containsCJK(_ text: String) -> Bool {
        for scalar in text.unicodeScalars {
            let v = scalar.value
            if (0x3400...0x4DBF).contains(v)
                || (0x4E00...0x9FFF).contains(v)
                || (0xF900...0xFAFF).contains(v)
                || (0x3001...0x303F).contains(v)
                || (0xFF01...0xFF60).contains(v) {
                return true
            }
        }
        return false
    }

    private static func lexSwift(_ source: String) -> [Segment] {
        lex(source, isSwift: true)
    }

    private static func lex(_ source: String, isSwift: Bool) -> [Segment] {
        let chars = Array(source)
        let n = chars.count
        var i = 0
        var line = 1
        var segments: [Segment] = []
        var codeBuf: [Character] = []
        var codeStartLine = 1

        func flushCode() {
            if !codeBuf.isEmpty {
                segments.append(Segment(kind: .code, startLine: codeStartLine, text: String(codeBuf)))
                codeBuf.removeAll(keepingCapacity: true)
            }
        }

        while i < n {
            let ch = chars[i]

            if ch == "/", i + 1 < n, chars[i + 1] == "/" {
                flushCode()
                let start = i
                let startLine = line
                while i < n, chars[i] != "\n" { i += 1 }
                segments.append(Segment(kind: .comment, startLine: startLine, text: String(chars[start..<i])))
                continue
            }

            if ch == "/", i + 1 < n, chars[i + 1] == "*" {
                flushCode()
                let start = i
                let startLine = line
                i += 2
                var depth = 1
                while i < n, depth > 0 {
                    if chars[i] == "\n" {
                        line += 1
                        i += 1
                    } else if isSwift, chars[i] == "/", i + 1 < n, chars[i + 1] == "*" {
                        depth += 1
                        i += 2
                    } else if chars[i] == "*", i + 1 < n, chars[i + 1] == "/" {
                        depth -= 1
                        i += 2
                    } else {
                        i += 1
                    }
                }
                segments.append(Segment(kind: .comment, startLine: startLine, text: String(chars[start..<i])))
                continue
            }

            if isSwift, ch == "#" {
                var j = i
                while j < n, chars[j] == "#" { j += 1 }
                let hashCount = j - i
                if j < n, chars[j] == "\"" {
                    let isMulti = j + 2 < n && chars[j + 1] == "\"" && chars[j + 2] == "\""
                    i = isMulti ? j + 3 : j + 1
                    while i < n {
                        if chars[i] == "\"" {
                            let quoteLen = isMulti ? 3 : 1
                            if i + quoteLen + hashCount <= n {
                                let quotesMatch = (0..<quoteLen).allSatisfy { chars[i + $0] == "\"" }
                                let hashesMatch = (0..<hashCount).allSatisfy { chars[i + quoteLen + $0] == "#" }
                                if quotesMatch && hashesMatch {
                                    i += quoteLen + hashCount
                                    break
                                }
                            }
                        }
                        if chars[i] == "\n" { line += 1 }
                        i += 1
                    }
                    codeBuf.append(" ")
                    continue
                }
            }

            if ch == "\"" {
                if isSwift, i + 2 < n, chars[i + 1] == "\"", chars[i + 2] == "\"" {
                    i += 3
                    while i < n {
                        if chars[i] == "\\" {
                            if i + 1 < n, chars[i + 1] == "\n" { line += 1 }
                            i += 2
                            continue
                        }
                        if i + 2 < n, chars[i] == "\"", chars[i + 1] == "\"", chars[i + 2] == "\"" {
                            i += 3
                            break
                        }
                        if chars[i] == "\n" { line += 1 }
                        i += 1
                    }
                    codeBuf.append(" ")
                    continue
                }
                i += 1
                while i < n {
                    if chars[i] == "\\" {
                        if isSwift, i + 1 < n, chars[i + 1] == "(" {
                            i += 2
                            var pdepth = 1
                            while i < n, pdepth > 0 {
                                let c2 = chars[i]
                                if c2 == "\n" {
                                    line += 1
                                    i += 1
                                } else if c2 == "\"" {
                                    i += 1
                                    while i < n, chars[i] != "\"" {
                                        if chars[i] == "\\" {
                                            i += 2
                                        } else {
                                            if chars[i] == "\n" { line += 1 }
                                            i += 1
                                        }
                                    }
                                    if i < n { i += 1 }
                                } else if c2 == "(" {
                                    pdepth += 1
                                    i += 1
                                } else if c2 == ")" {
                                    pdepth -= 1
                                    i += 1
                                } else {
                                    i += 1
                                }
                            }
                            continue
                        }
                        i += 2
                        continue
                    }
                    if chars[i] == "\"" {
                        i += 1
                        break
                    }
                    if chars[i] == "\n" {
                        line += 1
                        i += 1
                        break
                    }
                    i += 1
                }
                codeBuf.append(" ")
                continue
            }

            if !isSwift, ch == "'" {
                i += 1
                while i < n {
                    if chars[i] == "\\" {
                        i += 2
                        continue
                    }
                    if chars[i] == "'" {
                        i += 1
                        break
                    }
                    if chars[i] == "\n" {
                        line += 1
                        i += 1
                        break
                    }
                    i += 1
                }
                codeBuf.append(" ")
                continue
            }

            if codeBuf.isEmpty { codeStartLine = line }
            codeBuf.append(ch)
            if ch == "\n" { line += 1 }
            i += 1
        }

        flushCode()
        return segments
    }
}
