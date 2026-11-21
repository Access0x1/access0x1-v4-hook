#!/usr/bin/env python3
"""docs/ON-CHAIN.md names every address of the chain record, exactly as the record has it.

  python3 script/on-chain-check.py              exits 1 and names each address of deployments/1301.mandate.json that the doc lacks
  python3 script/on-chain-check.py --self-test  proves the check can fail: one address changed in a copy of the doc is caught

The record is the source; the doc is read by people. A redeploy that writes a new record and forgets the doc stops the analysis gate.
"""
import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
RECORD = ROOT / "deployments" / "1301.mandate.json"
DOC = ROOT / "docs" / "ON-CHAIN.md"


def wanted(record: dict) -> list[tuple[str, str]]:
    pool = record["ethUsdc"]
    out = [("hook", record["hook"]), ("source", record["source"])]
    out += [(f"library {lib.split(':')[1]}", lib.split(":")[2]) for lib in record["libraries"]]
    out += [("registry", pool["registry"]), ("stats", pool["stats"]), ("pool id", pool["poolId"]), ("currency1", pool["currency1"])]
    return out


def missing(record: dict, doc: str) -> list[str]:
    return [f"{name} {addr}" for name, addr in wanted(record) if f"`{addr}`" not in doc]


def main() -> int:
    record = json.loads(RECORD.read_text())
    doc = DOC.read_text()
    if "--self-test" in sys.argv:
        name, addr = wanted(record)[0]
        broken = doc.replace(addr, addr[:-1] + ("0" if addr[-1] != "0" else "1"))
        if missing(record, doc) or not missing(record, broken):
            print("on-chain-check self-test FAILED: the check did not tell a changed address from the real one")
            return 1
        print(f"on-chain-check self-test: a changed {name} address is caught")
        return 0
    gaps = missing(record, doc)
    for g in gaps:
        print(f"docs/ON-CHAIN.md lacks the record's {g}")
    if not gaps:
        print(f"on-chain-check: docs/ON-CHAIN.md names all {len(wanted(record))} addresses of {RECORD.name}")
    return 1 if gaps else 0


if __name__ == "__main__":
    sys.exit(main())
