#!/usr/bin/env python3
"""Puts the screenshots of every UI test on one small picture and prints it into the log as base64, so the run can be
looked at without downloading artifacts. Lines: SHEET <name> <part> <data>.

The pictures of the folder "design" are printed one by one, larger. Lines: DESIGN <prefix>/<name> <part> <data>.

Usage: contact_sheets.py <folder with PNG files> <prefix>     Needs pillow."""
import base64, collections, io, pathlib, sys
from PIL import Image, ImageDraw

folder, prefix = pathlib.Path(sys.argv[1]), sys.argv[2]
groups = collections.defaultdict(list)
for p in sorted(folder.glob("*.png")):
    groups[p.name.split("-")[0]].append(p)
for name, files in groups.items():
    w = 236
    shots = []
    for f in files:
        im = Image.open(f).convert("RGB")
        im = im.resize((w, round(im.height * w / im.width)), Image.LANCZOS)
        out = Image.new("RGB", (w, im.height + 14), "white")
        out.paste(im, (0, 14))
        ImageDraw.Draw(out).text((2, 1), f.stem[len(name) + 1:][:38], fill="black")
        shots.append(out)
    cols = min(6, len(shots))
    h = max(s.height for s in shots)
    sheet = Image.new("RGB", (cols * (w + 6), ((len(shots) + cols - 1) // cols) * (h + 6)), "#888")
    for i, s in enumerate(shots):
        sheet.paste(s, ((i % cols) * (w + 6), (i // cols) * (h + 6)))
    data = io.BytesIO()
    sheet.save(data, "JPEG", quality=62)
    text = base64.b64encode(data.getvalue()).decode()
    for i in range(0, len(text), 6000):
        print(f"SHEET {prefix}.{name} {i // 6000} {text[i:i + 6000]}")
for f in sorted((folder / "design").glob("*.png")):
    im = Image.open(f).convert("RGB")
    im = im.resize((540, round(im.height * 540 / im.width)), Image.LANCZOS)
    data = io.BytesIO()
    im.save(data, "JPEG", quality=80)
    text = base64.b64encode(data.getvalue()).decode()
    for i in range(0, len(text), 6000):
        print(f"DESIGN {prefix}/{f.stem} {i // 6000} {text[i:i + 6000]}")
