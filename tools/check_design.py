#!/usr/bin/env python3
"""Checks that screens only assemble the shared components (docs/design.md, section 1).

A view outside Components.swift and Theme.swift must not make a button, a filled background or a text size of its
own. Exceptions stand in ALLOWED with their reasons."""
import pathlib
import re
import sys

root = pathlib.Path(__file__).resolve().parent.parent
SHARED = {"Components.swift", "Theme.swift"}

RULES = [
    ("a button of its own", re.compile(r"\bButton\s*[({]|\bMenu\s*[({]|\.contextMenu\b|\.buttonStyle\(|\.alert\(|\.confirmationDialog\(")),
    ("a background of its own", re.compile(r"\.fill\(\s*Theme\.|\.background\(\s*Theme\.(?!bg|surface\.ignoresSafeArea|surface\))|\.background\((?:Capsule|RoundedRectangle|Circle)")),
    ("a text size of its own", re.compile(r"\bAppFont\.\w+\(\s*[\d.]|MText\([^\n]*\bsize:\s*[\d.]|\.system\(size:\s*[\d.]|\.font\(\.(?!system\(size: (?:TextSize|Self)\.)")),
]

# (file, text of the line): why it is fine.
ALLOWED = [
    ("Workspace.swift", ".fill(Theme.text2.opacity(0.5))", "the grabber over the timeline is a handle, not a button"),
    ("Tour.swift", ".background(Circle().fill(Theme.brandGradient))", "the picture of an introduction step"),
    ("MaskGestures.swift", ".fill(Theme.accent)", "a handle of the mask on the video"),
    ("ToolPanels.swift", ".fill(Theme.accent)", "a corner of the crop frame"),
    ("Panels.swift", "AppFont.extraBold(22)", "the letter on the tile Bold is a sample"),
    ("Panels.swift", "AppFont.regular(22).italic()", "the letter on the tile Italic is a sample"),
    ("Screens.swift", ".background(Capsule().fill(.black.opacity(0.6)))", "the length written over the picture of a project"),
    ("EditorView.swift", ".background(Theme.surface.opacity(", "the tabs continue the open panel"),
    ("Screens.swift", ".background(Theme.surface.shadow(", "the bar with the size and the main button lies over the settings"),
]

failed = []
used = set()
for f in sorted((root / "Mariko").rglob("*.swift")):
    if f.name in SHARED:
        continue
    for n, line in enumerate(f.read_text(encoding="utf-8").splitlines(), 1):
        code = line.split("//")[0] if not line.lstrip().startswith("//") else ""
        for what, rule in RULES:
            if rule.search(code):
                allowed = [i for i, (name, text, _) in enumerate(ALLOWED) if name == f.name and text in line]
                used.update(allowed)
                if not allowed:
                    failed.append(f"{f.relative_to(root)}:{n}: {what}: {line.strip()[:120]}")

unneeded = [ALLOWED[i] for i in range(len(ALLOWED)) if i not in used]
for name, text, _ in unneeded:
    failed.append(f"{name}: the exception for {text} is not needed any more")
if failed:
    print("Use the shared components of Components.swift, or add an exception with its reason to tools/check_design.py:")
    print("\n".join("  " + x for x in failed))
print(f"Design check: {len(failed)} problems, {len(used)} exceptions in use.")
sys.exit(1 if failed else 0)
