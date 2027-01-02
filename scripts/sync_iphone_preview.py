#!/usr/bin/env python3
"""Refresh the standalone iPhone HTML from the app's Swift presets and bilingual helper."""
import argparse
import json
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parent.parent
PRESETS = ROOT / "Packages/ChromaRSSCore/Sources/ChromaRSSCore/ProfilePresets.swift"
HELPER = ROOT / "ChromaRSS/BundledExtensions/bilingual-helper"
PREVIEW = ROOT / "docs/iphone15.html"


def swift_presets():
    program = PRESETS.read_text() + """
let encoder = JSONEncoder()
encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
print(String(decoding: try encoder.encode(ProfilePreset.all), as: UTF8.self))
"""
    with tempfile.TemporaryDirectory(prefix="chroma-preset-") as cache:
        return json.loads(subprocess.check_output(
            ["swift", "-module-cache-path", cache, "-"], input=program, text=True
        ))


def update(document):
    presets = swift_presets()
    editor = next(p for p in presets if p["id"] == "editors-pick")
    feeds = {f["url"]: f for f in editor["feeds"]}
    stories = json.loads((HELPER / "guide.json").read_text())
    for story in stories:
        if feeds[story["feedURL"]]["title"] != story["source"]:
            raise ValueError("Practice source does not match Editor's Pick")
    blocks = {"presets": json.dumps(presets, ensure_ascii=False, indent=2)}
    for filename in ["guide.json", "guide.js", "content.js", "content.css"]:
        blocks[filename] = (HELPER / filename).read_text().strip()
    for name, content in blocks.items():
        start, end = f"/* BEGIN {name} */", f"/* END {name} */"
        if document.count(start) != 1 or document.count(end) != 1:
            raise ValueError(f"Missing or ambiguous preview markers for {name}")
        head, rest = document.split(start)
        _, tail = rest.split(end)
        document = f"{head}{start}\n{content}\n{end}{tail}"
    return document


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args()
    original = PREVIEW.read_text()
    updated = update(original)
    if args.check:
        if original != updated:
            raise SystemExit("Run python3 scripts/sync_iphone_preview.py to update the preview")
    else:
        PREVIEW.write_text(updated)
