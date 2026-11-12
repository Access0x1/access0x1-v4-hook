#!/usr/bin/env python3
"""no-upgrade.py: read from the chain that no contract of a deployed kit can be upgraded.

    python3 -I script/no-upgrade.py <rpc> hook=<address> lens=<address> price=<address> ...

For every address, and for every library a hook's own code names:
  - the proxy slots are empty: EIP-1967 implementation, admin and beacon, EIP-1822 PROXIABLE, the zeppelinos slot;
  - the code can run no SELFDESTRUCT and no CALLCODE;
  - only the hook delegates (DELEGATECALL), and only into contracts whose addresses are 20-byte constants of its own
    code (its linked libraries). One of them (Access0x1Modes) delegates on, into the two order libraries whose
    addresses are constants of its code; those and the rest delegate to nothing.

Reachable opcodes only: instruction boundaries are the EVM's own (a linear scan skipping push data, the scan that
decides which JUMPDESTs are valid), and after STOP, JUMP, RETURN, REVERT, INVALID or SELFDESTRUCT nothing runs until the
next JUMPDEST. Bytes there are data the code copies (measured 2026-11-05: the CoW library ends in a 32-byte constant
holding 0xFF). The same rule, with controls that catch a real proxy, is test/NoUpgrade.t.sol.

Reads only: eth_chainId, eth_blockNumber, eth_getCode, eth_getStorageAt, all at one block. No key, no write.
Prints one line per contract in deploy.sh's read-back style; exits 1 if any contract has an upgrade path.
"""
import json
import sys
import urllib.request

SLOTS = {
    "EIP-1967 implementation": "0x360894a13ba1a3210667c828492db98dca3e2076cc3735a920a3ca505d382bbc",
    "EIP-1967 admin": "0xb53127684a568b3173ae13b9f8a6016e243e63b6e8ee1178d6a717850b5d6103",
    "EIP-1967 beacon": "0xa3f0ad74e5423aebfd80d3ef4346578335a9a72aeaee59ff6cb3582b35133d50",
    "EIP-1822 PROXIABLE": "0xc5f16f0fcc639fa48a6947836d9850f504798523bf8c9a3a87d5876cf622bcf7",
    "zeppelinos implementation": "0x7050c9e0f4ca769c69bd3a8ef740bc37934f8e2c036e5a723fd8ee048ed3f8c3",
}
TERMINATORS = {0x00, 0x56, 0xF3, 0xFD, 0xFE, 0xFF}  # STOP JUMP RETURN REVERT INVALID SELFDESTRUCT
HOOKS = ("hook",)


def rpc(url, method, params):
    body = json.dumps({"jsonrpc": "2.0", "id": 1, "method": method, "params": params}).encode()
    req = urllib.request.Request(url, body, {"Content-Type": "application/json", "User-Agent": "no-upgrade-check"})
    with urllib.request.urlopen(req, timeout=30) as r:
        out = json.load(r)
    if "error" in out:
        raise SystemExit(f"STOP: {method} answered {out['error']}")
    return out["result"]


def scan(code):
    """Counts of reachable SELFDESTRUCT, CALLCODE and DELEGATECALL, and the reachable 20-byte constants."""
    counts = {0xFF: 0, 0xF2: 0, 0xF4: 0}
    pushed = []
    reachable, i = True, 0
    while i < len(code):
        op = code[i]
        if op == 0x5B:
            reachable = True
        if 0x60 <= op <= 0x7F:
            n = op - 0x5F
            if reachable and n == 20 and i + 21 <= len(code):
                pushed.append("0x" + code[i + 1:i + 21].hex())
            i += 1 + n
            continue
        if reachable and op in counts:
            counts[op] += 1
        if op in TERMINATORS:
            reachable = False
        i += 1
    return counts, pushed


def main():
    if len(sys.argv) < 3:
        raise SystemExit(__doc__)
    url = sys.argv[1]
    targets = [a.split("=", 1) for a in sys.argv[2:]]
    block = rpc(url, "eth_blockNumber", [])
    code_of = {}

    def code(addr):
        if addr not in code_of:
            code_of[addr] = bytes.fromhex(rpc(url, "eth_getCode", [addr, block])[2:])
        return code_of[addr]

    def why(addr, may_delegate):
        """('', libraries) when `addr` has no upgrade path, else (reason, [])."""
        c = code(addr)
        if not c:
            return "no code", []
        for name, slot in SLOTS.items():
            if int(rpc(url, "eth_getStorageAt", [addr, slot, block]), 16):
                return f"its {name} slot is set", []
        counts, pushed = scan(c)
        if counts[0xFF]:
            return "it can SELFDESTRUCT", []
        if counts[0xF2]:
            return "it can CALLCODE", []
        if not counts[0xF4]:
            return "", []
        if not may_delegate:
            return "it delegates", []
        libs = sorted({p for p in pushed if p != addr.lower() and code(p)})
        if not libs:
            return "it delegates, and its code names no contract", []
        return "", libs

    bad = 0
    lib_sets = {}
    print(f"  no upgrade path, read at block {int(block, 16)} of chain {int(rpc(url, 'eth_chainId', []), 16)}:")
    for name, addr in targets:
        reason, libs = why(addr, name in HOOKS)
        if reason:
            print(f"  FAIL {name} {addr}: {reason}")
            bad += 1
            continue
        if name in HOOKS:
            lib_sets[name] = libs
            print(f"  ok   {name} {addr}: no proxy slot, no SELFDESTRUCT or CALLCODE, delegates only into the "
                  f"{len(libs)} libraries its code names")
        else:
            print(f"  ok   {name} {addr}: no proxy slot, no SELFDESTRUCT, CALLCODE or DELEGATECALL")
    below = set()
    for lib in sorted({l for libs in lib_sets.values() for l in libs}):
        reason, sub = why(lib, True)
        if reason:
            print(f"  FAIL library {lib}: {reason}")
            bad += 1
        elif sub:
            below.update(sub)
            print(f"  ok   library {lib}: no proxy slot, no SELFDESTRUCT or CALLCODE, delegates only into the "
                  f"{len(sub)} libraries its code names")
        else:
            print(f"  ok   library {lib}: no proxy slot, no SELFDESTRUCT, CALLCODE or DELEGATECALL")
    for lib in sorted(below):
        reason, _ = why(lib, False)
        if reason:
            print(f"  FAIL library {lib}: {reason}")
            bad += 1
        else:
            print(f"  ok   library {lib}: no proxy slot, no SELFDESTRUCT, CALLCODE or DELEGATECALL")
    sys.exit(1 if bad else 0)


main()
