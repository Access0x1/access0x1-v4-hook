#!/usr/bin/env python3
"""verify-local.py: what Sourcify and Etherscan will be asked, checked on a fork before anything is sent.

    python3 -I script/verify-local.py <solc> <rpc> <broadcast run json> <name> <address> <standard json> <args hex|guess>

The live `verify` step submits, for each contract the deploy created, forge's standard JSON input (the exact sources,
compiler settings and linked libraries `forge verify-contract` sends) and the constructor arguments. This is the same
submission judged locally, the way a verifier judges it:

  - the standard JSON is compiled with the pinned solc, and the contract `<name>` is taken from its output;
  - runtime: the code at <address> on the fork equals the compiled deployedBytecode, with only the immutable
    references masked (and, for a library, the 20 bytes of its own address that the EVM writes at deployment);
  - creation: the input of the transaction that created <address> (from forge's broadcast record of the run; for a
    CREATE2 creation through the deterministic deployer, after its 32-byte salt) is the compiled creation bytecode
    followed by exactly the constructor arguments the live step passes (<args hex>), or by any arguments (guess:
    the live step lets the verifier read them from the creation transaction itself).

Reads only: eth_getCode at <address>. Prints one line; exits 1 on any difference. No key, no network beyond <rpc>.
"""
import json
import subprocess
import sys
import urllib.request


def rpc(url, method, params):
    body = json.dumps({"jsonrpc": "2.0", "id": 1, "method": method, "params": params}).encode()
    req = urllib.request.Request(url, body, {"Content-Type": "application/json", "User-Agent": "verify-local"})
    with urllib.request.urlopen(req, timeout=30) as r:
        out = json.load(r)
    if "error" in out:
        raise SystemExit(f"STOP: {method}: {out['error']}")
    return out["result"]


def strip0x(h):
    return h[2:] if h.startswith("0x") else h


def main():
    if len(sys.argv) != 8:
        raise SystemExit(__doc__)
    solc, url, record, name, address, std_path, args = sys.argv[1:]
    address = address.lower()
    with open(std_path) as f:
        std = json.load(f)
    out = subprocess.run([solc, "--standard-json"], input=json.dumps(std).encode(), capture_output=True, check=True)
    result = json.loads(out.stdout)
    errors = [e for e in result.get("errors", []) if e.get("severity") == "error"]
    if errors:
        raise SystemExit(f"  FAIL {name} {address}: the standard JSON does not compile: {errors[0].get('message')}")
    found = [c for src in result["contracts"].values() for n, c in src.items() if n == name]
    if len(found) != 1:
        raise SystemExit(f"  FAIL {name} {address}: the standard JSON compiles {len(found)} contracts named {name}")
    evm = found[0]["evm"]
    runtime = bytearray.fromhex(evm["deployedBytecode"]["object"])
    creation = evm["bytecode"]["object"]
    if "__$" in creation or "__$" in evm["deployedBytecode"]["object"]:
        raise SystemExit(f"  FAIL {name} {address}: a library is not linked in the standard JSON")

    onchain = bytearray.fromhex(strip0x(rpc(url, "eth_getCode", [address, "latest"])))
    masks = [(r["start"], r["length"]) for refs in evm["deployedBytecode"].get("immutableReferences", {}).values() for r in refs]
    if runtime[:1] == b"\x73" and runtime[1:21] == bytes(20):
        masks.append((1, 20))  # a library's call guard: PUSH20 of its own address, written at deployment
    if len(onchain) != len(runtime):
        raise SystemExit(f"  FAIL {name} {address}: runtime is {len(onchain)} bytes on the fork, {len(runtime)} compiled")
    for start, length in masks:
        onchain[start:start + length] = bytes(length)
        runtime[start:start + length] = bytes(length)
    if onchain != runtime:
        first = next(i for i in range(len(runtime)) if onchain[i] != runtime[i])
        raise SystemExit(f"  FAIL {name} {address}: runtime differs from the compiled code at byte {first}")

    with open(record) as f:
        run = json.load(f)
    txs = [t for t in run["transactions"] if (t.get("contractAddress") or "").lower() == address]
    if len(txs) != 1:
        raise SystemExit(f"  FAIL {name} {address}: {len(txs)} creations of it in {record}")
    tx = txs[0]
    data = strip0x(tx["transaction"]["input"]).lower()
    if tx.get("transactionType") == "CREATE2":
        data = data[64:]  # the deterministic deployer takes salt (32 bytes), then the initcode
    if not data.startswith(creation.lower()):
        raise SystemExit(f"  FAIL {name} {address}: the creation input does not start with the compiled creation code")
    rest = data[len(creation):]
    if args != "guess" and rest != strip0x(args).lower():
        raise SystemExit(f"  FAIL {name} {address}: the constructor arguments the live step passes are not the ones it was created with")
    how = "guessed by the verifier" if args == "guess" else "as the live step passes them"
    print(f"  local {name} {address}: runtime {len(runtime)} bytes and creation code match, {len(rest) // 2} bytes of arguments {how}")


if __name__ == "__main__":
    main()
