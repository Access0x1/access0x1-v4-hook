#!/usr/bin/env python3
"""What the deployed bytecode says about upgradeability, read from the chain. It sends nothing.

    python3 script/delegate-targets.py <ethereum|base|unichain|robinhood>     one network; exit 1 on any failed check
    python3 script/delegate-targets.py all                                    the four main networks
    python3 script/delegate-targets.py --self-test                            proves each check fails on corrupted input

The hook calls its linked libraries by DELEGATECALL: every Solidity contract with linked libraries does. "Not upgradeable" is
therefore not "no delegatecall"; it is the five facts this script reads, for the hook and for each library the record
deployments/<chainId>.mandate.json names as linked:

  1. every 20-byte constant in the code that holds code on that network is one of the record's linked libraries (the source has no
     hand-written delegatecall: `grep -rn delegatecall src/Mandate.sol src/libraries` prints nothing, so a DELEGATECALL can reach
     only an address fixed in the bytecode);
  2. no SELFDESTRUCT, CALLCODE, CREATE or CREATE2 instruction in the hook or in any linked library;
  3. the hook's ERC-1967 implementation, admin and beacon slots are zero;
  4. the hook's sources() is the price source the record names (`source`, or `gate` on Robinhood Chain);
  5. that price source has no DELEGATECALL and none of the four instructions of check 2.

The code is walked one instruction at a time and PUSH data is skipped, so a constant is never read as an instruction. Bytes after
the code (metadata) are walked too, so a count can only be too high, never too low: a zero is a zero.
RPCs are keyless public ones; set RPC_<chainId> to use another.
"""
import json
import os
import pathlib
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
NETS = {
    "ethereum": ("1", "https://ethereum-rpc.publicnode.com"),
    "base": ("8453", "https://mainnet.base.org"),
    "unichain": ("130", "https://mainnet.unichain.org"),
    "robinhood": ("4663", "https://rpc.mainnet.chain.robinhood.com"),
}
WATCHED = {0xF4: "DELEGATECALL", 0xF2: "CALLCODE", 0xFF: "SELFDESTRUCT", 0xF0: "CREATE", 0xF5: "CREATE2"}
FORBIDDEN = ("CALLCODE", "SELFDESTRUCT", "CREATE", "CREATE2")
PROXY_SLOTS = {
    "implementation": "0x360894a13ba1a3210667c828492db98dca3e2076cc3735a920a3ca505d382bbc",
    "admin": "0xb53127684a568b3173ae13b9f8a6016e243e63b6e8ee1178d6a717850b5d6103",
    "beacon": "0xa3f0ad74e5423aebfd80d3ef4346578335a9a72aeaee59ff6cb3582b35133d50",
}


def walk(code_hex):
    """(count of each watched instruction, the set of 20-byte PUSH constants) of one deployed code."""
    b = bytes.fromhex(code_hex[2:] if code_hex.startswith("0x") else code_hex)
    counts, consts, i = {name: 0 for name in WATCHED.values()}, set(), 0
    while i < len(b):
        op = b[i]
        if 0x60 <= op <= 0x7F:  # PUSH1..PUSH32: the next n bytes are data
            n = op - 0x5F
            if n == 20:
                consts.add("0x" + b[i + 1:i + 21].hex())
            i += 1 + n
            continue
        if op in WATCHED:
            counts[WATCHED[op]] += 1
        i += 1
    return counts, consts


def judge(name, code_hex, libraries, has_code, may_delegate):
    """The failed checks of one contract, as sentences. `libraries` maps lower-case address -> name; `has_code(address)` says whether
    an address holds code on the network; `may_delegate` is False for the price source."""
    counts, consts = walk(code_hex)
    bad = []
    for op in FORBIDDEN:
        if counts[op]:
            bad.append(f"{name}: {counts[op]} {op} instruction(s)")
    if not may_delegate and counts["DELEGATECALL"]:
        bad.append(f"{name}: {counts['DELEGATECALL']} DELEGATECALL instruction(s) where none is expected")
    for c in sorted(consts):
        if int(c, 16) in (0, (1 << 160) - 1) or c in libraries:
            continue
        if has_code(c):
            bad.append(f"{name}: the constant {c} holds code and is not a linked library of the record")
    return counts, bad


def cast(*args):
    r = subprocess.run(["cast", *args], capture_output=True, text=True)
    if r.returncode != 0:
        raise SystemExit(f"STOP: cast {' '.join(args[:2])}: {r.stderr.strip()[:240]}")
    return r.stdout.strip()


def check(net):
    chain_id, rpc = NETS[net]
    rpc = os.environ.get(f"RPC_{chain_id}", rpc)
    record = json.loads((ROOT / "deployments" / f"{chain_id}.mandate.json").read_text())
    hook = record["hook"]
    source = record.get("source") or record.get("gate")
    # "src/libraries/Curation.sol:Curation:0x…" -> the hook's own libraries (a helper's library, such as FloatBook, is not the hook's)
    libraries = {entry.rsplit(":", 1)[1].lower(): entry.split(":")[1] for entry in record["libraries"]
                 if entry.startswith("src/libraries/")}
    sizes = {}

    def code_of(address):
        if address.lower() not in sizes:
            sizes[address.lower()] = cast("code", address, "--rpc-url", rpc)
        return sizes[address.lower()]

    def has_code(address):
        return len(code_of(address)) > 2

    failed = []
    print(f"{net} (chain {chain_id}), block {cast('block-number', '--rpc-url', rpc)}")
    for name, address in [("Mandate", hook)] + sorted((v, k) for k, v in libraries.items()):
        code = code_of(address)
        if len(code) <= 2:
            failed.append(f"{name} {address}: no code on this network")
            continue
        counts, bad = judge(name, code, libraries, has_code, may_delegate=True)
        failed += bad
        print(f"  {name:9} {address}  {(len(code) - 2) // 2:5} bytes  " + "  ".join(f"{k} {v}" for k, v in counts.items()))
    for slot_name, slot in PROXY_SLOTS.items():
        value = cast("storage", hook, slot, "--rpc-url", rpc)
        if int(value, 16) != 0:
            failed.append(f"Mandate: the ERC-1967 {slot_name} slot holds {value}")
    print("  ERC-1967 implementation, admin and beacon slots of the hook: " + ("zero" if not any("ERC-1967" in f for f in failed) else "NOT zero"))
    reads = cast("call", hook, "sources()(address)", "--rpc-url", rpc)
    if reads.lower() != source.lower():
        failed.append(f"Mandate: sources() is {reads}, the record names {source}")
    counts, bad = judge("price source", code_of(source), libraries, has_code, may_delegate=False)
    failed += bad
    print(f"  price source {source} (the hook's sources())  {(len(code_of(source)) - 2) // 2} bytes  " + "  ".join(f"{k} {v}" for k, v in counts.items()))
    for f in failed:
        print(f"  FAILED: {f}")
    print(f"  {net}: " + ("ok, the hook delegates only to its " + str(len(libraries)) + " linked libraries" if not failed else f"{len(failed)} check(s) failed"))
    return not failed


def self_test():
    """Each check must fail on input built to break it, and pass on clean input. No network."""
    lib = "0x" + "11" * 20
    foreign = "0x" + "22" * 20
    empty = "0x" + "33" * 20
    libraries = {lib: "Lib"}
    has_code = lambda a: a in (lib, foreign)  # noqa: E731
    push20 = lambda a: "73" + a[2:]  # noqa: E731
    clean = "0x6080" + push20(lib) + "5af4" + push20(empty) + "00"          # PUSH1 80, PUSH20 lib, GAS, DELEGATECALL, PUSH20 empty, STOP
    rows = [
        ("clean code passes", clean, True, []),
        ("a foreign address that holds code fails", "0x" + push20(foreign) + "5af4", True, ["holds code"]),
        ("SELFDESTRUCT fails", clean + "ff", True, ["SELFDESTRUCT"]),
        ("CREATE2 fails", clean + "f5", True, ["CREATE2"]),
        ("CALLCODE fails", clean + "f2", True, ["CALLCODE"]),
        ("CREATE fails", clean + "f0", True, ["CREATE "]),
        ("a DELEGATECALL in the price source fails", clean, False, ["DELEGATECALL"]),
        ("0xff inside PUSH data is data, not an instruction", "0x61ffff" + "7f" + "ff" * 32 + "00", True, []),
        ("an address that holds no code passes", "0x" + push20(empty) + "00", True, []),
    ]
    wrong = 0
    for title, code, may_delegate, expect in rows:
        _, bad = judge("x", code, libraries, has_code, may_delegate)
        ok = (not bad) if not expect else all(any(e in b for b in bad) for e in expect)
        wrong += not ok
        print(f"  {'ok  ' if ok else 'WRONG'} {title}" + ("" if ok else f": got {bad}"))
    counts, consts = walk("0x" + push20(lib) + "f4f4")
    ok = counts["DELEGATECALL"] == 2 and consts == {lib}
    wrong += not ok
    print(f"  {'ok  ' if ok else 'WRONG'} the walk counts 2 DELEGATECALL and finds the one constant")
    print("self-test: " + ("all rows as expected" if not wrong else f"{wrong} row(s) wrong"))
    return not wrong


def main(argv):
    if argv == ["--self-test"]:
        return 0 if self_test() else 1
    nets = list(NETS) if argv == ["all"] else argv
    if not nets or any(n not in NETS for n in nets):
        print(__doc__)
        return 2
    results = [check(n) for n in nets]
    return 0 if all(results) else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
