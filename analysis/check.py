#!/usr/bin/env python3
"""The gate over the analysers: every finding in <current.jsonl> must be in analysis/accepted.json with a reason, and
every accepted entry must still be found (a fixed finding leaves the list in the same change). Exit 1 otherwise."""
import json
import sys
from pathlib import Path

current = [json.loads(l) for l in Path(sys.argv[1]).read_text().splitlines() if l.strip()]
accepted = json.loads((Path(__file__).parent / "accepted.json").read_text())
key = lambda r: (r["tool"], r["rule"], r["file"], r["code"])
have = {key(r): r for r in current}
known = {}
for a in accepted:
    if not a.get("reason", "").strip():
        sys.exit(f"accepted entry without a reason: {key(a)}")
    known[key(a)] = a
new = [r for k, r in have.items() if k not in known]
gone = [a for k, a in known.items() if k not in have]
for r in new:
    print(f"NEW   {r['tool']} {r['rule']} {r['file']}:{r['line']}  {r['code'][:100]}")
for a in gone:
    print(f"GONE  {a['tool']} {a['rule']} {a['file']}  {a['code'][:100]}  (no longer found: remove it from accepted.json)")
tools = sorted({r["tool"] for r in current})
print(f"analysis: {len(current)} findings from {', '.join(tools)}; {len(current) - len(new)} reviewed with a reason, "
      f"{len(new)} new, {len(gone)} stale")
sys.exit(1 if new or gone else 0)
