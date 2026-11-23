#!/usr/bin/env python3
"""Every contract this repository builds from src/, by its code: a change that touches only comments must leave every line identical.

    python3 script/utils/build_hashes.py > before.txt     (after `forge build`)
    ... edit comments only (licence headers, NatSpec) ...
    python3 script/utils/build_hashes.py > after.txt && diff before.txt after.txt   (no output = the same code)

One line per contract compiled from src/: `<source>:<Name> creation=<keccak256> runtime=<keccak256>`, sorted. With
`bytecode_hash = "none"` (foundry.toml) solc puts no hash of the source into the code, so a comment change moves neither hash; the
compiler version it still records is pinned (`solc_version`). Reads .forge/out (foundry.toml `out`); exits 1 if it finds no artifact.
Sends nothing, writes nothing.
"""
import json
import re
import sys
from pathlib import Path

sys.dont_write_bytecode = True  # no __pycache__ in script/utils: a rehearsal's clean-tree check would stop on it

ROOT = Path(__file__).resolve().parents[2]
OUT = ROOT / ".forge" / "out"


def keccak(hex_code: str) -> str:
    from Crypto.Hash import keccak as k  # pycryptodome, as script/utils/code_match.py's callers have it

    h = k.new(digest_bits=256)
    # a linked library's address is a 40-character placeholder (__$<34 hex>$__) until a deploy links it: hash it as twenty zero bytes
    h.update(bytes.fromhex(re.sub(r"__\$[0-9a-fA-F]{34}\$__", "0" * 40, hex_code.removeprefix("0x"))))
    return "0x" + h.hexdigest()


def main() -> int:
    lines = []
    for art in sorted(OUT.glob("*.sol/*.json")):
        a = json.loads(art.read_text())
        src = (a.get("metadata") or {}).get("settings", {}).get("compilationTarget", {})
        target = next(iter(src), "")
        if not target.startswith("src/"):
            continue
        creation = a.get("bytecode", {}).get("object", "0x")
        runtime = a.get("deployedBytecode", {}).get("object", "0x")
        if creation in ("", "0x"):
            continue  # an interface or an abstract contract: no code to compare
        lines.append(f"{target}:{art.stem} creation={keccak(creation)} runtime={keccak(runtime)}")
    if not lines:
        print("STOP: no artifact built from src/ under .forge/out (run forge build first)", file=sys.stderr)
        return 1
    print("\n".join(sorted(lines)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
