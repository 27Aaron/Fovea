#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RUN_FULL=0
SCRATCH_PATH=""

usage() {
    cat <<EOF
Usage: $(basename "$0") [options]

Options:
  --full                 Also run swift test and dual-arch (arm64 + x86_64) builds
  --root <path>          Override repository root directory
  --scratch-path <path>  Custom SwiftPM scratch path for --full builds
  -h, --help             Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --full)
            RUN_FULL=1
            shift
            ;;
        --root)
            ROOT_DIR="$2"
            shift 2
            ;;
        --scratch-path)
            SCRATCH_PATH="$2"
            shift 2
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "Unknown option: $1" >&2
            usage >&2
            exit 1
            ;;
    esac
done

ROOT_DIR="$(cd "${ROOT_DIR}" && pwd)"

echo "==> Running Fovea static & policy checks (${ROOT_DIR})..."

python3 - "${ROOT_DIR}" <<'PY'
import os
import plistlib
import re
import subprocess
import sys

root = os.path.abspath(sys.argv[1])
violations = []

def add_violation(rel_path, line_no, rule, detail):
    violations.append(f"{rel_path}:{line_no}: [{rule}] {detail}")

def iter_files(subdir, exts):
    base = os.path.join(root, subdir)
    if not os.path.isdir(base):
        return
    for dirpath, dirnames, filenames in os.walk(base):
        dirnames[:] = sorted(d for d in dirnames if d not in {".git", ".build", "dist", ".swiftpm"})
        for name in sorted(filenames):
            if any(name.endswith(ext) for ext in exts):
                full = os.path.join(dirpath, name)
                yield os.path.relpath(full, root), full

CJK_RE = re.compile(r"[\u3400-\u4dbf\u4e00-\u9fff\uf900-\ufaff\u3001-\u303f\uff01-\uff60]")
MARK_RE = re.compile(r"^\s*//\s*MARK\s*:")
SWIFTUI_IMPORT_RE = re.compile(r"\bimport\s+SwiftUI\b")
POPUP_RE = re.compile(r"\bNSPopUpButton\b")
ALIGNMENT_TCC_RE = re.compile(
    r"\b(AXIsProcessTrusted\w*|CGEventTap\w*|addGlobalMonitorForEvents|ApplicationServices)\b"
)
FORBIDDEN_PATTERNS = [
    ("brand-leak", re.compile(r"\bCrisp\b")),
    ("brand-leak", re.compile(r"\bTemoto\b", re.IGNORECASE)),
    ("brand-leak", re.compile(r"didriksg", re.IGNORECASE)),
    ("brand-leak", re.compile(r"MiDisplay", re.IGNORECASE)),
    ("forbidden-non-goal", re.compile(r"\bCGDisplaySetInvertedPolarity\b")),
    ("forbidden-non-goal", re.compile(r"\bCGDisplayForceToGray\b")),
    (
        "forbidden-non-goal",
        re.compile(
            r"\b(contrastVCP|vcpContrast|ContrastService|contrastCommand)\b"
            r"|contrast[^\n]{0,40}0x12|0x12[^\n]{0,40}contrast",
            re.IGNORECASE,
        ),
    ),
]

def lex_swift_or_c(text, is_swift):
    """Yield (kind, line_no, content) for 'comment' and 'code' segments, skipping string literals."""
    n = len(text)
    i = 0
    line = 1
    code_buf = []
    code_start_line = 1

    def flush_code():
        nonlocal code_buf
        if code_buf:
            yield ("code", code_start_line, "".join(code_buf))
            code_buf = []

    while i < n:
        ch = text[i]

        # Line comment
        if ch == "/" and i + 1 < n and text[i + 1] == "/":
            yield from flush_code()
            start = i
            start_line = line
            while i < n and text[i] != "\n":
                i += 1
            yield ("comment", start_line, text[start:i])
            continue

        # Block comment (nested in Swift)
        if ch == "/" and i + 1 < n and text[i + 1] == "*":
            yield from flush_code()
            start = i
            start_line = line
            i += 2
            depth = 1
            while i < n and depth > 0:
                if text[i] == "\n":
                    line += 1
                    i += 1
                elif is_swift and text[i] == "/" and i + 1 < n and text[i + 1] == "*":
                    depth += 1
                    i += 2
                elif text[i] == "*" and i + 1 < n and text[i + 1] == "/":
                    depth -= 1
                    i += 2
                else:
                    i += 1
            yield ("comment", start_line, text[start:i])
            continue

        # Swift raw strings (#"..."# or #"""..."""#)
        if is_swift and ch == "#":
            j = i
            while j < n and text[j] == "#":
                j += 1
            hashes = j - i
            if j < n and text[j] == '"':
                if text[j:j + 3] == '"""':
                    delim = '"""' + ("#" * hashes)
                    i = j + 3
                else:
                    delim = '"' + ("#" * hashes)
                    i = j + 1
                while i < n:
                    if text.startswith(delim, i):
                        i += len(delim)
                        break
                    if text[i] == "\n":
                        line += 1
                    i += 1
                code_buf.append(" ")
                continue

        # String literal (single or multiline in Swift)
        if ch == '"':
            if is_swift and text[i:i + 3] == '"""':
                i += 3
                while i < n:
                    if text[i] == "\\":
                        if i + 1 < n and text[i + 1] == "\n":
                            line += 1
                        i += 2
                        continue
                    if text[i:i + 3] == '"""':
                        i += 3
                        break
                    if text[i] == "\n":
                        line += 1
                    i += 1
                code_buf.append(" ")
                continue
            i += 1
            while i < n:
                if text[i] == "\\":
                    if is_swift and i + 1 < n and text[i + 1] == "(":
                        # Skip string interpolation expression cleanly
                        i += 2
                        pdepth = 1
                        while i < n and pdepth > 0:
                            c2 = text[i]
                            if c2 == "\n":
                                line += 1
                                i += 1
                            elif c2 == '"':
                                i += 1
                                while i < n and text[i] != '"':
                                    if text[i] == "\\":
                                        i += 2
                                    else:
                                        if text[i] == "\n":
                                            line += 1
                                        i += 1
                                if i < n:
                                    i += 1
                            elif c2 == "(":
                                pdepth += 1
                                i += 1
                            elif c2 == ")":
                                pdepth -= 1
                                i += 1
                            else:
                                i += 1
                        continue
                    i += 2
                    continue
                if text[i] == '"':
                    i += 1
                    break
                if text[i] == "\n":
                    line += 1
                    i += 1
                    break
                i += 1
            code_buf.append(" ")
            continue

        # Character literal in C/ObjC
        if not is_swift and ch == "'":
            i += 1
            while i < n:
                if text[i] == "\\":
                    i += 2
                    continue
                if text[i] == "'":
                    i += 1
                    break
                if text[i] == "\n":
                    line += 1
                    i += 1
                    break
                i += 1
            code_buf.append(" ")
            continue

        if not code_buf:
            code_start_line = line
        code_buf.append(ch)
        if ch == "\n":
            line += 1
        i += 1

    yield from flush_code()

def iter_shell_comments(text):
    """Yield (line_no, comment_text) for real shell comments, skipping shebang, quotes, and heredocs."""
    lines = text.splitlines()
    heredoc_end = None
    for idx, line in enumerate(lines, 1):
        if idx == 1 and line.startswith("#!"):
            continue
        if heredoc_end is not None:
            if line.strip() == heredoc_end:
                heredoc_end = None
            continue

        # Detect start of heredoc on this line
        hd_match = re.search(r"<<-?\s*['\"]?([A-Za-z_][A-Za-z0-9_]*)['\"]?", line)
        in_single = False
        in_double = False
        escaped = False
        i = 0
        while i < len(line):
            ch = line[i]
            if escaped:
                escaped = False
                i += 1
                continue
            if ch == "\\" and not in_single:
                escaped = True
                i += 1
                continue
            if ch == "'" and not in_double:
                in_single = not in_single
                i += 1
                continue
            if ch == '"' and not in_single:
                in_double = not in_double
                i += 1
                continue
            if ch == "#" and not in_single and not in_double:
                prev = line[i - 1] if i > 0 else " "
                if prev in (" ", "\t", ";", "\n"):
                    yield idx, line[i:]
                    break
            i += 1
        if hd_match and not in_single and not in_double:
            heredoc_end = hd_match.group(1)

def check_cg_cancel_after_complete(rel_path, code_segments):
    """Flag CGCancelDisplayConfiguration reachable after CGCompleteDisplayConfiguration in the same transaction."""
    token_re = re.compile(r"\{|\}|\n|\b(?:CGBeginDisplayConfiguration|CGCompleteDisplayConfiguration|CGCancelDisplayConfiguration)\b")
    stack = [False]
    for start_line, chunk in code_segments:
        line = start_line
        for m in token_re.finditer(chunk):
            tok = m.group(0)
            if tok == "\n":
                line += 1
            elif tok == "{":
                stack.append(stack[-1])
            elif tok == "}":
                if len(stack) > 1:
                    stack.pop()
            elif tok == "CGBeginDisplayConfiguration":
                stack[-1] = False
            elif tok == "CGCompleteDisplayConfiguration":
                stack[-1] = True
            elif tok == "CGCancelDisplayConfiguration":
                if stack[-1]:
                    add_violation(
                        rel_path,
                        line,
                        "cg-config-lifetime",
                        "CGCancelDisplayConfiguration called after CGCompleteDisplayConfiguration invalidated cfg",
                    )

DO_COMMAND_BY_RE = re.compile(r"\bfunc\s+control\s*\([^{]*\bdoCommandBy\b[^{]*\{")
TEXTFIELD_SUBCLASS_RE = re.compile(r"\bclass\s+\w+\s*:\s*NSTextField\b")
FOCUS_RING_NONE_RE = re.compile(r"\bfocusRingType\s*=\s*\.none\b")
BECOME_FIRST_RESPONDER_RE = re.compile(r"\boverride\s+func\s+becomeFirstResponder\s*\(")
POPUP_NO_EXPAND_RE = re.compile(
    r"(?:(?:let|var)\s+|self\.)?(\w+)\s*=\s*FoveaPopUpButton\([^)]*expandsToFill\s*:\s*false"
)
CLIPVIEW_TOP_PIN_RE = re.compile(
    r"\b(\w+)\.topAnchor\.constraint\(\s*equalTo\s*:\s*(\w+(?:\.contentView)?)\.topAnchor\b"
)

def check_ui_ergonomic_guards(rel_path, code_segments):
    """Enforce AppKit UI invariants surfaced by ablation testing."""
    full_code_parts = []
    line_map = []
    for start_line, chunk in code_segments:
        cur = start_line
        for ch in chunk:
            full_code_parts.append(ch)
            line_map.append(cur)
            if ch == "\n":
                cur += 1
    full_code = "".join(full_code_parts)
    if not full_code:
        return

    def line_at(idx):
        if idx < len(line_map):
            return line_map[idx]
        return line_map[-1] if line_map else 1

    def is_scroll_view(ident):
        return bool(
            re.search(rf"\b{re.escape(ident)}\.(?:documentView|hasVerticalScroller|hasHorizontalScroller)\b", full_code)
            or re.search(rf"\b{re.escape(ident)}\s*(?::[^=]+)?=\s*(?:NSScrollView|FoveaOverlayScrollView)\b", full_code)
        )

    # no-clipview-top-pin: reject .topAnchor pins to unflipped vertical NSClipView
    for m in CLIPVIEW_TOP_PIN_RE.finditer(full_code):
        doc_ident = m.group(1)
        target_expr = m.group(2)
        scroll_ident = None
        is_clip_target = False
        is_flipped = False

        if target_expr.endswith(".contentView"):
            cand_scroll = target_expr[:-len(".contentView")]
            if is_scroll_view(cand_scroll):
                is_clip_target = True
                scroll_ident = cand_scroll
                cv_assign = re.search(rf"\b{re.escape(cand_scroll)}\.contentView\s*=\s*(\w+)", full_code)
                if cv_assign:
                    assigned = cv_assign.group(1)
                    if assigned == "FlippedClipView" or re.search(
                        rf"\b{re.escape(assigned)}\s*(?::[^=]+)?=\s*FlippedClipView\s*\(", full_code
                    ):
                        is_flipped = True
        else:
            clip_ident = target_expr
            if re.search(rf"\b{re.escape(clip_ident)}\s*(?::[^=]+)?=\s*FlippedClipView\s*\(", full_code):
                is_clip_target = True
                is_flipped = True
            else:
                cv_from_scroll = re.search(rf"\b{re.escape(clip_ident)}\s*(?::[^=]+)?=\s*(\w+)\.contentView\b", full_code)
                scroll_from_assign = re.search(rf"\b(\w+)\.contentView\s*=\s*{re.escape(clip_ident)}\b", full_code)
                is_plain_clip = re.search(rf"\b{re.escape(clip_ident)}\s*(?::[^=]+)?=\s*NSClipView\s*\(", full_code)
                if cv_from_scroll and is_scroll_view(cv_from_scroll.group(1)):
                    is_clip_target = True
                    scroll_ident = cv_from_scroll.group(1)
                elif scroll_from_assign and is_scroll_view(scroll_from_assign.group(1)):
                    is_clip_target = True
                    scroll_ident = scroll_from_assign.group(1)
                elif is_plain_clip:
                    is_clip_target = True

        if not is_clip_target or is_flipped:
            continue

        # Allow height-locked horizontal-only scroll views (hasVerticalScroller = false + explicit height constraint).
        if scroll_ident:
            horizontal_only = bool(
                re.search(rf"\b{re.escape(scroll_ident)}\.hasVerticalScroller\s*=\s*false\b", full_code)
                and re.search(rf"\b{re.escape(doc_ident)}\.heightAnchor\.constraint\(\s*equalTo", full_code)
            )
            if horizontal_only:
                continue

        add_violation(
            rel_path,
            line_at(m.start()),
            "no-clipview-top-pin",
            f"'{doc_ident}.topAnchor' pinned to unflipped vertical clipView '{target_expr}.topAnchor'",
        )

    # text-field-ime-guard: doCommandBy handling insertNewline must check hasMarkedText()
    for m in DO_COMMAND_BY_RE.finditer(full_code):
        brace_idx = m.end() - 1
        depth = 1
        j = brace_idx + 1
        while j < len(full_code) and depth > 0:
            if full_code[j] == "{":
                depth += 1
            elif full_code[j] == "}":
                depth -= 1
            j += 1
        body = full_code[brace_idx:j]
        if re.search(r"\binsertNewline\b", body) and not re.search(r"\bhasMarkedText\s*\(", body):
            add_violation(
                rel_path,
                line_at(m.start()),
                "text-field-ime-guard",
                "doCommandBy handles insertNewline without checking hasMarkedText() for IME composition",
            )

    # custom-focus-ring-responder: NSTextField subclass disabling focusRingType must override becomeFirstResponder()
    if TEXTFIELD_SUBCLASS_RE.search(full_code):
        focus_match = FOCUS_RING_NONE_RE.search(full_code)
        if focus_match and not BECOME_FIRST_RESPONDER_RE.search(full_code):
            add_violation(
                rel_path,
                line_at(focus_match.start()),
                "custom-focus-ring-responder",
                "Custom NSTextField subclass sets focusRingType = .none without overriding becomeFirstResponder()",
            )

    # popup-expands-width-guard: expandsToFill: false conflicts with equalToConstant widthAnchor
    for m in POPUP_NO_EXPAND_RE.finditer(full_code):
        ident = m.group(1)
        width_re = re.compile(rf"\b{re.escape(ident)}\.widthAnchor\.constraint\(\s*equalToConstant\s*:")
        wm = width_re.search(full_code)
        if wm:
            add_violation(
                rel_path,
                line_at(wm.start()),
                "popup-expands-width-guard",
                f"'{ident}' uses expandsToFill: false with fixed widthAnchor.constraint(equalToConstant:)",
            )

# (a) Storyboard / XIB prohibition
for subdir in ("Sources", "Resources"):
    for rel_path, _ in iter_files(subdir, (".storyboard", ".xib")):
        add_violation(rel_path, 1, "no-nib", "Storyboards and XIBs are forbidden (pure programmatic AppKit only)")

# Inspect Sources/ and Tests/
for subdir in ("Sources", "Tests"):
    for rel_path, full_path in iter_files(subdir, (".swift", ".h", ".m")):
        with open(full_path, "r", encoding="utf-8") as fh:
            text = fh.read()
        is_swift = rel_path.endswith(".swift")
        is_guard_test = os.path.basename(rel_path) == "ArchitectureGuardTests.swift"
        code_segments = []

        for kind, start_line, content in lex_swift_or_c(text, is_swift):
            if kind == "comment":
                for offset, cline in enumerate(content.splitlines()):
                    lno = start_line + offset
                    if CJK_RE.search(cline):
                        add_violation(rel_path, lno, "english-comments", f"CJK character in comment: {cline.strip()}")
                    if MARK_RE.match(cline):
                        add_violation(rel_path, lno, "no-mark", f"Decorative MARK banner: {cline.strip()}")
            else:
                code_segments.append((start_line, content))
                for offset, cline in enumerate(content.splitlines()):
                    lno = start_line + offset
                    if subdir == "Sources" and SWIFTUI_IMPORT_RE.search(cline):
                        add_violation(rel_path, lno, "no-swiftui", "import SwiftUI is forbidden in Sources/")
                    if rel_path.startswith("Sources/Fovea/") and POPUP_RE.search(cline):
                        add_violation(rel_path, lno, "no-stock-popup", "Use FoveaPopUpButton instead of NSPopUpButton")
                    if rel_path.startswith("Sources/Fovea/Alignment/"):
                        m = ALIGNMENT_TCC_RE.search(cline)
                        if m:
                            add_violation(rel_path, lno, "alignment-zero-tcc", f"Forbidden TCC/AX/global monitor API in Alignment/: {m.group(1)}")

        if not is_guard_test:
            for lno, raw_line in enumerate(text.splitlines(), 1):
                for rule, pat in FORBIDDEN_PATTERNS:
                    m = pat.search(raw_line)
                    if m:
                        add_violation(rel_path, lno, rule, f"Forbidden token '{m.group(0)}'")

        if subdir == "Sources" and is_swift:
            check_cg_cancel_after_complete(rel_path, code_segments)
        if rel_path.startswith("Sources/Fovea/") and is_swift:
            check_ui_ergonomic_guards(rel_path, code_segments)

# Inspect scripts/ comments + bash syntax
for rel_path, full_path in iter_files("scripts", (".swift", ".sh")):
    with open(full_path, "r", encoding="utf-8") as fh:
        text = fh.read()
    if rel_path.endswith(".swift"):
        for kind, start_line, content in lex_swift_or_c(text, True):
            if kind == "comment":
                for offset, cline in enumerate(content.splitlines()):
                    if CJK_RE.search(cline):
                        add_violation(rel_path, start_line + offset, "english-comments", f"CJK character in comment: {cline.strip()}")
    else:
        for lno, cline in iter_shell_comments(text):
            if CJK_RE.search(cline):
                add_violation(rel_path, lno, "english-comments", f"CJK character in shell comment: {cline.strip()}")
        proc = subprocess.run(["bash", "-n", full_path], capture_output=True, text=True)
        if proc.returncode != 0:
            add_violation(rel_path, 1, "bash-syntax", proc.stderr.strip() or "bash -n failed")

# Info.plist checks
info_plist_rel = "Resources/Info.plist"
info_plist_path = os.path.join(root, info_plist_rel)
if not os.path.isfile(info_plist_path):
    add_violation(info_plist_rel, 1, "info-plist", "Missing Resources/Info.plist")
else:
    lint_proc = subprocess.run(["plutil", "-lint", "-s", info_plist_path], capture_output=True, text=True)
    if lint_proc.returncode != 0:
        add_violation(info_plist_rel, 1, "info-plist", lint_proc.stderr.strip() or "plutil -lint failed")
    else:
        with open(info_plist_path, "rb") as fh:
            plist = plistlib.load(fh)
        if plist.get("LSUIElement") is not True:
            add_violation(info_plist_rel, 1, "info-plist", "LSUIElement must be true")
        if plist.get("NSHighResolutionCapable") is not True:
            add_violation(info_plist_rel, 1, "info-plist", "NSHighResolutionCapable must be true")
        if plist.get("CFBundleIdentifier") != "com.fovea.app":
            add_violation(
                info_plist_rel,
                1,
                "info-plist",
                f"CFBundleIdentifier must be com.fovea.app (got {plist.get('CFBundleIdentifier')!r})",
            )

if violations:
    for v in violations:
        print(v, file=sys.stderr)
    print(f"FAIL: {len(violations)} lint violation(s) found.", file=sys.stderr)
    sys.exit(1)

print("PASS: static, comment, architecture, and packaging policy checks passed (0 violations).")
PY

if [[ "${RUN_FULL}" -eq 1 ]]; then
    if [[ -z "${DEVELOPER_DIR:-}" && -d "/Applications/Xcode.app/Contents/Developer" ]]; then
        export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
    fi
    BASE_SCRATCH="${SCRATCH_PATH:-${ROOT_DIR}/.build/lint}"
    cd "${ROOT_DIR}"

    echo "==> Running swift test (arm64)..."
    swift test --scratch-path "${BASE_SCRATCH}"

    echo "==> Running swift build (arm64)..."
    swift build --scratch-path "${BASE_SCRATCH}"

    echo "==> Running swift build (x86_64)..."
    swift build --arch x86_64 --scratch-path "${BASE_SCRATCH}-x86_64"

    echo "PASS: full lint, tests, and dual-arch builds succeeded."
fi
