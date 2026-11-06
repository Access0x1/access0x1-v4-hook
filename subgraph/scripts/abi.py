#!/usr/bin/env python3
"""Writes abis/Access0x1V4Hook.json: the hook's ABI plus the events of its linked libraries.

The hook's two modes (routed 0x28C0, CoW 0x2888) are one contract, so one ABI serves both data sources. The order
books (Access0x1CoW, Access0x1Limits), the signed intents (Access0x1Intents) and the plug-in call (Access0x1Plugins)
are linked libraries that run on the hook's storage by DELEGATECALL, so their events are emitted FROM THE HOOK'S
ADDRESS but declared outside the hook, and `forge inspect Access0x1V4Hook abi` leaves them out. The manifest can only
subscribe to an event the data source's ABI declares, so this script merges them in.

Usage, from subgraph/:
    python3 -I scripts/abi.py            # (re)write abis/Access0x1V4Hook.json from the compiled source
    python3 -I scripts/abi.py --check    # exit 1 if the committed file differs from a fresh merge

Needs Foundry (`forge`) and the repository one level up. Nothing here reads the network.
"""

import json
import os
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
SUBGRAPH = os.path.dirname(HERE)
REPO = os.path.dirname(SUBGRAPH)
OUT = os.path.join(SUBGRAPH, "abis", "Access0x1V4Hook.json")

HOOK = "Access0x1V4Hook"
# Libraries whose events the hook emits from its own address (src/Access0x1V4Hook.sol: `_orders`, `execute`, `_tell`).
LIBRARIES = ["Access0x1CoW", "Access0x1Limits", "Access0x1Intents", "Access0x1Plugins"]


def inspect(contract):
    """`forge inspect <contract> abi --json`, run in the repository root, parsed."""
    done = subprocess.run(
        ["forge", "inspect", contract, "abi", "--json"], cwd=REPO, capture_output=True, text=True, check=False
    )
    if done.returncode != 0:
        sys.stderr.write(done.stderr)
        raise SystemExit("forge inspect %s failed with exit %d" % (contract, done.returncode))
    return json.loads(done.stdout)


def signature(entry):
    return entry["name"] + "(" + ",".join(i["type"] for i in entry["inputs"]) + ")"


def merged():
    abi = inspect(HOOK)
    have = {signature(e) for e in abi if e["type"] == "event"}
    added = []
    for lib in LIBRARIES:
        for entry in inspect(lib):
            if entry["type"] != "event":
                continue
            sig = signature(entry)
            if sig in have:
                continue
            have.add(sig)
            abi.append(entry)
            added.append((lib, sig))
    # Deterministic: forge already sorts by name within a type; keep every entry, sort events and functions by name.
    order = {"constructor": 0, "receive": 1, "fallback": 2, "function": 3, "event": 4, "error": 5}
    abi.sort(key=lambda e: (order.get(e["type"], 9), e.get("name", "")))
    return abi, added


def main():
    abi, added = merged()
    text = json.dumps(abi, indent=2) + "\n"
    events = sum(1 for e in abi if e["type"] == "event")
    if "--check" in sys.argv[1:]:
        try:
            current = open(OUT).read()
        except FileNotFoundError:
            raise SystemExit("%s is missing; run scripts/abi.py" % OUT)
        if current != text:
            raise SystemExit("%s differs from a fresh merge; run scripts/abi.py" % OUT)
        print("abi ok: %d entries, %d events (%d from libraries)" % (len(abi), events, len(added)))
        return
    os.makedirs(os.path.dirname(OUT), exist_ok=True)
    with open(OUT, "w") as f:
        f.write(text)
    print("wrote %s: %d entries, %d events" % (os.path.relpath(OUT, SUBGRAPH), len(abi), events))
    for lib, sig in added:
        print("  + %s from %s" % (sig, lib))


if __name__ == "__main__":
    main()
