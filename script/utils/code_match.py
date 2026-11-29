#!/usr/bin/env python3
"""The code a rehearsal deployed is the code this commit builds, contract by contract (the v1 pin, owner 2026-11-22: "it should always
happen if someone runs our thing").

    python3 script/utils/code_match.py <fork broadcast record> <fork rpc> [Name=0xaddress ...]

Every contract of the record (its CREATE and CREATE2 transactions and its linked libraries, as script/utils/explorer_verify.py lists
them), plus any Name=address given (every contract the kits create through CreateX's CREATE3, which forge's record shows as a call:
the wrappers pass each from the stage's own manifest, the hook included), is read back from the fork with eth_getCode and compared with .forge/out/<file>/<Name>.json's deployedBytecode, byte for byte, outside the places a build
cannot know: its immutables (set by the constructor, per chain), its linked library addresses (per deployer nonce), and, in a library,
the PUSH20 of its own address that solc puts first. The first two are masked by the artifact's own immutableReferences and
linkReferences, the third only where the fork holds exactly that library's own address, never by a guess.

Prints one JSON object on standard output: {Name: {"address", "runtimeHash", "buildHash"}}.
  runtimeHash  keccak256 of the code on the fork: what `cast codehash <address>` answers on the live chain once the kit is sent
  buildHash    keccak256 of the build's runtime code with the immutables and library addresses zeroed: the same on every chain
Exits 1 (STOP) if any contract differs, has no code, or has no artifact. Sends nothing.
"""
import json
import os
import subprocess
import sys
import urllib.request

sys.dont_write_bytecode = True  # no __pycache__ in script/utils: the next rehearsal's clean-tree check would stop on it
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from explorer_verify import OUT, contracts, source_path  # noqa: E402


def stop(msg):
    sys.exit(f"STOP: {msg}")


def code_at(rpc, addr):
    body = json.dumps({"jsonrpc": "2.0", "id": 1, "method": "eth_getCode", "params": [addr, "latest"]}).encode()
    req = urllib.request.Request(rpc, body, {"content-type": "application/json"})
    with urllib.request.urlopen(req, timeout=60) as r:
        out = json.load(r)
    if "error" in out:
        stop(f"eth_getCode {addr}: {out['error']}")
    return out["result"][2:].lower()


def keccak(hexstr):
    r = subprocess.run(["cast", "keccak", "0x" + hexstr], capture_output=True, text=True)
    if r.returncode != 0:
        stop(f"cast keccak: {r.stderr.strip()[:200]}")
    return r.stdout.strip()


def masked(hexstr, ranges):
    b = list(hexstr)
    for start, length in ranges:
        b[2 * start: 2 * (start + length)] = "0" * (2 * length)
    return "".join(b)


def main():
    if len(sys.argv) < 3:
        stop("usage: code_match.py <fork broadcast record> <fork rpc> [Name=0xaddress ...]")
    record, rpc = sys.argv[1], sys.argv[2]
    found, _ = contracts(record)
    items = [(c["name"], c["path"], c["address"]) for c in found]
    for extra in sys.argv[3:]:
        name, addr = extra.split("=")
        if addr.lower() not in {a.lower() for _, _, a in items}:
            items.append((name, source_path(name), addr))
    result = {}
    for name, path, addr in items:
        art = os.path.join(OUT, os.path.basename(path), f"{name}.json")
        if not os.path.exists(art):
            stop(f"no build artifact {art}: run forge build first")
        dep = json.load(open(art))["deployedBytecode"]
        built = dep["object"][2:].lower() if dep["object"].startswith("0x") else dep["object"].lower()
        ranges = [(r["start"], r["length"]) for refs in (dep.get("immutableReferences") or {}).values() for r in refs]
        ranges += [(r["start"], r["length"]) for f in (dep.get("linkReferences") or {}).values() for refs in f.values() for r in refs]
        live = code_at(rpc, addr)
        if not live:
            stop(f"{name} at {addr}: no code on the fork")
        # a library's runtime code opens with PUSH20 <its own address> (solc's guard against a direct call): the build has 20 zero
        # bytes there; accepted only when the fork holds exactly the library's own address in them
        if built.startswith("73" + "0" * 40) and live[2:42] == addr.lower()[2:]:
            ranges.append((1, 20))
        if len(live) != len(built):
            stop(f"{name} at {addr}: the fork holds {len(live) // 2:,} bytes, this commit builds {len(built) // 2:,}")
        build_masked = masked(built, ranges)
        if masked(live, ranges) != build_masked:
            stop(f"{name} at {addr}: the fork's code differs from this commit's build outside its immutables and library addresses")
        key = name if name not in result else f"{name}@{addr}"
        result[key] = {"address": addr, "runtimeHash": keccak(live), "buildHash": keccak(build_masked)}
    if not any(os.path.basename(p) == "Mandate.sol" for _, p, _ in items):
        stop("the hook (Mandate) is not among the contracts compared: pass Mandate=<address>")
    json.dump(result, sys.stdout, indent=1)
    print()
    print(f"ok   {len(result)} contracts: the fork's runtime code is this commit's build, byte for byte outside the immutables and "
          "linked library addresses", file=sys.stderr)


if __name__ == "__main__":
    main()
