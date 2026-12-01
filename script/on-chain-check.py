#!/usr/bin/env python3
"""docs/ON-CHAIN.md names every address of every chain record, exactly as the record has it.

  python3 script/on-chain-check.py              exits 1 and names each address of deployments/*.mandate.json that the doc lacks
  python3 script/on-chain-check.py --self-test  proves the check can fail: one address changed in a copy of the doc is caught, for
                                                each record

The records are the source; the doc is read by people. A redeploy that writes a new record and forgets the doc stops the analysis
gate. The test network's record (1301) names its pool under `ethUsdc`; a main network's record (`<chain id>.mandate.json`, written by
`script/mainnet.sh` or `script/robinhood.sh`) names its contracts at the top level and its libraries as `path:Name:address`.
"""
import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
RECORDS = sorted((ROOT / "deployments").glob("*.mandate.json"))
DOC = ROOT / "docs" / "ON-CHAIN.md"
# A main network's record: the contracts the kit sent, each at the top level (the deployer and the Safe are named too).
MAIN_KEYS = ("deployer", "safe", "source", "hook", "stats", "pot", "tipJar", "floor", "door", "gate", "lens", "shelf", "float")


def wanted(record: dict) -> list[tuple[str, str]]:
    if "ethUsdc" in record:
        pool = record["ethUsdc"]
        out = [("hook", record["hook"]), ("source", record["source"])]
        out += [(f"library {lib.split(':')[1]}", lib.split(":")[2]) for lib in record["libraries"]]
        out += [("registry", pool["registry"]), ("stats", pool["stats"]), ("pool id", pool["poolId"]), ("currency1", pool["currency1"])]
        return out
    out = [(key, record[key]) for key in MAIN_KEYS if record.get(key)]
    out += [(f"library {lib.split(':')[1]}", lib.split(":")[2]) for lib in record.get("libraries", [])]
    # a contract sent after the kit, recorded with its own send (script/mandate-fill.sh writes "mandateFill")
    out += [(key, record[key]["address"]) for key in ("mandateFill",) if record.get(key)]
    return out


def missing(record: dict, doc: str) -> list[str]:
    return [f"{name} {addr}" for name, addr in wanted(record) if f"`{addr}`" not in doc]


def main() -> int:
    records = [(path.name, json.loads(path.read_text())) for path in RECORDS]
    doc = DOC.read_text()
    if "--self-test" in sys.argv:
        for file, record in records:
            name, addr = wanted(record)[0]
            broken = doc.replace(addr, addr[:-1] + ("0" if addr[-1] != "0" else "1"))
            if missing(record, doc) or not missing(record, broken):
                print(f"on-chain-check self-test FAILED: the check did not tell a changed {name} address of {file} from the real one")
                return 1
            print(f"on-chain-check self-test: a changed {name} address of {file} is caught")
        return 0
    failed = False
    for file, record in records:
        gaps = missing(record, doc)
        for g in gaps:
            print(f"docs/ON-CHAIN.md lacks {file}'s {g}")
        if gaps:
            failed = True
        else:
            print(f"on-chain-check: docs/ON-CHAIN.md names all {len(wanted(record))} addresses of {file}")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
