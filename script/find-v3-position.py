#!/usr/bin/env python3
"""find-v3-position.py: a REAL Uniswap v3 position of a pool's pair, for script/seed-and-earn.sh's migration step.

    python3 -I script/find-v3-position.py <rpc> <position manager> <v3 pool> <scan max> [<min value>]

Read only (eth_call and eth_getCode against <rpc>, a keyless public endpoint is enough): walks the position manager's
positions from the newest down, <scan max> at most, 400 per Multicall3 call, and prints the first one that

  - is of the pool's own pair and fee tier (token0, token1, fee as the pool answers them),
  - holds liquidity and is in range at the pool's current tick (so it holds both tokens and buys shares of both),
  - is owned by a plain account (no code): a person's wallet, not a vault or another contract,
  - and, given <min value>, whose principal is worth at least that many raw units of the v3 pool's token0 at the
    pool's own price (USDC units on Unichain's WETH/USDC pool), so the move is a provider's, not dust.

Output, one line: "<tokenId> <owner> <liquidity> <tickLower> <tickUpper> <pool tick> <scanned>". Exit 1 and a line on
stderr when none is found within <scan max>. Python standard library only; no key, nothing written.
"""
import json
import sys
import urllib.request

MULTICALL3 = "0xcA11bde05977b3631167028862bE2a173976CA11"
SEL_POSITIONS = "99fbab88"
SEL_OWNER_OF = "6352211e"
SEL_TOTAL_SUPPLY = "18160ddd"
SEL_TOKEN_BY_INDEX = "4f6ccce7"
SEL_SLOT0 = "3850c7bd"
SEL_TOKEN0 = "0dfe1681"
SEL_TOKEN1 = "d21220a7"
SEL_FEE = "ddca3f43"
SEL_AGGREGATE3 = "82ad56cb"
BATCH = 400


def rpc(url, method, params):
    body = json.dumps({"jsonrpc": "2.0", "id": 1, "method": method, "params": params}).encode()
    req = urllib.request.Request(url, body, {"content-type": "application/json", "user-agent": "find-v3-position"})
    with urllib.request.urlopen(req, timeout=60) as r:
        out = json.loads(r.read())
    if "error" in out:
        raise RuntimeError(f"{method}: {out['error'].get('message', out['error'])}")
    return out["result"]


def call(url, to, data):
    return rpc(url, "eth_call", [{"to": to, "data": "0x" + data}, "latest"])[2:]


def word(n):
    return format(n % (1 << 256), "064x")


def words(hexdata):
    return [hexdata[i:i + 64] for i in range(0, len(hexdata), 64)]


def signed(w, bits):
    v = int(w, 16) & ((1 << bits) - 1)
    return v - (1 << bits) if v >> (bits - 1) else v


def addr(w):
    return "0x" + w[-40:]


def aggregate3(url, target, calldatas):
    """Multicall3.aggregate3 with allowFailure = true for each call; returns [(ok, returnHex)]."""
    n = len(calldatas)
    tgt = word(int(target, 16))
    tuples = []
    for cd in calldatas:
        padded = cd + "0" * ((-len(cd)) % 64)
        tuples.append(tgt + word(1) + word(0x60) + word(len(cd) // 2) + padded)
    offsets, at = [], n * 32
    for t in tuples:
        offsets.append(word(at))
        at += len(t) // 2
    data = SEL_AGGREGATE3 + word(0x20) + word(n) + "".join(offsets) + "".join(tuples)
    ret = call(url, MULTICALL3, data)
    base = int(ret[0:64], 16) * 2
    count = int(ret[base:base + 64], 16)
    head = base + 64
    out = []
    for i in range(count):
        t = head + int(ret[head + i * 64:head + (i + 1) * 64], 16) * 2
        ok = int(ret[t:t + 64], 16) == 1
        b = t + int(ret[t + 64:t + 128], 16) * 2
        ln = int(ret[b:b + 64], 16)
        out.append((ok, ret[b + 64:b + 64 + ln * 2]))
    return out


def value0(liq, lo, hi, s):
    """An in-range position's principal in raw units of token0 at the pool's price (a float estimate, for a filter only)."""
    sa, sb = 1.0001 ** (lo / 2), 1.0001 ** (hi / 2)
    a0 = liq * (sb - s) / (s * sb)
    a1 = liq * (s - sa)
    return a0 + a1 / (s * s)


def main():
    if len(sys.argv) not in (5, 6):
        print(__doc__, file=sys.stderr)
        sys.exit(2)
    url, nfpm, pool, scan_max = sys.argv[1], sys.argv[2], sys.argv[3], int(sys.argv[4])
    min_value = int(sys.argv[5]) if len(sys.argv) == 6 else 0
    t0 = addr(call(url, pool, SEL_TOKEN0)).lower()
    t1 = addr(call(url, pool, SEL_TOKEN1)).lower()
    fee = int(call(url, pool, SEL_FEE), 16)
    slot0 = words(call(url, pool, SEL_SLOT0))
    tick = signed(slot0[1], 24)
    sqrt_p = int(slot0[0], 16) / 2**96
    total = int(call(url, nfpm, SEL_TOTAL_SUPPLY), 16)
    newest = int(call(url, nfpm, SEL_TOKEN_BY_INDEX + word(total - 1)), 16)
    scanned, top = 0, newest
    while scanned < scan_max and top > 0:
        ids = list(range(top, max(top - BATCH, 0), -1))
        res = aggregate3(url, nfpm, [SEL_POSITIONS + word(i) for i in ids])
        scanned += len(ids)
        top -= len(ids)
        hits = []
        for i, (ok, r) in zip(ids, res):
            if not ok or len(r) < 12 * 64:
                continue  # burned, or never minted
            w = words(r)
            if addr(w[2]).lower() != t0 or addr(w[3]).lower() != t1 or int(w[4], 16) != fee:
                continue
            lo, hi, liq = signed(w[5], 24), signed(w[6], 24), int(w[7], 16)
            if liq > 0 and lo <= tick < hi and value0(liq, lo, hi, sqrt_p) >= min_value:
                hits.append((i, liq, lo, hi))
        if not hits:
            continue
        owners = aggregate3(url, nfpm, [SEL_OWNER_OF + word(h[0]) for h in hits])
        for (i, liq, lo, hi), (ok, r) in zip(hits, owners):
            if not ok:
                continue
            owner = addr(r)
            if rpc(url, "eth_getCode", [owner, "latest"]) not in ("0x", "0x0"):
                continue  # a contract (a vault, a Safe, a delegated account): not a plain holder
            print(f"{i} {owner} {liq} {lo} {hi} {tick} {scanned}")
            return
    print(f"no in-range position of {t0}/{t1} fee {fee} owned by a plain account in the newest {scanned} ids", file=sys.stderr)
    sys.exit(1)


if __name__ == "__main__":
    main()
