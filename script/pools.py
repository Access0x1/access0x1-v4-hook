#!/usr/bin/env python3
"""Every Uniswap v4 pool on Robinhood Chain that holds one of our coins, read from the PoolManager's Initialize events.

Run:  python3 script/pools.py     writes deployments/4663.pools.json (it carries on from the block it last read)

The coins are every stock in deployments/4663.stocks.json plus WETH (the chain's canonical WETH, Robinhood's contracts page).
The chain has hundreds of thousands of pools, nearly all of them junk, so the events are asked for by coin (a topic filter on
currency0, then on currency1), never all at once: the public node then answers large block ranges. Only the key of a pool a
route could use is kept; how deep a pool is comes from StateView when script/stocks.py picks routes. Nothing here signs or sends.
"""
import json, os, subprocess

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, "..", "deployments", "4663.pools.json")
STOCKS = os.path.join(HERE, "..", "deployments", "4663.stocks.json")
RPC = os.environ.get("RPC_URL", "https://rpc.mainnet.chain.robinhood.com")
PM = "0x8366a39cc670b4001a1121b8f6a443a643e40951"
INITIALIZE = "0xdd466e674ea557f56295e2d0218a125ea4b4f0f6f3307b95f85e6110838d6438"
WETH = "0x0bd7d308f8e1639fab988df18a8011f41eacad73"
# StockGate takes a hop only when its pool has no hook or the Mandate hook, so only those pools are kept (most of the chain's
# pools carry some other hook and could never be a route).
ROUTABLE = {"0x" + "0" * 40, "0x0e35514b94e46fbd75db57606173f72b3e0628c8"}


def logs(lo, hi, topics):
    out = subprocess.run(["cast", "rpc", "eth_getLogs", json.dumps(
        {"address": PM, "fromBlock": hex(lo), "toBlock": hex(hi), "topics": topics}), "--rpc-url", RPC],
        capture_output=True, text=True)
    if out.returncode:
        raise RuntimeError(out.stderr[:160])
    return json.loads(out.stdout)


def scan(topics, lo, head):
    got, step = [], 10_000_000  # the public node answers at most 10,000,000 blocks a request
    while lo <= head:
        hi = min(lo + step - 1, head)
        try:
            got += logs(lo, hi, topics)
            lo = hi + 1
        except RuntimeError:
            step = max(step // 4, 50_000)  # a range with too many logs: ask for less
    return got


def record(x):
    d = x["data"][2:]
    sp = int(d[64:128], 16)
    sp = sp - (1 << 256) if sp >> 255 else sp
    return {"id": x["topics"][1], "c0": "0x" + x["topics"][2][-40:], "c1": "0x" + x["topics"][3][-40:],
            "fee": int(d[0:64], 16), "spacing": sp, "hooks": "0x" + d[128 + 24:192]}


def main():
    coins = sorted({s["token"] for s in json.load(open(STOCKS))["stocks"]} | {WETH})
    old = json.load(open(OUT)) if os.path.exists(OUT) else {"head": -1, "coins": [], "pools": []}
    head = int(subprocess.check_output(["cast", "block-number", "--rpc-url", RPC]).decode())
    pools = {p["id"]: p for p in old["pools"] if p["hooks"] in ROUTABLE}
    for c in coins:
        lo = old["head"] + 1 if c in old["coins"] else 0  # a new coin is read from the start
        w = "0x" + c[2:].rjust(64, "0")
        for topics in ([INITIALIZE, None, w], [INITIALIZE, None, None, w]):
            for x in scan(topics, lo, head):
                r = record(x)
                if r["hooks"] in ROUTABLE:
                    pools[r["id"]] = r
        print(c, sum(1 for p in pools.values() if c in (p["c0"], p["c1"])), flush=True)
    with open(OUT, "w") as fh:
        json.dump({"head": head, "coins": coins, "pools": sorted(pools.values(), key=lambda p: p["id"])}, fh, indent=1)
        fh.write("\n")
    print(f"block {head}: {len(pools)} pools hold one of {len(coins)} coins; written {os.path.relpath(OUT)}")


if __name__ == "__main__":
    main()
