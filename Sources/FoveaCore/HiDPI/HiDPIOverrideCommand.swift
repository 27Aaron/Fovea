import Foundation

public enum HiDPIOverrideError: Error, LocalizedError, Equatable, Sendable {
    case invalidVendorOrProduct
    case emptyScaledModes
    case invalidModeByteLength(index: Int, count: Int)
    case invalidModeDimensions(index: Int, width: UInt32, height: UInt32)
    case invalidRootPath(String)
    case invalidOwner(String)
    case plistSerializationFailed

    public var errorDescription: String? {
        switch self {
        case .invalidVendorOrProduct:
            return "Display vendor ID and product ID must both be non-zero."
        case .emptyScaledModes:
            return "At least one HiDPI scaled mode must be supplied."
        case .invalidModeByteLength(let index, let count):
            return "Scaled mode at index \(index) must be 8 bytes, got \(count)."
        case .invalidModeDimensions(let index, let width, let height):
            return "Scaled mode at index \(index) has invalid backing dimensions \(width)x\(height)."
        case .invalidRootPath(let path):
            return "Invalid overrides root path: \(path)"
        case .invalidOwner(let owner):
            return "Invalid file owner specification: \(owner)"
        case .plistSerializationFailed:
            return "Failed to serialize HiDPI override plist."
        }
    }
}

public enum HiDPIOverrideCommand {
    public static let defaultOverridesRoot = "/Library/Displays/Contents/Resources/Overrides"
    public static let defaultOwner = "root:wheel"

    private static let minBackingWidth: UInt32 = 640
    private static let minBackingHeight: UInt32 = 480
    private static let maxBackingDimension: UInt32 = 16_384

    public static func overrideDirectoryURL(
        vendor: UInt32,
        root: String = defaultOverridesRoot
    ) -> URL {
        URL(fileURLWithPath: root, isDirectory: true)
            .appendingPathComponent(String(format: "DisplayVendorID-%x", vendor), isDirectory: true)
    }

    public static func overrideFileURL(
        vendor: UInt32,
        product: UInt32,
        root: String = defaultOverridesRoot
    ) -> URL {
        overrideDirectoryURL(vendor: vendor, root: root)
            .appendingPathComponent(String(format: "DisplayProductID-%x", product), isDirectory: false)
    }

    public static func validateScaledModes(_ scaledModes: [Data]) throws {
        guard !scaledModes.isEmpty else {
            throw HiDPIOverrideError.emptyScaledModes
        }
        for (index, entry) in scaledModes.enumerated() {
            guard entry.count == 8 else {
                throw HiDPIOverrideError.invalidModeByteLength(index: index, count: entry.count)
            }
            let width = readUInt32BE(entry, offset: 0)
            let height = readUInt32BE(entry, offset: 4)
            guard width >= minBackingWidth,
                  height >= minBackingHeight,
                  width <= maxBackingDimension,
                  height <= maxBackingDimension else {
                throw HiDPIOverrideError.invalidModeDimensions(index: index, width: width, height: height)
            }
        }
    }

    public static func buildOverridePlistData(
        vendor: UInt32,
        product: UInt32,
        scaledModes: [Data]
    ) throws -> Data {
        guard vendor != 0, product != 0 else {
            throw HiDPIOverrideError.invalidVendorOrProduct
        }
        try validateScaledModes(scaledModes)

        let plistDict: [String: Any] = [
            "DisplayVendorID": NSNumber(value: vendor),
            "DisplayProductID": NSNumber(value: product),
            "scale-resolutions": scaledModes
        ]

        guard PropertyListSerialization.propertyList(plistDict, isValidFor: .xml) else {
            throw HiDPIOverrideError.plistSerializationFailed
        }
        do {
            return try PropertyListSerialization.data(
                fromPropertyList: plistDict,
                format: .xml,
                options: 0
            )
        } catch {
            throw HiDPIOverrideError.plistSerializationFailed
        }
    }

    /// Returns an atomic shell script that writes `scale-resolutions` while preserving unrelated plist keys; pass `owner: nil` to skip `chown`.
    public static func install(
        vendor: UInt32,
        product: UInt32,
        scaledModes: [Data],
        root: String = defaultOverridesRoot,
        owner: String? = defaultOwner
    ) throws -> String {
        try validateRootPath(root)
        try validateOwner(owner)

        let plistData = try buildOverridePlistData(
            vendor: vendor,
            product: product,
            scaledModes: scaledModes
        )
        let base64Plist = plistData.base64EncodedString()
        let vendorDirName = String(format: "DisplayVendorID-%x", vendor)
        let productFileName = String(format: "DisplayProductID-%x", product)

        let quotedRoot = shellSingleQuote(root)
        let chownFileCmd = owner.map { "/usr/sbin/chown -h \(shellSingleQuote($0)) \"$TMP_COMMIT\"" } ?? ":"
        let chownDirCmd = owner.map { "/usr/sbin/chown -h \(shellSingleQuote($0)) \"$VENDOR_DIR\"" } ?? ":"
        let verifyDirTrustCmd = owner != nil
            ? """
            if [ -z "$(/usr/bin/find "$VENDOR_DIR" -maxdepth 0 -user 0 ! -perm +022 2>/dev/null)" ]; then
                echo "Refusing untrusted vendor directory permissions: $VENDOR_DIR" >&2
                exit 1
            fi
            """
            : ":"

        return """
        set -euo pipefail
        umask 022

        ROOT=\(quotedRoot)
        VENDOR_DIR="$ROOT/\(vendorDirName)"
        TARGET="$VENDOR_DIR/\(productFileName)"

        if [ -L "$ROOT" ]; then
            echo "Refusing symlink overrides root: $ROOT" >&2
            exit 1
        fi
        /bin/mkdir -p "$ROOT"
        if [ -L "$ROOT" ] || [ ! -d "$ROOT" ]; then
            echo "Invalid overrides root: $ROOT" >&2
            exit 1
        fi

        if [ -L "$VENDOR_DIR" ]; then
            echo "Refusing symlink vendor directory: $VENDOR_DIR" >&2
            exit 1
        fi
        CREATED_DIR=0
        if [ ! -d "$VENDOR_DIR" ]; then
            /bin/mkdir -p "$VENDOR_DIR"
            /bin/chmod 0755 "$VENDOR_DIR"
            CREATED_DIR=1
        fi
        if [ -L "$VENDOR_DIR" ] || [ ! -d "$VENDOR_DIR" ]; then
            echo "Invalid vendor directory: $VENDOR_DIR" >&2
            exit 1
        fi
        if [ "$CREATED_DIR" -eq 1 ]; then
            \(chownDirCmd)
        fi
        \(verifyDirTrustCmd)

        if [ -L "$TARGET" ] || [ -d "$TARGET" ]; then
            echo "Refusing non-regular target path: $TARGET" >&2
            exit 1
        fi

        STAGE_DIR="$(/usr/bin/mktemp -d /tmp/fovea-hidpi-stage.XXXXXX)"
        TMP_COMMIT="$(/usr/bin/mktemp "$VENDOR_DIR/.fovea-hidpi-commit.XXXXXX")"
        trap '[ -n "$STAGE_DIR" ] && /bin/rm -rf "$STAGE_DIR"; [ -n "$TMP_COMMIT" ] && /bin/rm -f "$TMP_COMMIT"' EXIT
        /bin/chmod 0700 "$STAGE_DIR"
        TMP_INCOMING="$STAGE_DIR/incoming.plist"
        TMP_MERGED="$STAGE_DIR/merged.plist"

        printf '%s' '\(base64Plist)' | /usr/bin/base64 -d > "$TMP_INCOMING"
        /usr/bin/plutil -lint -s "$TMP_INCOMING"

        if [ -f "$TARGET" ] && [ ! -L "$TARGET" ] && /usr/bin/plutil -lint -s "$TARGET" >/dev/null 2>&1; then
            /bin/cp -P "$TARGET" "$TMP_MERGED"
            /usr/bin/plutil -convert xml1 "$TMP_MERGED"
            /usr/libexec/PlistBuddy -c 'Delete :scale-resolutions' "$TMP_MERGED" >/dev/null 2>&1 || true
            (cd "$STAGE_DIR" && /usr/libexec/PlistBuddy -c "Merge incoming.plist" "$TMP_MERGED" >/dev/null)
            /usr/bin/plutil -convert xml1 "$TMP_MERGED"
        else
            /bin/cp -P "$TMP_INCOMING" "$TMP_MERGED"
        fi

        /usr/bin/plutil -lint -s "$TMP_MERGED"
        /bin/cp -P "$TMP_MERGED" "$TMP_COMMIT"
        /bin/chmod 0644 "$TMP_COMMIT"
        \(chownFileCmd)

        if [ -L "$TARGET" ] || [ -d "$TARGET" ]; then
            echo "Refusing symlink or directory target before commit: $TARGET" >&2
            exit 1
        fi
        /bin/mv -f "$TMP_COMMIT" "$TARGET"
        TMP_COMMIT=""
        """
    }

    /// Returns an atomic shell script that removes `scale-resolutions`, deleting the plist and empty vendor directory when no unrelated keys remain.
    public static func remove(
        vendor: UInt32,
        product: UInt32,
        root: String = defaultOverridesRoot,
        owner: String? = defaultOwner
    ) throws -> String {
        guard vendor != 0, product != 0 else {
            throw HiDPIOverrideError.invalidVendorOrProduct
        }
        try validateRootPath(root)
        try validateOwner(owner)

        let vendorDirName = String(format: "DisplayVendorID-%x", vendor)
        let productFileName = String(format: "DisplayProductID-%x", product)
        let quotedRoot = shellSingleQuote(root)
        let chownFileCmd = owner.map { "/usr/sbin/chown -h \(shellSingleQuote($0)) \"$TMP_CLEAN\"" } ?? ":"

        return """
        set -euo pipefail
        umask 022

        ROOT=\(quotedRoot)
        VENDOR_DIR="$ROOT/\(vendorDirName)"
        TARGET="$VENDOR_DIR/\(productFileName)"

        if [ -L "$ROOT" ] || [ -L "$VENDOR_DIR" ]; then
            echo "Refusing symlink override directory" >&2
            exit 1
        fi
        if [ -L "$TARGET" ] || [ -d "$TARGET" ]; then
            echo "Refusing symlink or directory target: $TARGET" >&2
            exit 1
        fi
        if [ ! -f "$TARGET" ]; then
            exit 0
        fi

        /usr/bin/plutil -lint -s "$TARGET"

        STAGE_DIR="$(/usr/bin/mktemp -d /tmp/fovea-hidpi-remove.XXXXXX)"
        trap '[ -n "$STAGE_DIR" ] && /bin/rm -rf "$STAGE_DIR"' EXIT
        /bin/chmod 0700 "$STAGE_DIR"
        TMP_CLEAN="$STAGE_DIR/clean.plist"
        TMP_CHECK="$STAGE_DIR/check.plist"
        TMP_PRINT="$STAGE_DIR/print.txt"

        /bin/cp -P "$TARGET" "$TMP_CLEAN"
        /usr/bin/plutil -convert xml1 "$TMP_CLEAN"
        /usr/libexec/PlistBuddy -c 'Delete :scale-resolutions' "$TMP_CLEAN" >/dev/null 2>&1 || true

        /bin/cp -P "$TMP_CLEAN" "$TMP_CHECK"
        /usr/libexec/PlistBuddy -c 'Delete :DisplayVendorID' "$TMP_CHECK" >/dev/null 2>&1 || true
        /usr/libexec/PlistBuddy -c 'Delete :DisplayProductID' "$TMP_CHECK" >/dev/null 2>&1 || true

        /usr/libexec/PlistBuddy -c 'Print' "$TMP_CHECK" > "$TMP_PRINT"
        if /usr/bin/awk 'NR>1 && $0 !~ /^[[:space:]]*}[[:space:]]*$/ && NF>0 { found=1 } END { exit !found }' "$TMP_PRINT"; then
            /usr/bin/plutil -lint -s "$TMP_CLEAN"
            /bin/chmod 0644 "$TMP_CLEAN"
            \(chownFileCmd)
            if [ -L "$TARGET" ] || [ -d "$TARGET" ]; then
                echo "Refusing symlink or directory target before commit: $TARGET" >&2
                exit 1
            fi
            /bin/mv -f "$TMP_CLEAN" "$TARGET"
        else
            /bin/rm -f "$TARGET"
            /bin/rmdir "$VENDOR_DIR" 2>/dev/null || true
        fi
        """
    }

    public static func appleScriptLiteral(_ script: String) -> String {
        var result = ""
        result.reserveCapacity(script.unicodeScalars.count + 32)
        for scalar in script.unicodeScalars {
            switch scalar.value {
            case 0x005C: // backslash
                result.append("\\\\")
            case 0x0022: // double quote
                result.append("\\\"")
            case 0x000A: // LF
                result.append("\\n")
            case 0x000D: // CR
                result.append("\\r")
            case 0x0009: // tab
                result.append("\\t")
            case 0x0000, 0x2028, 0x2029:
                continue
            default:
                result.unicodeScalars.append(scalar)
            }
        }
        return result
    }

    internal static func shellSingleQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func validateRootPath(_ root: String) throws {
        guard !root.isEmpty,
              root != "/",
              root.hasPrefix("/"),
              !root.hasSuffix("/"),
              !root.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else {
            throw HiDPIOverrideError.invalidRootPath(root)
        }
        let components = root.split(separator: "/")
        guard !components.contains("..") else {
            throw HiDPIOverrideError.invalidRootPath(root)
        }
    }

    private static func validateOwner(_ owner: String?) throws {
        guard let owner else { return }
        let parts = owner.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2,
              !parts[0].isEmpty,
              !parts[1].isEmpty else {
            throw HiDPIOverrideError.invalidOwner(owner)
        }
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-")
        for part in parts {
            guard part.unicodeScalars.allSatisfy({ allowed.contains($0) }) else {
                throw HiDPIOverrideError.invalidOwner(owner)
            }
        }
    }

    private static func readUInt32BE(_ data: Data, offset: Int) -> UInt32 {
        let b0 = UInt32(data[data.startIndex + offset]) << 24
        let b1 = UInt32(data[data.startIndex + offset + 1]) << 16
        let b2 = UInt32(data[data.startIndex + offset + 2]) << 8
        let b3 = UInt32(data[data.startIndex + offset + 3])
        return b0 | b1 | b2 | b3
    }
}
