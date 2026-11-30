#!/usr/bin/env python3
"""Every Robinhood stock token that can have a Mandate pool, found with no list typed by hand.

Run:  python3 script/stocks.py            writes deployments/4663.stocks.json and prints one line per stock
      python3 script/stocks.py --check    exits 1 when the file is not what the sources say now (nothing written)

A stock can have a Mandate pool only when Chainlink prices it (the hook prices from Chainlink only). So the sources are:
  1. Chainlink's reference-data directory for Robinhood Chain: every "Robinhood X / USD" feed (the plain feed, not the 24/7 one,
     as the kit's NVDA and TSLA).
  2. The issuer's asset list: the token address of symbol X on chain 4663, active.
  3. The chain itself, which decides: the feed's description and decimals, the token's symbol and decimals, the token's beacon
     slot naming the issuer's beacon (a look-alike with the same symbol is refused), whether StockGate lists it already, and
     the deepest HOOKLESS pool of it against USDG at the four standard fee tiers (StateView.getLiquidity), which becomes its route.
Then the batch the Safe sends ("batch"): every coin the gate does not list yet (each stock above, and WETH with Chainlink's
ETH / USD feed), and for every coin a route each way to USDG the gate does not have yet: the deepest live hookless pool
against USDG, else two hookless hops through one middle coin (pools from deployments/4663.pools.json, written by
script/pools.py; depth from StateView). A coin with no route is still listed: its Mandate pool can open with both coins.
Nothing here signs or sends.
"""
import json, os, sys, time, urllib.error, urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, "..", "deployments", "4663.stocks.json")
RPC = os.environ.get("RPC_URL", "https://rpc.mainnet.chain.robinhood.com")
DIRECTORY = "https://reference-data-directory.vercel.app/feeds-robinhood-mainnet.json"
ISSUER = "https://api.robinhood.com/rhj/assets/"
RECORD = os.path.join(HERE, "..", "deployments", "4663.mandate.json")
POOLS = os.path.join(HERE, "..", "deployments", "4663.pools.json")
# Pools a fork swap refused (test/fork/RobinhoodStocks.fork.t.sol, a $20 swap through every route; script/stocks-prove.sh
# writes it): deep by in-range liquidity yet unable to take the swap whole, or priced off the feed. Never pinned.
REFUSED = os.path.join(HERE, "..", "deployments", "4663.refused.json")
WETH = "0x0bd7d308f8e1639fab988df18a8011f41eacad73"  # Robinhood's contracts page: the canonical WETH
ETH_FEED_NAME = "ETH / USD"
STOCK_PRINT = 12 * 3600  # the kit's stock print limit (script/RobinhoodChain.s.sol, PRINT)

USDG = "0x5fc5360d0400a0fd4f2af552add042d716f1d168"
STATE_VIEW = "0xf3334192d15450cdd385c8b70e03f9a6bd9e673b"
STOCK_BEACON = "0xe10b6f6b275de231345c20d14ab812db62151b00"
BEACON_SLOT = "0xa3f0ad74e5423aebfd80d3ef4346578335a9a72aeaee59ff6cb3582b35133d50"
TIERS = [(100, 1), (500, 10), (3000, 60), (10000, 200)]
SEL = {"description": "0x7284e416", "decimals": "0x313ce567", "symbol": "0x95d89b41", "coins": "0x7d0f7a88",
       "getLiquidity": "0xfa6793d5", "routeOf": "0xb4b01a55"}
BATCH = 10  # the public node refuses a batch of 100 (2026-11-18) and answers 429 to repeated batches of 40 (2026-11-29)


def get(url):
    req = urllib.request.Request(url, headers={"User-Agent": "mandate-stocks/1"})
    with urllib.request.urlopen(req, timeout=60) as r:
        return json.load(r)


def _post(body):
    """One POST; the public node answers 429 at random under load (2026-11-29), so wait and ask again before giving up."""
    req = urllib.request.Request(RPC, json.dumps(body).encode(), {"Content-Type": "application/json", "User-Agent": "mandate-stocks/1"})
    for wait in (1, 2, 4, 8, 16, 0):
        try:
            with urllib.request.urlopen(req, timeout=60) as r:
                return json.load(r)
        except urllib.error.HTTPError as e:
            if e.code != 429 or not wait:
                raise
            time.sleep(wait)


def rpc(calls):
    """calls: [(method, params)] -> results, in batches; an error answer is None. A batch the node refuses is sent call by call."""
    out = []
    for i in range(0, len(calls), BATCH):
        part = calls[i:i + BATCH]
        body = [{"jsonrpc": "2.0", "id": j, "method": m, "params": p} for j, (m, p) in enumerate(part)]
        try:
            got = _post(body)
            if not isinstance(got, list):
                raise urllib.error.HTTPError(RPC, 429, "batch refused", None, None)
            ans = {a["id"]: a.get("result") for a in got}
            out += [ans.get(j) for j in range(len(part))]
        except urllib.error.HTTPError as e:
            if e.code != 429:
                raise
            out += [_post(q).get("result") for q in body]
        time.sleep(0.2)
    return out


def call(to, data, block):
    return ("eth_call", [{"to": to, "data": data}, block])


def word(a):
    return a.lower().replace("0x", "").rjust(64, "0")


def text(ret):
    if not ret or len(ret) < 130:
        return None
    n = int(ret[66:130], 16)
    return bytes.fromhex(ret[130:130 + 2 * n]).decode(errors="replace")


def pool_id(c0, c1, fee, spacing):
    """PoolKey.toId(): keccak256(abi.encode(currency0, currency1, fee, tickSpacing, hooks)), hooks = 0."""
    enc = word(c0) + word(c1) + hex(fee)[2:].rjust(64, "0") + hex(spacing)[2:].rjust(64, "0") + "0" * 64
    import subprocess
    return subprocess.run(["cast", "keccak", "0x" + enc], capture_output=True, text=True, check=True).stdout.strip()


def build():
    feeds, plain = {}, {}
    directory = get(DIRECTORY)
    for f in directory:
        name = f.get("name", "")
        if "24/7" in name or not f.get("proxyAddress") or f.get("docs", {}).get("productType") == "ExRate":
            continue
        if name.startswith("Robinhood "):
            sym = name[len("Robinhood "):].replace("-USD", " / USD").split(" / ")[0].strip()
            feeds[sym] = {"feed": f["proxyAddress"].lower(), "label": name, "heartbeat": f.get("heartbeat")}
        elif name.endswith(" / USD"):
            plain[name[:-len(" / USD")]] = {"feed": f["proxyAddress"].lower(), "label": name, "heartbeat": f.get("heartbeat")}
    issuer = {}
    for a in get(ISSUER).get("assets", []):
        for d in a.get("deployments", []):
            if d.get("chainId") == 4663 and a.get("status") == "ASSET_STATUS_ACTIVE":
                issuer[a["tokenSymbol"]] = d["contractAddress"].lower()
    for sym, f in plain.items():  # a stock Chainlink prices under its plain ticker (GLD), when no Robinhood-named feed exists
        if sym in issuer and sym not in feeds:
            feeds[sym] = f
    eth = plain[ETH_FEED_NAME.split(" / ")[0]]
    gate = json.load(open(RECORD))["gate"].lower()
    block = rpc([("eth_blockNumber", [])])[0]
    syms = sorted(s for s in feeds if s in issuer)
    missing = sorted(s for s in feeds if s not in issuer)

    calls = []
    for s in syms:
        t, f = issuer[s], feeds[s]["feed"]
        calls += [call(f, SEL["description"], block), call(f, SEL["decimals"], block), call(t, SEL["symbol"], block),
                  call(t, SEL["decimals"], block), ("eth_getStorageAt", [t, BEACON_SLOT, block]),
                  call(gate, SEL["coins"] + word(t), block)]
    res = rpc(calls)
    keys = {}
    pcalls = []
    for s in syms:
        t = issuer[s]
        c0, c1 = sorted([t, USDG])
        for fee, sp in TIERS:
            pid = pool_id(c0, c1, fee, sp)
            keys.setdefault(s, []).append((fee, sp, pid, c0, c1))
            pcalls.append(call(STATE_VIEW, SEL["getLiquidity"] + pid[2:], block))
    liq = rpc(pcalls)
    if any(l is None for l in liq):
        sys.exit(f"{sum(1 for l in liq if l is None)} of {len(liq)} pool depth reads failed at block {int(block, 16)}: nothing written; run again")

    stocks, refused = [], []
    for i, s in enumerate(syms):
        desc, fdec, tsym, tdec, slot, coin = res[6 * i:6 * i + 6]
        t, f = issuer[s], feeds[s]["feed"]
        why = []
        if not desc or s not in (text(desc) or ""):
            why.append(f"the feed's description is {text(desc)!r}")
        if text(tsym) != s:
            why.append(f"the token's symbol is {text(tsym)!r}")
        if not slot or "0x" + slot[-40:] != STOCK_BEACON:
            why.append("the token's beacon is not the issuer's")
        if why:
            refused.append({"symbol": s, "token": t, "feed": f, "why": why})
            continue
        best = None
        for j, (fee, sp, pid, c0, c1) in enumerate(keys[s]):
            L = int(liq[4 * i + j] or "0x0", 16)
            if L > 0 and (best is None or L > best["liquidity"]):
                best = {"currency0": c0, "currency1": c1, "fee": fee, "tickSpacing": sp, "poolId": pid, "liquidity": L}
        listed = coin is not None and int(coin[2:66] or "0", 16) != 0
        stocks.append({"symbol": s, "token": t, "feed": f, "feedLabel": feeds[s]["label"],
                       "feedDecimals": int(fdec, 16), "tokenDecimals": int(tdec, 16), "listed": listed, "route": best})
    todo = [s for s in stocks if s["route"] and not s["listed"]]
    batch = plan_batch(stocks, gate, block, eth)
    return {"chainId": 4663, "block": int(block, 16), "gate": gate, "sources": [DIRECTORY, ISSUER, POOLS, "the chain at block"],
            "stocks": stocks, "refused": refused, "feedWithoutToken": missing, "batch": batch,
            # what script/RobinhoodStocks.s.sol lists, flat (forge reads arrays, not objects with nulls): each stock with a
            # hookless USDG route that StockGate does not list yet, in symbol order
            "toList": {"symbol": [s["symbol"] for s in todo], "token": [s["token"] for s in todo],
                       "feed": [s["feed"] for s in todo], "fee": [s["route"]["fee"] for s in todo],
                       "tickSpacing": [s["route"]["tickSpacing"] for s in todo],
                       "poolId": [s["route"]["poolId"] for s in todo]}}


def _hops(ret):
    """The hops of a routeOf answer (uint64 activeAt, PoolKey[] hops) as pool records, or [] when no route is pinned."""
    w = [ret[2 + 64 * i: 2 + 64 * (i + 1)] for i in range((len(ret) - 2) // 64)]
    if not w or int(w[0], 16) == 0:
        return []
    at = int(w[1], 16) // 32
    out = []
    for i in range(int(w[at], 16)):
        c0, c1, fee, sp, hooks = w[at + 1 + 5 * i: at + 6 + 5 * i]
        sp = int(sp, 16)
        sp = sp - (1 << 256) if sp >> 255 else sp
        if int(hooks, 16):
            return []  # a route through a Mandate pool: the batch pins hookless hops only, so it is planned afresh
        c0, c1, fee = "0x" + c0[24:], "0x" + c1[24:], int(fee, 16)
        out.append({"c0": c0, "c1": c1, "fee": fee, "spacing": sp, "id": pool_id(c0, c1, fee, sp)})
    return out


def plan_batch(stocks, gate, block, eth):
    """The Safe's one batch: coins first (a route needs both ends listed), then routes, each way."""
    coins = [{"symbol": s["symbol"], "token": s["token"], "feed": s["feed"], "maxPrint": STOCK_PRINT}
             for s in stocks if not s["listed"]]
    wl = rpc([call(gate, SEL["coins"] + word(WETH), block)])[0]
    weth_listed = wl is not None and int(wl[2:66] or "0", 16) != 0
    if not weth_listed:
        coins.append({"symbol": "WETH", "token": WETH, "feed": eth["feed"], "maxPrint": int(eth["heartbeat"]) + 3600})
    ends = [(s["symbol"], s["token"]) for s in stocks] + [("WETH", WETH)]
    pools = json.load(open(POOLS))["pools"] if os.path.exists(POOLS) else []
    hookless = [p for p in pools if int(p["hooks"], 16) == 0]
    # A route is one hop to USDG, or two through WETH (the chain's deepest middle coin; any other middle is a thin pool of
    # some token nobody prices). So only pools pairing an end with USDG or WETH, and WETH's own USDG pools, are read.
    mids = {WETH}
    tokens = {t for _, t in ends}
    cand = {p["id"]: p for p in hookless
            if ({p["c0"], p["c1"]} & {USDG, WETH}) and ({p["c0"], p["c1"]} - {USDG, WETH}) <= tokens}
    for m in mids:
        c0, c1 = sorted([m, USDG])
        for fee, sp in TIERS:
            pid = pool_id(c0, c1, fee, sp)
            cand.setdefault(pid, {"id": pid, "c0": c0, "c1": c1, "fee": fee, "spacing": sp, "hooks": "0x" + "0" * 40})
    ids = list(cand)
    # The public node keeps only recent state (2026-11-29: a block read some minutes earlier answered "historical state ... is
    # not available"), so the depths are read at a block taken now, and a read that fails stops the plan: a failed read is not
    # an empty pool.
    block = rpc([("eth_blockNumber", [])])[0]
    liq = rpc([call(STATE_VIEW, SEL["getLiquidity"] + i[2:], block) for i in ids])
    failed = sum(1 for l in liq if l is None)
    if failed:
        sys.exit(f"{failed} of {len(ids)} pool depth reads failed at block {int(block, 16)}: nothing written; run again")
    depth = {i: int(l, 16) for i, l in zip(ids, liq)}
    refused = set(json.load(open(REFUSED))) if os.path.exists(REFUSED) else set()
    base = {pool_id(*sorted([WETH, USDG]), fee, sp) for fee, sp in TIERS}  # WETH's own USDG pools: its route proves them
    live = [p for p in cand.values() if depth[p["id"]] > 0 and (p["id"] not in refused or p["id"] in base)]

    def best(a, b):
        ps = [p for p in live if {p["c0"], p["c1"]} == {a, b}]
        return max(ps, key=lambda p: depth[p["id"]]) if ps else None

    routes = []
    for sym, t in ends:
        path = None
        d = best(t, USDG)
        if d:
            path = [d]
        else:
            # two hops: prefer WETH as the middle, then the middle whose thinner pool is deepest
            opts = []
            for m in sorted(mids):
                if m == t:
                    continue
                a, b = best(t, m), best(m, USDG)
                if a and b:
                    opts.append((m == WETH, min(depth[a["id"]], depth[b["id"]]), [a, b]))
            if opts:
                path = max(opts, key=lambda o: (o[0], o[1]))[2]
        have = rpc([call(gate, SEL["routeOf"] + word(t) + word(USDG), block),
                    call(gate, SEL["routeOf"] + word(USDG) + word(t), block)])
        if any(g is None for g in have):
            sys.exit(f"a route read for {sym} failed at block {int(block, 16)}: nothing written; run again")
        # When the gate already pins one way, the other way goes back through the same pools: that route has carried swaps,
        # while the deepest pool by in-range liquidity can be one narrow position a small swap runs through (2026-11-29: USDG
        # to NVDA picked a 0.28% pool that refused a $150 swap whole, PartFilled, beside the gate's 0.3% NVDA pool).
        pinned = [_hops(g) for g in have]
        if pinned[0] or pinned[1]:
            path = pinned[0] or pinned[1][::-1]
        if not path:
            continue
        for (tin, tout, hops), got in zip([(t, USDG, path), (USDG, t, path[::-1])], have):
            if got is not None and int(got[2:66] or "0", 16) != 0:
                continue  # the gate has this route already
            routes.append({"symbol": sym, "tokenIn": tin, "tokenOut": tout,
                           "hops": [{k: h[k] for k in ("c0", "c1", "fee", "spacing", "id")} for h in hops]})
    flat = {"coinSymbol": [c["symbol"] for c in coins], "coinToken": [c["token"] for c in coins],
            "coinFeed": [c["feed"] for c in coins], "coinMaxPrint": [c["maxPrint"] for c in coins],
            "routeSymbol": [r["symbol"] for r in routes], "routeIn": [r["tokenIn"] for r in routes],
            "routeOut": [r["tokenOut"] for r in routes], "routeHops": [len(r["hops"]) for r in routes],
            "hopC0": [h["c0"] for r in routes for h in r["hops"]], "hopC1": [h["c1"] for r in routes for h in r["hops"]],
            "hopFee": [h["fee"] for r in routes for h in r["hops"]], "hopSpacing": [h["spacing"] for r in routes for h in r["hops"]],
            "hopId": [h["id"] for r in routes for h in r["hops"]]}
    return {"coins": coins, "routes": routes, "flat": flat}


def main():
    now = build()
    if "--check" in sys.argv:
        old = json.load(open(OUT))
        # liquidity moves every block: compare what the kit would list (token, feed, listed, the route's pool), not depth
        pick = lambda d: [(s["symbol"], s["token"], s["feed"], s["listed"], (s["route"] or {}).get("poolId")) for s in d["stocks"]]
        same = pick(old) == pick(now) and old["refused"] == now["refused"] and old.get("batch", {}).get("flat") == now["batch"]["flat"]
        print("stocks --check:", "ok" if same else "the sources changed; run python3 script/stocks.py")
        sys.exit(0 if same else 1)
    with open(OUT, "w") as fh:
        json.dump(now, fh, indent=2)
        fh.write("\n")
    for s in now["stocks"]:
        r = s["route"]
        print(f"{s['symbol']:6} {s['token']}  listed={str(s['listed']):5}  route="
              + (f"{r['fee']}/{r['tickSpacing']} L={r['liquidity']}" if r else "none"))
    for r in now["refused"]:
        print("REFUSED", r["symbol"], "; ".join(r["why"]))
    if now["feedWithoutToken"]:
        print("feed but no active token:", " ".join(now["feedWithoutToken"]))
    n = sum(1 for s in now["stocks"] if s["route"])
    b = now["batch"]
    for r in b["routes"]:
        print(f"route {r['symbol']:6} {'out' if r['tokenOut'] == USDG else 'in '} hops={len(r['hops'])}")
    print(f"block {now['block']}: {len(now['stocks'])} stocks checked, {n} with a hookless USDG route, "
          f"{sum(1 for s in now['stocks'] if s['listed'])} already listed; the batch lists {len(b['coins'])} coins and "
          f"{len(b['routes'])} routes; written {os.path.relpath(OUT)}")


if __name__ == "__main__":
    main()
