#!/usr/bin/env python3
"""Prints the reason and the crashed thread of every crash report of the app on this Mac."""
import json, pathlib

for p in sorted((pathlib.Path.home() / "Library/Logs/DiagnosticReports").glob("Mariko*.ips")):
    try:
        r = json.loads(p.read_text().split("\n", 1)[1])
        print("CRASH", p.name, r.get("exception"), r.get("termination"), r.get("asi"))
        for name in ("lastExceptionBacktrace",):
            for f in r.get(name, [])[:25]:
                print("CRASH   exception", r["usedImages"][f["imageIndex"]].get("name"), f.get("symbol"), f.get("sourceFile"), f.get("sourceLine"))
        for f in r["threads"][r.get("faultingThread", 0)]["frames"][:35]:
            print("CRASH  ", r["usedImages"][f["imageIndex"]].get("name"), f.get("symbol"), f.get("sourceFile"), f.get("sourceLine"))
    except Exception as e:
        print("CRASH", p.name, "unreadable:", e)
