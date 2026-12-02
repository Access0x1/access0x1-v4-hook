#!/usr/bin/env python3
"""The six libraries a live Mandate hook is linked to, read from the chain, and the proof that they are THIS build's.

    python3 script/utils/live_libraries.py <rpc url> <live hook address>

Prints one `path:Name:address` line per library (what `forge --libraries` takes), or stops. It reads the library addresses out of
the live hook's own runtime code, at the places this build's artifact says they sit (deployedBytecode.linkReferences). Then:
  - the live hook's code must equal this build's Mandate runtime code with those addresses filled in (immutables aside);
  - each library's code on the chain must equal this build's library runtime code, linked the same way (a library's own address,
    which the compiler writes at the start of its code, aside).
So a hook created with these lines runs on exactly the code this tree's tests ran, whatever the network and whatever a record says.
Artifacts are read from .forge/out (the main build): run `forge build` first if a source changed.
"""
import json
import pathlib
import subprocess
import sys

OUT = pathlib.Path(__file__).resolve().parent.parent.parent / ".forge" / "out"

def stop(msg):
    sys.exit(f"STOP: {msg}")

def code_at(rpc, address):
    r = subprocess.run(["cast", "code", address, "--rpc-url", rpc], capture_output=True, text=True)
    if r.returncode != 0 or len(r.stdout.strip()) < 4:
        stop(f"no code at {address}")
    return bytearray.fromhex(r.stdout.strip()[2:])

def artifact(name):
    f = OUT / f"{name}.sol" / f"{name}.json"
    if not f.exists():
        stop(f"no artifact {f}: run forge build")
    return json.loads(f.read_text())["deployedBytecode"]

def placed(dep, addresses, own_address_masked=False):
    """This build's runtime code with every library placeholder replaced; returns (bytes, ranges to ignore)."""
    hexcode = dep["object"][2:]
    raw = bytearray(len(hexcode) // 2)
    for i in range(len(raw)):
        pair = hexcode[2 * i:2 * i + 2]
        raw[i] = int(pair, 16) if "_" not in pair and "$" not in pair else 0
    for libs in dep.get("linkReferences", {}).values():
        for name, spots in libs.items():
            for s in spots:
                raw[s["start"]:s["start"] + 20] = bytes.fromhex(addresses[name][2:])
    ignore = [(s["start"], s["length"]) for spots in dep.get("immutableReferences", {}).values() for s in spots]
    if own_address_masked:
        ignore.append((1, 20))  # PUSH20 <the library's own address>, written at deployment
    return raw, ignore

def same(a, b, ignore):
    if len(a) != len(b):
        return False
    a, b = bytearray(a), bytearray(b)
    for start, length in ignore:
        a[start:start + length] = bytes(length)
        b[start:start + length] = bytes(length)
    return a == b

def main():
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    rpc, hook = sys.argv[1], sys.argv[2]
    dep = artifact("Mandate")
    live = code_at(rpc, hook)
    addresses, lines = {}, []
    for path, libs in dep["linkReferences"].items():
        for name, spots in libs.items():
            found = {bytes(live[s["start"]:s["start"] + 20]).hex() for s in spots}
            if len(found) != 1:
                stop(f"the live hook names more than one address for {name}")
            raw = "0x" + found.pop()
            addresses[name] = subprocess.run(["cast", "to-check-sum-address", raw], capture_output=True, text=True).stdout.strip()
            lines.append(f"{path}:{name}:{addresses[name]}")
    if len(addresses) != 6:
        stop(f"this build links {len(addresses)} libraries, not six")
    built, ignore = placed(dep, addresses)
    if not same(built, live, ignore):
        stop(f"the hook at {hook} is not this build's Mandate")
    for name, address in addresses.items():
        lib = artifact(name)
        lib_addresses = dict(addresses)
        built, ignore = placed(lib, lib_addresses, own_address_masked=True)
        if not same(built, code_at(rpc, address), ignore):
            stop(f"the library {name} at {address} is not this build's")
    print("\n".join(sorted(lines)))

main()
