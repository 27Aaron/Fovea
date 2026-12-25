#!/usr/bin/env python3
"""Compile Resources/Localizable.xcstrings into <out>/<lang>.lproj/Localizable.strings."""

import json
import os
import subprocess
import sys


def escape_strings_value(text: str) -> str:
    return (
        text.replace("\\", "\\\\")
        .replace('"', '\\"')
        .replace("\n", "\\n")
        .replace("\r", "\\r")
        .replace("\t", "\\t")
    )


def main() -> int:
    if len(sys.argv) != 3:
        print(f"Usage: {os.path.basename(sys.argv[0])} <xcstrings-path> <resources-output-dir>", file=sys.stderr)
        return 1

    catalog_path = sys.argv[1]
    out_dir = sys.argv[2]

    with open(catalog_path, "r", encoding="utf-8") as fh:
        catalog = json.load(fh)

    strings_map = catalog.get("strings", {})
    by_locale: dict[str, list[tuple[str, str]]] = {}

    for key in sorted(strings_map.keys()):
        entry = strings_map[key]
        locs = entry.get("localizations", {})
        for locale, loc_data in locs.items():
            unit = loc_data.get("stringUnit", {})
            value = unit.get("value")
            if isinstance(value, str):
                by_locale.setdefault(locale, []).append((key, value))

    for locale in sorted(by_locale.keys()):
        lproj_dir = os.path.join(out_dir, f"{locale}.lproj")
        os.makedirs(lproj_dir, exist_ok=True)
        out_file = os.path.join(lproj_dir, "Localizable.strings")
        lines = [f'"{escape_strings_value(k)}" = "{escape_strings_value(v)}";' for k, v in by_locale[locale]]
        with open(out_file, "w", encoding="utf-8") as fh:
            fh.write("\n".join(lines) + "\n")

        proc = subprocess.run(["plutil", "-lint", "-s", out_file], capture_output=True, text=True)
        if proc.returncode != 0:
            print(f"error: plutil -lint failed for {out_file}: {proc.stderr.strip()}", file=sys.stderr)
            return 1

    print(f"==> Compiled {len(by_locale)} localization(s) ({', '.join(sorted(by_locale.keys()))})")
    return 0


if __name__ == "__main__":
    sys.exit(main())
