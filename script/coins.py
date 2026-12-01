#!/usr/bin/env python3
"""The major coins Mandate's price source can list on Ethereum (1), Base (8453) and Unichain (130), found with no list typed by hand.

Run:  python3 script/coins.py [--chain <id>]           writes deployments/<id>.coins.json for 1, 8453, 130 (or the one named)
      python3 script/coins.py --check [--chain <id>]   exits 1 when a file is not what the sources say now (nothing written); it
                                                       writes the sanity prices it read to .forge/coins-sanity-<id>.json, which
                                                       script/mainnet.sh "check coins" holds the source's price to

ChainlinkSource.addCoin is ADD-ONLY: a coin's feed and its age limit are fixed for ever. So a coin is listed only when every source
below agrees, and when in doubt it is LEFT OUT, with the reason written into the file ("leftOut").

THE MAJORS, the only symbols considered (the owner's "all the majors", 2026-12-01, and later that day "even eurc not just usdc. and
remember the usdg": EURC and USDG are in; the rest is the lead's list): MAJORS below.

The sources, read at run time:
  1. Chainlink's reference-data directory for the network (DIRECTORY, the file names Chainlink's docs read, as script/stocks.py's
     DIRECTORY): feeds named "<SYMBOL> / USD" (the symbol matched without case; the chain decides the exact text, step 3). Taken
     only when the directory marks the feed as an ordinary production feed. The fields used:
       feedCategory          "low" or "medium" only: "high", "custom", "new", "deprecating" and "" (unmarked) are left out
       docs.shutdownDate     must be absent (a feed being shut down is left out)
       docs.hidden           must not be true (a feed Chainlink hides from its docs is left out)
       docs.productType      must be "Price"
       svrDisplayLabel       the plain feed (no label) where one is listed, otherwise the "Shared SVR" feed ("for use by any
                             protocol"); a dedicated "Aave SVR" or "Compound SVR" feed is NEVER taken. That is MainnetKit's own
                             rule for ETH and USDC (script/MainnetKit.s.sol, the comment above `struct Net`: "the plain feed where
                             Chainlink lists one, otherwise the SHARED SVR feed ..., never a dedicated Aave or Compound SVR feed")
     Two candidates of the same kind left after that: the coin is left out (ambiguous).
  2. Uniswap's default token list (TOKEN_LIST): the token of that symbol on that chain id, exactly one entry, symbol matched exactly.
  3. The chain, which decides:
       the feed's description() reads exactly "<symbol()> / USD" for the token's own symbol(), with ONE named exception: WETH is
         listed with the "ETH / USD" feed (WETH unwraps one for one; script/stocks.py lists Robinhood Chain's WETH the same way:
         ETH_FEED_NAME = "ETH / USD", `coins.append({"symbol": "WETH", ..., "feed": eth["feed"], ...})`). A wrapped or staked coin
         is NEVER listed on its underlying's feed: WBTC only with "WBTC / USD", cbBTC only with "cbBTC / USD", wstETH only with
         "wstETH / USD", cbETH only with "cbETH / USD"; where that feed does not exist the coin is left out
       the feed's decimals (at most 18), a positive answer from a round that is not 0, stamped no later than the block and no older
         than the coin's age limit; the token's symbol() exactly the list's, its decimals() the list's
       the source does not list the coin yet: feeds(coin).activeAt is 0 (else left out: "listed already")
       a SANITY PRICE: the coin's price in USDC from the deepest HOOKLESS Uniswap pool of the coin and the source's USDC on the
         network, v3 (the four fee tiers, from the v3 factory) or v4 (the four standard fee/spacing keys with no hook, read from
         StateView; for WETH also the native ETH / USDC keys, ETH and WETH being one for one), deepest = most in-range liquidity
         read on chain at the block. It must be within 2% (MAX_DIFF_BPS) of the feed's price of the coin in USDC (the coin's USD
         answer over the USDC / USD answer of the feed the source already holds for USDC: the source prices the pair that way).
         No pool, or a difference over 2%: left out, with the numbers.
     The Uniswap contracts (v3 factory, v4 PoolManager and StateView) come from Uniswap's own @uniswap/sdk-core (UNISWAP_SDK, a
     pinned version) and are checked on chain: the hook's poolManager() is the sdk's PoolManager, StateView's poolManager() too,
     and every v3 pool's factory(), token0(), token1() and fee() are what was asked.
  4. Each coin's AGE LIMIT is the rule script/MainnetKit.s.sol uses for ETH and USDC, from the heartbeat the directory states for
     that feed on that network:
         /// A feed's age limit from its stated heartbeat: the heartbeat plus a tenth.
         function _beat(uint32 heartbeat) internal pure returns (uint32) { return heartbeat + heartbeat / 10; }
The USDC the pools are priced against is the token the source already lists (the kit's coin1): Uniswap's list's USDC on that chain,
which must have feeds(USDC).activeAt != 0 on the source.
Nothing here signs or sends. script/MainnetCoins.s.sol builds the Safe's one batch from the file; script/mainnet.sh sends it.
"""
import json, os, re, subprocess, sys, time, urllib.error, urllib.request
from fractions import Fraction

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.join(HERE, "..")
MAJORS = ["WETH", "WBTC", "cbBTC", "USDT", "DAI", "USDS", "LINK", "UNI", "AAVE", "wstETH", "cbETH", "EURC", "USDG"]
TOKEN_LIST = "https://tokens.uniswap.org"
UNISWAP_SDK = "https://cdn.jsdelivr.net/npm/@uniswap/sdk-core@7.10.0/dist/sdk-core.cjs.development.js"
NETS = {
    1: {"name": "ethereum", "rpc": "https://ethereum-rpc.publicnode.com", "sdk": "MAINNET_ADDRESSES",
        "directory": "https://reference-data-directory.vercel.app/feeds-mainnet.json"},
    8453: {"name": "base", "rpc": "https://mainnet.base.org", "sdk": "BASE_ADDRESSES",
           "directory": "https://reference-data-directory.vercel.app/feeds-ethereum-mainnet-base-1.json"},
    130: {"name": "unichain", "rpc": "https://mainnet.unichain.org", "sdk": "UNICHAIN_ADDRESSES",
          "directory": "https://reference-data-directory.vercel.app/feeds-ethereum-mainnet-unichain-1.json"},
}
CATEGORIES = ("low", "medium")
MAX_DIFF_BPS = 200  # 2%
V3_FEES = [100, 500, 3000, 10000]
V4_KEYS = [(100, 1), (500, 10), (3000, 60), (10000, 200)]
ZERO = "0x" + "0" * 40
BATCH = 10
SIGS = ["description()", "decimals()", "latestRoundData()", "symbol()", "name()", "feeds(address)", "owner()", "wait()",
        "poolManager()", "getPool(address,address,uint24)", "liquidity()", "slot0()", "factory()", "token0()", "token1()", "fee()",
        "getSlot0(bytes32)", "getLiquidity(bytes32)"]


def cast(*args):
    return subprocess.run(["cast", *args], capture_output=True, text=True, check=True).stdout.strip()


SEL = {s: cast("sig", s) for s in SIGS}


def get(url):
    req = urllib.request.Request(url, headers={"User-Agent": "mandate-coins/1"})
    with urllib.request.urlopen(req, timeout=60) as r:
        return r.read()


class Node:
    def __init__(self, url):
        self.url = url

    def _post(self, body):
        req = urllib.request.Request(self.url, json.dumps(body).encode(),
                                     {"Content-Type": "application/json", "User-Agent": "mandate-coins/1"})
        for wait in (1, 2, 4, 8, 16, 0):
            try:
                with urllib.request.urlopen(req, timeout=60) as r:
                    return json.load(r)
            except urllib.error.HTTPError as e:
                if e.code != 429 or not wait:
                    raise
                time.sleep(wait)

    def many(self, calls):
        """[(method, params)] -> results in order. Every read here answers (a call to an empty address answers "0x"; none of
        the calls made can revert), so an error answer is the node failing: it is asked again, one by one, and a read that
        still fails stops the run (a failed read is never taken as an answer; 2026-12-01: Base's public node dropped one)."""
        out = []
        for i in range(0, len(calls), BATCH):
            part = calls[i:i + BATCH]
            body = [{"jsonrpc": "2.0", "id": j, "method": m, "params": p} for j, (m, p) in enumerate(part)]
            got = self._post(body)
            if not isinstance(got, list):
                got = [dict(self._post(q), id=q["id"]) for q in body]
            ans = {a["id"]: a.get("result") for a in got}
            for j in range(len(part)):
                for wait in (1, 2, 4, 8):
                    if ans.get(j) is not None:
                        break
                    time.sleep(wait)
                    ans[j] = (self._post(body[j]) or {}).get("result")
                if ans.get(j) is None:
                    sys.exit(f"a read failed four times ({part[j][0]} {json.dumps(part[j][1])[:160]}): nothing written; run again")
            out += [ans[j] for j in range(len(part))]
            time.sleep(0.15)
        return out


def word(a):
    return a.lower().replace("0x", "").rjust(64, "0")


def call(to, sig, *words, block):
    return ("eth_call", [{"to": to, "data": SEL[sig] + "".join(word(w) if isinstance(w, str) else hex(w)[2:].rjust(64, "0") for w in words)}, block])


def words_of(ret):
    if not ret or ret == "0x":
        return None
    r = ret[2:]
    return [r[i:i + 64] for i in range(0, len(r), 64)]


def uint(ret, i=0):
    w = words_of(ret)
    return None if not w or len(w) <= i else int(w[i], 16)


def sint(ret, i=0):
    v = uint(ret, i)
    return None if v is None else (v - (1 << 256) if v >> 255 else v)


def addr(ret, i=0):
    w = words_of(ret)
    return None if not w or len(w) <= i else "0x" + w[i][24:]


def text(ret):
    w = words_of(ret)
    if not w:
        return None
    if len(w) >= 2 and int(w[0], 16) == 32:
        n = int(w[1], 16)
        return bytes.fromhex("".join(w[2:])[:2 * n]).decode(errors="replace")
    return bytes.fromhex(w[0]).rstrip(b"\0").decode(errors="replace")  # a bytes32 symbol


def checksum(a):
    return cast("to-check-sum-address", a)


def pool_id(c0, c1, fee, spacing):
    enc = word(c0) + word(c1) + hex(fee)[2:].rjust(64, "0") + hex(spacing)[2:].rjust(64, "0") + "0" * 64
    return cast("keccak", "0x" + enc)


def sdk_addresses(js, block_name):
    """The named address block of @uniswap/sdk-core (MAINNET_ADDRESSES extends DEFAULT_ADDRESSES there)."""
    m = re.search(r"var " + block_name + r" = (.*?)\n\}\)?;", js, re.S)
    if not m:
        sys.exit(f"no {block_name} in {UNISWAP_SDK}")
    body = m.group(1)
    out = {}
    if "DEFAULT_ADDRESSES" in body.split("{", 2)[0] + body[:80]:
        out.update(sdk_addresses(js, "DEFAULT_ADDRESSES"))
    out.update({k: v for k, v in re.findall(r"(\w+): '(0x[0-9a-fA-F]{40})'", body)})
    return out


def pick_feed(directory, want):
    """The one feed for `want` ("X / USD") by the directory's own fields; (feed record, None) or (None, why)."""
    named = [f for f in directory if f.get("name", "").strip().lower() == want.lower() and f.get("proxyAddress")]
    if not named:
        return None, f"Chainlink's directory lists no \"{want}\" feed on this network"
    ok, why = [], []
    for f in named:
        d = f.get("docs") or {}
        label = (f.get("svrDisplayLabel") or "").strip()
        tag = f"{f['name']} {f['proxyAddress']} ({f.get('path')})"
        if f.get("feedCategory") not in CATEGORIES:
            why.append(f"{tag}: feedCategory {f.get('feedCategory')!r}")
        elif d.get("shutdownDate"):
            why.append(f"{tag}: docs.shutdownDate {d['shutdownDate']}")
        elif d.get("hidden"):
            why.append(f"{tag}: docs.hidden")
        elif d.get("productType") != "Price":
            why.append(f"{tag}: docs.productType {d.get('productType')!r}")
        elif label and label != "Shared SVR":
            why.append(f"{tag}: a dedicated {label} feed (never taken)")
        else:
            ok.append((label, f))
    plain = [f for label, f in ok if not label]
    shared = [f for label, f in ok if label == "Shared SVR"]
    pick = plain or shared
    if len(pick) == 1:
        return pick[0], None
    if len(pick) > 1:
        return None, f"{len(pick)} {'plain' if plain else 'Shared SVR'} \"{want}\" feeds qualify: " + ", ".join(p["proxyAddress"] for p in pick)
    return None, "no \"" + want + "\" feed qualifies: " + "; ".join(why)


def pool_price(sqrt, coin_is_0, coin_dec, usdc_dec):
    """USDC per whole coin from a pool's sqrtPriceX96 (raw currency1 per raw currency0)."""
    raw = Fraction(sqrt * sqrt, 1 << 192)
    if raw == 0:
        return None
    per_raw = raw if coin_is_0 else 1 / raw  # raw USDC per raw coin
    return per_raw * Fraction(10 ** coin_dec, 10 ** usdc_dec)


def e18(x):
    return int(x * 10 ** 18)


def fmt(x, places=6):
    return f"{float(x):.{places}f}"


def build(cid, js, tokens):
    net = NETS[cid]
    node = Node(os.environ.get(f"RPC_{cid}", net["rpc"]))
    rec = json.load(open(os.path.join(ROOT, "deployments", f"{cid}.mandate.json")))
    source, safe, hook = rec["source"], rec["safe"], rec["hook"]
    uni = sdk_addresses(js, net["sdk"])
    factory, manager, stateview = uni["v3CoreFactoryAddress"], uni["v4PoolManagerAddress"], uni["v4StateView"]
    directory = json.loads(get(net["directory"]))
    block = node.many([("eth_blockNumber", [])])[0]
    head = node.many([("eth_getBlockByNumber", [block, False])])[0]
    now = int(head["timestamp"], 16)
    if int(node.many([("eth_chainId", [])])[0], 16) != cid:
        sys.exit(f"the node for {net['name']} is not chain {cid}")

    def listed(sym):
        hits = [t for t in tokens if t["chainId"] == cid and t["symbol"] == sym]
        return hits

    usdc_hits = listed("USDC")
    if len(usdc_hits) != 1:
        sys.exit(f"{net['name']}: Uniswap's list has {len(usdc_hits)} USDC entries")
    usdc = usdc_hits[0]["address"].lower()
    r = node.many([call(source, "owner()", block=block), call(source, "wait()", block=block),
                   call(source, "feeds(address)", usdc, block=block), call(hook, "poolManager()", block=block),
                   call(stateview, "poolManager()", block=block), call(factory, "owner()", block=block)])
    if (addr(r[0]) or "").lower() != safe.lower():
        sys.exit(f"{net['name']}: the source's owner is {addr(r[0])}, the record's Safe is {safe}")
    wait = uint(r[1])
    usdc_row = words_of(r[2])
    if not usdc_row or int(usdc_row[3], 16) == 0:
        sys.exit(f"{net['name']}: the source does not list Uniswap's USDC {usdc}")
    usdc_feed, usdc_feed_dec, usdc_dec = "0x" + usdc_row[0][24:], int(usdc_row[1], 16), int(usdc_row[2], 16)
    if (addr(r[3]) or "").lower() != manager.lower() or (addr(r[4]) or "").lower() != manager.lower():
        sys.exit(f"{net['name']}: the hook's PoolManager {addr(r[3])}, StateView's {addr(r[4])}, the sdk's {manager}")
    if r[5] is None:
        sys.exit(f"{net['name']}: the sdk's v3 factory {factory} does not answer owner()")
    ur = node.many([call(usdc_feed, "latestRoundData()", block=block)])[0]
    usdc_usd = Fraction(sint(ur, 1), 10 ** usdc_feed_dec)

    rows, left = [], []
    for sym in MAJORS:
        hits = listed(sym)
        if len(hits) != 1:
            left.append({"symbol": sym, "why": f"Uniswap's default token list has {len(hits)} \"{sym}\" entries for chain {cid}"})
            continue
        tok = hits[0]["address"].lower()
        want = "ETH / USD" if sym == "WETH" else f"{sym} / USD"
        f, why = pick_feed(directory, want)
        if not f:
            left.append({"symbol": sym, "token": tok, "why": why})
            continue
        feed, hb = f["proxyAddress"].lower(), int(f["heartbeat"])
        limit = hb + hb // 10
        res = node.many([call(feed, "description()", block=block), call(feed, "decimals()", block=block),
                         call(feed, "latestRoundData()", block=block), call(tok, "symbol()", block=block),
                         call(tok, "decimals()", block=block), call(tok, "name()", block=block),
                         call(source, "feeds(address)", tok, block=block)])
        desc, fdec, rd, tsym, tdec, tname, have = res
        desc, fdec, tsym, tdec, tname = text(desc), uint(fdec), text(tsym), uint(tdec), text(tname)
        base = {"symbol": sym, "token": tok, "feed": feed, "feedName": f["name"], "feedPath": f.get("path"),
                "feedCategory": f.get("feedCategory"), "svr": f.get("svrDisplayLabel") or None, "description": desc}
        why = []
        exact = "ETH / USD" if sym == "WETH" else f"{tsym} / USD"
        if desc != exact:
            why.append(f"the feed's description() is {desc!r}, not {exact!r}")
        if tsym != sym:
            why.append(f"the token's symbol() is {tsym!r}")
        if tdec is None or tdec != hits[0]["decimals"]:
            why.append(f"the token's decimals() is {tdec}, the list says {hits[0]['decimals']}")
        if fdec is None or fdec > 18:
            why.append(f"the feed's decimals() is {fdec}")
        round_, answer, updated = uint(rd, 0), sint(rd, 1), uint(rd, 3)
        if not round_ or answer is None or answer <= 0 or not updated or updated > now or now - updated > limit:
            why.append(f"the feed's answer is not fresh and positive (round {round_}, answer {answer}, {None if not updated else now - updated} s old, limit {limit} s)")
        hw = words_of(have)
        if hw is None:
            why.append("the source's feeds() did not answer")
        elif int(hw[3], 16) != 0:
            why.append(f"listed already (feeds().activeAt {int(hw[3], 16)})")
        if why:
            left.append({**base, "why": "; ".join(why)})
            continue
        feed_price = Fraction(answer, 10 ** fdec) / usdc_usd  # USDC per coin, as the source prices the pair

        # the deepest hookless pool of the coin and USDC, v3 and v4
        cands = []
        q = [call(factory, "getPool(address,address,uint24)", tok, usdc, fee, block=block) for fee in V3_FEES]
        for fee, got in zip(V3_FEES, node.many(q)):
            p = addr(got)
            if p and int(p, 16):
                cands.append({"kind": "v3", "pool": p, "fee": fee, "c0": min(tok, usdc), "coin": tok})
        v4coins = [tok] + ([ZERO] if sym == "WETH" else [])
        for c in v4coins:
            c0, c1 = sorted([c, usdc])
            for fee, sp in V4_KEYS:
                cands.append({"kind": "v4", "id": pool_id(c0, c1, fee, sp), "fee": fee, "tickSpacing": sp, "c0": c0, "coin": c})
        q = []
        for c in cands:
            if c["kind"] == "v3":
                q += [call(c["pool"], "liquidity()", block=block), call(c["pool"], "slot0()", block=block),
                      call(c["pool"], "factory()", block=block), call(c["pool"], "token0()", block=block),
                      call(c["pool"], "token1()", block=block), call(c["pool"], "fee()", block=block)]
            else:
                q += [call(stateview, "getLiquidity(bytes32)", c["id"], block=block),
                      call(stateview, "getSlot0(bytes32)", c["id"], block=block)] + [("eth_blockNumber", [])] * 4
        got = node.many(q)
        best = None
        for i, c in enumerate(cands):
            L, s0, fac, t0, t1, fee = got[6 * i:6 * i + 6]
            if L is None or s0 is None:
                continue
            if c["kind"] == "v3":
                if (addr(fac) or "").lower() != factory.lower() or addr(t0) != min(tok, usdc) or addr(t1) != max(tok, usdc) or uint(fee) != c["fee"]:
                    continue
            liq, sqrt = uint(L), uint(s0)
            if not liq or not sqrt:
                continue
            if best is None or liq > best["liquidity"]:
                best = {**c, "liquidity": liq, "sqrtPriceX96": sqrt}
        if not best:
            left.append({**base, "why": "no hookless Uniswap v3 or v4 pool of it with USDC holds liquidity in range"})
            continue
        pp = pool_price(best["sqrtPriceX96"], best["coin"] == best["c0"], 18 if best["coin"] == ZERO else tdec, usdc_dec)
        diff = abs(pp - feed_price) / feed_price
        where = (f"v3 {best['pool']} fee {best['fee']}" if best["kind"] == "v3"
                 else f"v4 {best['id']} fee {best['fee']} spacing {best['tickSpacing']}" + (" (native ETH)" if best["coin"] == ZERO else ""))
        sanity = {"pool": where, "liquidity": best["liquidity"], "poolPrice": fmt(pp), "feedPrice": fmt(feed_price),
                  "diffBps": fmt(diff * 10000, 2), "poolPriceE18": e18(pp), "feedPriceE18": e18(feed_price)}
        if diff * 10000 > MAX_DIFF_BPS:
            left.append({**base, "sanity": sanity,
                         "why": f"the pool price {fmt(pp)} USDC is {fmt(diff * 100, 3)}% from the feed's {fmt(feed_price)} (over 2%) in the deepest hookless pool, {where}"})
            continue
        rows.append({**base, "tokenName": tname, "token": checksum(tok), "feed": checksum(feed), "feedDecimals": fdec, "tokenDecimals": tdec,
                     "heartbeat": hb, "ageLimit": limit, "answer": answer, "updatedAt": updated, "sanity": sanity})

    return {
        "chainId": cid, "chain": net["name"], "block": int(block, 16), "timestamp": now,
        "sources": {"directory": net["directory"], "tokenList": TOKEN_LIST, "uniswapAddresses": UNISWAP_SDK + " " + net["sdk"],
                    "chain": f"{net['name']} at block {int(block, 16)}"},
        "rules": {"majors": MAJORS, "feedCategory": list(CATEGORIES), "svr": "plain, else Shared SVR; never Aave SVR or Compound SVR",
                  "ageLimit": "heartbeat + heartbeat / 10 (MainnetKit._beat)", "maxDiffBps": MAX_DIFF_BPS},
        "source": checksum(source), "safe": checksum(safe), "wait": wait, "usdc": checksum(usdc), "usdcFeed": checksum(usdc_feed),
        "uniswap": {"v3Factory": checksum(factory), "v4PoolManager": checksum(manager), "v4StateView": checksum(stateview)},
        "coins": rows, "leftOut": left,
        # what script/MainnetCoins.s.sol lists, flat (forge reads arrays), in MAJORS order
        "list": {"count": len(rows), "symbol": [r["symbol"] for r in rows], "token": [r["token"] for r in rows], "feed": [r["feed"] for r in rows],
                 "ageLimit": [r["ageLimit"] for r in rows], "feedDecimals": [r["feedDecimals"] for r in rows],
                 "tokenDecimals": [r["tokenDecimals"] for r in rows], "description": [r["description"] for r in rows],
                 "poolPriceE18": [r["sanity"]["poolPriceE18"] for r in rows]},
    }


def path_of(cid):
    return os.path.join(ROOT, "deployments", f"{cid}.coins.json")


def main():
    chains = list(NETS)
    if "--chain" in sys.argv:
        chains = [int(sys.argv[sys.argv.index("--chain") + 1])]
        if chains[0] not in NETS:
            sys.exit(f"--chain is one of {list(NETS)}")
    js = get(UNISWAP_SDK).decode()
    tokens = json.loads(get(TOKEN_LIST))["tokens"]
    bad = 0
    for cid in chains:
        now = build(cid, js, tokens)
        if "--check" in sys.argv:
            old = json.load(open(path_of(cid)))
            # prices move every block: compare what the batch lists (and which coins are left out), not the numbers
            pick = lambda d: ({k: v for k, v in d["list"].items() if k != "poolPriceE18"}, sorted(x["symbol"] for x in d["leftOut"]),
                              d["source"], d["safe"], d["usdc"])
            same = pick(old) == pick(now)
            os.makedirs(os.path.join(ROOT, ".forge"), exist_ok=True)
            with open(os.path.join(ROOT, ".forge", f"coins-sanity-{cid}.json"), "w") as fh:
                json.dump({"block": now["block"], "symbol": now["list"]["symbol"], "poolPriceE18": now["list"]["poolPriceE18"],
                           "rows": [{"symbol": r["symbol"], **r["sanity"]} for r in now["coins"]]}, fh, indent=2)
            print(f"coins --check {now['chain']} ({cid}) at block {now['block']}:",
                  "ok" if same else "the sources changed; run python3 script/coins.py --chain " + str(cid))
            for r in now["coins"]:
                print(f"  sanity {r['symbol']:6} pool {r['sanity']['poolPrice']:>18} feed {r['sanity']['feedPrice']:>18} diff {r['sanity']['diffBps']:>6} bps")
            bad |= not same
            continue
        with open(path_of(cid), "w") as fh:
            json.dump(now, fh, indent=2)
            fh.write("\n")
        print(f"== {now['chain']} ({cid}) block {now['block']}: {len(now['coins'])} to list, {len(now['leftOut'])} left out; "
              f"written {os.path.relpath(path_of(cid))}")
        for r in now["coins"]:
            print(f"  LIST {r['symbol']:6} {r['token']}  feed {r['feed']} {r['description']!r} heartbeat {r['heartbeat']} "
                  f"limit {r['ageLimit']}  pool {r['sanity']['poolPrice']} feed {r['sanity']['feedPrice']} diff {r['sanity']['diffBps']} bps")
        for x in now["leftOut"]:
            print(f"  OUT  {x['symbol']:6} {x['why']}")
    sys.exit(1 if bad else 0)


if __name__ == "__main__":
    main()
