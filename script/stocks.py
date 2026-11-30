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
A stock with no live hookless USDG pool is kept in the file with route null: the gate cannot price a swap of it, so the kit
lists it only when a route exists. Nothing here signs or sends.
"""
import json, os, sys, urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, "..", "deployments", "4663.stocks.json")
RPC = os.environ.get("RPC_URL", "https://rpc.mainnet.chain.robinhood.com")
DIRECTORY = "https://reference-data-directory.vercel.app/feeds-robinhood-mainnet.json"
ISSUER = "https://api.robinhood.com/rhj/assets/"
RECORD = os.path.join(HERE, "..", "deployments", "4663.mandate.json")

USDG = "0x5fc5360d0400a0fd4f2af552add042d716f1d168"
STATE_VIEW = "0xf3334192d15450cdd385c8b70e03f9a6bd9e673b"
STOCK_BEACON = "0xe10b6f6b275de231345c20d14ab812db62151b00"
BEACON_SLOT = "0xa3f0ad74e5423aebfd80d3ef4346578335a9a72aeaee59ff6cb3582b35133d50"
TIERS = [(100, 1), (500, 10), (3000, 60), (10000, 200)]
SEL = {"description": "0x7284e416", "decimals": "0x313ce567", "symbol": "0x95d89b41", "coins": "0x7d0f7a88",
       "getLiquidity": "0xfa6793d5"}
BATCH = 40  # the public node refuses a batch of 100 (toolkit knowledge/robinhood, 2026-11-18)


def get(url):
    req = urllib.request.Request(url, headers={"User-Agent": "mandate-stocks/1"})
    with urllib.request.urlopen(req, timeout=60) as r:
        return json.load(r)


def rpc(calls):
    """calls: [(method, params)] -> results, in batches; an error answer is None."""
    out = []
    for i in range(0, len(calls), BATCH):
        part = calls[i:i + BATCH]
        body = json.dumps([{"jsonrpc": "2.0", "id": j, "method": m, "params": p} for j, (m, p) in enumerate(part)]).encode()
        req = urllib.request.Request(RPC, body, {"Content-Type": "application/json", "User-Agent": "mandate-stocks/1"})
        with urllib.request.urlopen(req, timeout=60) as r:
            ans = {a["id"]: a.get("result") for a in json.load(r)}
        out += [ans.get(j) for j in range(len(part))]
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
    feeds = {}
    for f in get(DIRECTORY):
        name = f.get("name", "")
        if not name.startswith("Robinhood ") or "24/7" in name or not f.get("proxyAddress"):
            continue
        sym = name[len("Robinhood "):].replace("-USD", " / USD").split(" / ")[0].strip()
        feeds[sym] = {"feed": f["proxyAddress"].lower(), "label": name, "heartbeat": f.get("heartbeat")}
    issuer = {}
    for a in get(ISSUER).get("assets", []):
        for d in a.get("deployments", []):
            if d.get("chainId") == 4663 and a.get("status") == "ASSET_STATUS_ACTIVE":
                issuer[a["tokenSymbol"]] = d["contractAddress"].lower()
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
    return {"chainId": 4663, "block": int(block, 16), "gate": gate, "sources": [DIRECTORY, ISSUER, "the chain at block"],
            "stocks": stocks, "refused": refused, "feedWithoutToken": missing,
            # what script/RobinhoodStocks.s.sol lists, flat (forge reads arrays, not objects with nulls): each stock with a
            # hookless USDG route that StockGate does not list yet, in symbol order
            "toList": {"symbol": [s["symbol"] for s in todo], "token": [s["token"] for s in todo],
                       "feed": [s["feed"] for s in todo], "fee": [s["route"]["fee"] for s in todo],
                       "tickSpacing": [s["route"]["tickSpacing"] for s in todo],
                       "poolId": [s["route"]["poolId"] for s in todo]}}


def main():
    now = build()
    if "--check" in sys.argv:
        old = json.load(open(OUT))
        # liquidity moves every block: compare what the kit would list (token, feed, listed, the route's pool), not depth
        pick = lambda d: [(s["symbol"], s["token"], s["feed"], s["listed"], (s["route"] or {}).get("poolId")) for s in d["stocks"]]
        same = pick(old) == pick(now) and old["refused"] == now["refused"]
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
    print(f"block {now['block']}: {len(now['stocks'])} stocks checked, {n} with a hookless USDG route, "
          f"{sum(1 for s in now['stocks'] if s['listed'])} already listed; written {os.path.relpath(OUT)}")


if __name__ == "__main__":
    main()
