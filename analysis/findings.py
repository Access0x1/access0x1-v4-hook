#!/usr/bin/env python3
"""Turn the reports of forge lint, slither and aderyn into one list: tool, rule, file, line, the source line's text.

A finding is identified by (tool, rule, file, code), the trimmed text of the line it points at, not by its line
number, so an accepted finding stays accepted when lines above it move, and is asked about again when its line changes.
Usage: findings.py <forge-lint.json> <slither.json> <aderyn.json>   (prints JSON lines)
"""
import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


def code(file: str, line: int) -> str:
    try:
        return (ROOT / file).read_text().splitlines()[line - 1].strip()
    except (OSError, IndexError):
        return ""


def forge(path):
    for raw in Path(path).read_text().splitlines():
        if not raw.startswith("{"):
            continue
        d = json.loads(raw)
        if d.get("$message_type") != "diagnostic" or not d.get("code"):
            continue
        span = next((s for s in d["spans"] if s.get("is_primary")), d["spans"][0])
        yield "forge-lint", d["code"]["code"], span["file_name"], span["line_start"]


def slither(path):
    for r in json.loads(Path(path).read_text())["results"].get("detectors", []):
        el = next((e for e in r["elements"] if e.get("type") == "node"), r["elements"][0])
        sm = el["source_mapping"]
        yield "slither", r["check"], sm["filename_relative"], sm["lines"][0]


def aderyn(path):
    d = json.loads(Path(path).read_text())
    for group in ("high_issues", "low_issues"):
        for issue in d.get(group, {}).get("issues", []):
            for x in issue["instances"]:
                yield "aderyn", issue["detector_name"], x["contract_path"], x["line_no"]


def main():
    seen = set()
    for source, reader in zip(sys.argv[1:4], (forge, slither, aderyn)):
        for tool, rule, file, line in reader(source):
            if not file.startswith("src/"):
                continue
            item = (tool, rule, file, code(file, line))
            if item in seen:
                continue
            seen.add(item)
            print(json.dumps({"tool": tool, "rule": rule, "file": file, "line": line, "code": item[3]}))


if __name__ == "__main__":
    main()
