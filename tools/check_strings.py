#!/usr/bin/env python3
"""Checks that every UI string key used in the Swift code has a Russian translation,
and that the Swift sources contain no Cyrillic text (UI texts belong in ru.lproj)."""
import pathlib
import re
import sys

root = pathlib.Path(__file__).resolve().parent.parent
sources = sorted((root / "Mariko").rglob("*.swift"))
strings_file = root / "Mariko" / "ru.lproj" / "Localizable.strings"

def unescape(s):
    return s.encode().decode("unicode_escape").encode("latin-1").decode("utf-8")

keys = set()
cyrillic = []
for f in sources:
    text = f.read_text(encoding="utf-8")
    for m in re.finditer(r'\blocalized\("((?:[^"\\]|\\.)*)"', text):
        keys.add(unescape(m.group(1)))
    # Arrays whose items are passed through localized() at runtime.
    for m in re.finditer(r'static let (?:names|templateNames|highlightNames|aspectLabels|aspectDescriptions|descriptions|titles|colorNames|styleNames|lengthNames|themeNames|themeDescriptions|compressionNames|subtitleNames)\s*=\s*\[(.*?)\]', text, re.S):
        keys.update(unescape(k) for k in re.findall(r'"((?:[^"\\]|\\.)*)"', m.group(1)))
    for m in re.finditer(r'static let fonts: \[\(String, String\)\] = \[(.*?)\n    \]', text, re.S):
        keys.update(unescape(k) for k in re.findall(r'\(\s*"((?:[^"\\]|\\.)*)"\s*,', m.group(1)))
    for m in re.finditer(r'private let (?:tabs1|tabs2|subtitleNames)\s*=\s*\[(.*?)\]', text, re.S):
        keys.update(unescape(k) for k in re.findall(r'"((?:[^"\\]|\\.)*)"', m.group(1)))
    for m in re.finditer(r'private let locales = \[(.*?)\]\n', text, re.S):
        keys.update(unescape(k) for k in re.findall(r',\s*"((?:[^"\\]|\\.)*)"\)', m.group(1)))
    for i, line in enumerate(text.splitlines(), 1):
        if re.search(r'[Ѐ-ӿ]', line):
            cyrillic.append(f"{f.relative_to(root)}:{i}: {line.strip()}")

defined = {}
for m in re.finditer(r'^"((?:[^"\\]|\\.)*)"\s*=\s*"((?:[^"\\]|\\.)*)";', strings_file.read_text(encoding="utf-8"), re.M):
    defined[unescape(m.group(1))] = unescape(m.group(2))

keys.discard("")
missing = sorted(k for k in keys if k not in defined)
unused = sorted(k for k in defined if k not in keys)
ok = True
if missing:
    ok = False
    print(f"Missing Russian translations ({len(missing)}):")
    for k in missing:
        print(f'  "{k}"')
if cyrillic:
    ok = False
    print("Cyrillic text in Swift sources (move it to ru.lproj):")
    for c in cyrillic:
        print("  " + c)
if unused:
    print(f"Unused translations ({len(unused)}): " + ", ".join(f'"{k}"' for k in unused))
print(f"{len(keys)} keys checked.")
sys.exit(0 if ok else 1)
