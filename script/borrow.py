#!/usr/bin/env python3
"""Every Morpho market on Robinhood Chain that lends USDG against a stock token we list, read from the chain.

Run:  python3 script/borrow.py        writes deployments/4663.borrow.json
      python3 script/borrow.py --app  also copies it into app/deployment.json (mandate.stocks.borrow), for the Borrow page

The markets come from Morpho's own CreateMarket events (Morpho Blue's address on chain 4663 from Morpho's address book,
morpho-org/sdks addresses.ts; the same one test/fork/LenderPot.fork.t.sol uses), asked for by Morpho's address and topic, never
typed by hand. A market is kept when it lends USDG, its collateral is a coin of deployments/4663.stocks.json, and it holds USDG
someone could borrow. For each stock the market with the most USDG left to borrow is the one the page offers. Every read is at one
block taken now (the public node keeps only recent state); a read that fails stops the script and nothing is written: a failed read
is not an empty market. Nothing here signs or sends.
"""
import json, os, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, "..", "deployments", "4663.borrow.json")
STOCKS = os.path.join(HERE, "..", "deployments", "4663.stocks.json")
APP = os.path.join(HERE, "..", "app", "deployment.json")
RPC = os.environ.get("RPC_URL", "https://rpc.mainnet.chain.robinhood.com")
MORPHO = "0x9d53d5e3bd5e8d4cbfa6db1ca238aea02e651010"
CREATE_MARKET = "0xac4b2400f169220b0c0afdde7a0b32e775ba727ea1cb30b35f935cdaab8683ac"
USDG = "0x5fc5360d0400a0fd4f2af552add042d716f1d168"
SEL = {"market": "0x5c60e39a", "price": "0xa035b1fe", "borrowRateView": "0x8c00bf6b"}
YEAR = 365 * 24 * 3600
# The page offers a stock's market only when at least this much USDG is left to borrow there (raw, 6 decimals: 1000 USDG). Most markets on
# chain 4663 hold a few dollars; offering one would show a loan nobody can take. The file keeps every market; the app gets the offered ones.
MIN_OFFER = 1000 * 10**6


def rpc(method, params):
    out = subprocess.run(["cast", "rpc", method, *[json.dumps(p) if not isinstance(p, str) else p for p in params], "--rpc-url", RPC],
                         capture_output=True, text=True)
    if out.returncode:
        raise RuntimeError(out.stderr.strip()[:200])
    return json.loads(out.stdout)


def call(to, data, block):
    return rpc("eth_call", [{"to": to, "data": data}, block])


def logs(lo, hi):
    return rpc("eth_getLogs", [{"address": MORPHO, "fromBlock": hex(lo), "toBlock": hex(hi), "topics": [CREATE_MARKET]}])


def scan(head):
    got, lo, step = [], 0, 10_000_000  # the public node answers at most 10,000,000 blocks a request
    while lo <= head:
        hi = min(lo + step - 1, head)
        try:
            got += logs(lo, hi)
            lo = hi + 1
        except RuntimeError:
            if step <= 50_000:
                raise
            step //= 4
    return got


def words(hexdata):
    d = hexdata[2:]
    return [d[i:i + 64] for i in range(0, len(d), 64)]


def addr(w):
    return "0x" + w[24:]


def main():
    stocks = {s["token"].lower(): s for s in json.load(open(STOCKS))["stocks"]}
    head_hex = rpc("eth_blockNumber", [])
    head = int(head_hex, 16)
    markets = []
    for x in scan(head):
        w = words(x["data"])
        loan, coll, oracle, irm, lltv = addr(w[0]), addr(w[1]), addr(w[2]), addr(w[3]), int(w[4], 16)
        if loan != USDG or coll not in stocks:
            continue
        markets.append({"id": x["topics"][1], "loanToken": loan, "collateralToken": coll, "oracle": oracle, "irm": irm, "lltv": lltv})
    block = rpc("eth_blockNumber", [])  # one block, taken now, for every read below
    kept, refused = [], []
    for m in markets:
        try:
            st = words(call(MORPHO, SEL["market"] + m["id"][2:], block))
        except RuntimeError as e:
            sys.exit(f"a read of market {m['id']} failed at block {int(block, 16)} ({e}): nothing written; run again")
        try:
            price = int(call(m["oracle"], SEL["price"], block), 16)
        except RuntimeError as e:
            if "execution reverted" not in str(e):
                sys.exit(f"the price read of market {m['id']} failed at block {int(block, 16)} ({e}): nothing written; run again")
            # The oracle itself refuses (a stale or paused feed). Morpho asks the same oracle on every borrow, so nobody can
            # borrow in this market now: it is left out and counted, never offered.
            refused.append({"id": m["id"], "collateralToken": m["collateralToken"], "why": str(e)[-120:]})
            continue
        supply, borrow = int(st[0], 16), int(st[2], 16)
        if supply <= borrow:
            continue  # nothing left to borrow
        params = "".join(w.rjust(64, "0") for w in [m["loanToken"][2:], m["collateralToken"][2:], m["oracle"][2:], m["irm"][2:],
                                                     hex(m["lltv"])[2:]])
        state = "".join(st[:6])
        try:
            per_second = int(call(m["irm"], SEL["borrowRateView"] + params + state, block), 16)
        except RuntimeError:
            per_second = None  # an IRM that cannot answer a view: the page says the rate is not known, never a guess
        s = stocks[m["collateralToken"]]
        kept.append({**m, "symbol": s["symbol"], "tokenDecimals": s["tokenDecimals"],
                     "supplyAssets": str(supply), "borrowAssets": str(borrow), "available": str(supply - borrow),
                     "oraclePrice": str(price), "borrowRatePerSecond": None if per_second is None else str(per_second),
                     "borrowRateYearBps": None if per_second is None else round(per_second * YEAR / 1e14)})
    best = {}
    for m in kept:
        b = best.get(m["symbol"])
        if b is None or int(m["available"]) > int(b["available"]):
            best[m["symbol"]] = m
    rec = {"chainId": 4663, "block": int(block, 16), "morpho": MORPHO, "loanToken": USDG,
           "about": "Morpho markets lending USDG against a stock token Mandate lists, the one with the most USDG left to borrow for each "
                    "stock (script/borrow.py). oraclePrice is Morpho's: USDG raw per collateral raw, scaled by 1e36. A loan above lltv of "
                    "what the collateral is worth at that price can be liquidated.",
           "markets": sorted(best.values(), key=lambda m: m["symbol"]),
           "allMarkets": len(kept), "oracleRefused": refused}
    with open(OUT, "w") as fh:
        json.dump(rec, fh, indent=1)
        fh.write("\n")
    print(f"block {rec['block']}: {len(markets)} USDG markets on a listed stock, {len(kept)} with USDG to borrow, {len(refused)} whose oracle refused, "
          f"offered for {len(best)} stocks ({' '.join(sorted(best))}); written {os.path.relpath(OUT)}")
    if "--app" in sys.argv:
        app = json.load(open(APP))
        offered = [{**m, "lltv": str(m["lltv"])} for m in rec["markets"] if int(m["available"]) >= MIN_OFFER]  # a string: no float on the way
        app["mandate"]["stocks"]["borrow"] = {**{k: rec[k] for k in ("chainId", "block", "morpho", "loanToken")}, "minOffer": str(MIN_OFFER),
                                              "markets": offered}
        with open(APP, "w") as fh:
            json.dump(app, fh, indent=2)
            fh.write("\n")
        print(f"copied into {os.path.relpath(APP)} (mandate.stocks.borrow): {len(offered)} markets with at least {MIN_OFFER // 10**6} USDG "
              f"to borrow ({' '.join(m['symbol'] for m in offered)})")


if __name__ == "__main__":
    main()
