#!/usr/bin/env python3
"""Validate Localizable.xcstrings completeness, printf format parity, and source key coverage."""

import json
import os
import re
import sys

REQUIRED_LOCALES = (
    "de",
    "en",
    "es",
    "fr",
    "it",
    "ja",
    "ko",
    "pt-BR",
    "ru",
    "zh-Hans",
    "zh-Hant",
)
TR_CALL_RE = re.compile(r'\bFoveaL10n\.tr(?:Format)?\(\s*"([^"\\]+)"')
PRINTF_SPEC_RE = re.compile(
    r"%(?:(?P<pos>\d+)\$)?[-+#0 ']*(?:\d+|\*)?(?:\.(?:\d+|\*))?(?:hh|h|ll|l|q|L|z|t|j)?(?P<conv>[@dDuUxXoOeEfFgGcCsSpaA%])"
)


def extract_format_specifiers(text: str) -> list[str]:
    specs: list[tuple[int, str]] = []
    implicit_index = 1
    for m in PRINTF_SPEC_RE.finditer(text):
        conv = m.group("conv")
        if conv == "%":
            continue
        pos_str = m.group("pos")
        pos = int(pos_str) if pos_str else implicit_index
        if not pos_str:
            implicit_index += 1
        specs.append((pos, conv))
    specs.sort(key=lambda pair: pair[0])
    return [conv for _, conv in specs]


def iter_swift_files(root: str):
    sources_dir = os.path.join(root, "Sources")
    for dirpath, dirnames, filenames in os.walk(sources_dir):
        dirnames[:] = sorted(d for d in dirnames if d not in {".build", ".git"})
        for name in sorted(filenames):
            if name.endswith(".swift"):
                full = os.path.join(dirpath, name)
                yield os.path.relpath(full, root), full


def main() -> int:
    root = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
    catalog_path = os.path.join(root, "Resources", "Localizable.xcstrings")
    if not os.path.isfile(catalog_path):
        print(f"FAIL: missing localization catalog at {catalog_path}", file=sys.stderr)
        return 1

    with open(catalog_path, "r", encoding="utf-8") as fh:
        catalog = json.load(fh)

    strings_map = catalog.get("strings", {})
    errors: list[str] = []

    for key in sorted(strings_map.keys()):
        entry = strings_map[key]
        locs = entry.get("localizations", {})
        base_specs: list[str] | None = None
        for locale in REQUIRED_LOCALES:
            loc_data = locs.get(locale)
            if not isinstance(loc_data, dict):
                errors.append(f"Resources/Localizable.xcstrings: [l10n-missing-locale] key '{key}' missing locale '{locale}'")
                continue
            unit = loc_data.get("stringUnit", {})
            state = unit.get("state")
            value = unit.get("value")
            if state != "translated" or not isinstance(value, str) or not value.strip():
                errors.append(f"Resources/Localizable.xcstrings: [l10n-untranslated] key '{key}' locale '{locale}' is not translated")
                continue
            if "..." in value or "\u2026" in value:
                errors.append(f"Resources/Localizable.xcstrings: [l10n-ellipsis] key '{key}' locale '{locale}' contains forbidden ellipsis")
            specs = extract_format_specifiers(value)
            if base_specs is None:
                base_specs = specs
            elif specs != base_specs:
                errors.append(
                    f"Resources/Localizable.xcstrings: [l10n-format-mismatch] key '{key}' locale '{locale}' "
                    f"format specifiers {specs} != {base_specs}"
                )

    for rel_path, full_path in iter_swift_files(root):
        with open(full_path, "r", encoding="utf-8") as fh:
            text = fh.read()
        for lno, line in enumerate(text.splitlines(), 1):
            for match in TR_CALL_RE.finditer(line):
                key = match.group(1)
                if key not in strings_map:
                    errors.append(f"{rel_path}:{lno}: [l10n-missing-key] key '{key}' not found in Resources/Localizable.xcstrings")

    if errors:
        for err in errors:
            print(err, file=sys.stderr)
        print(f"FAIL: {len(errors)} localization check error(s) found.", file=sys.stderr)
        return 1

    print(f"PASS: localization catalog verified ({len(strings_map)} keys × {len(REQUIRED_LOCALES)} locales).")
    return 0


if __name__ == "__main__":
    sys.exit(main())
