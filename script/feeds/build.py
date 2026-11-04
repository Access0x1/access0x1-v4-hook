#!/usr/bin/env python3
"""Build feeds/<chainId>.json: for each Uniswap v4 chain, every token on the Uniswap token list that Chainlink prices,
with the feed to register it with in ChainlinkReferencePrice.

Sources, fetched fresh on every run:
  - Chainlink's data feeds directory, one file per chain (market-price feeds only: no exchange-rate, NAV or reserve
    feeds, nothing marked deprecating or hidden);
  - the Uniswap default token list (tokens.uniswap.org).

A token is matched to its feed by symbol, so every match is then checked on the chain itself, and only entries that
pass every check are written:
  - the feed answers description() "<BASE> / USD" (or "/ ETH") and the decimals the directory states;
  - the feed's latest answer is positive;
  - the token answers symbol() and decimals() equal to the token list's, and decimals are at most 18.
A token with a USD feed uses it; a token with only an ETH feed is priced through the chain's ETH/USD feed.
"register" holds the same tokens as three parallel arrays: what script/AddTokens.s.sol sends.

Usage: python3 -I script/feeds/build.py [chainId ...]    (no argument: every chain)
"""

import json
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
OUT = ROOT / "feeds"
DIRECTORY = "https://reference-data-directory.vercel.app/feeds-{}.json"
TOKEN_LIST = "https://tokens.uniswap.org"

# chain id -> (name, Chainlink directory slug, public RPCs tried in order). The v4 chains from Uniswap's deployments
# page; Zora and World Chain have no Chainlink directory and are left out. Every RPC is asked its chain id first and
# skipped if it is on another chain.
CHAINS = {
    1: ("Ethereum", "mainnet", ["https://ethereum-rpc.publicnode.com", "https://eth.llamarpc.com"]),
    130: ("Unichain", "ethereum-mainnet-unichain-1", ["https://unichain-rpc.publicnode.com", "https://mainnet.unichain.org"]),
    10: ("OP Mainnet", "ethereum-mainnet-optimism-1", ["https://optimism-rpc.publicnode.com", "https://mainnet.optimism.io"]),
    8453: ("Base", "ethereum-mainnet-base-1", ["https://base-rpc.publicnode.com", "https://mainnet.base.org"]),
    42161: ("Arbitrum One", "ethereum-mainnet-arbitrum-1", ["https://arbitrum-one-rpc.publicnode.com", "https://arb1.arbitrum.io/rpc"]),
    137: ("Polygon", "matic-mainnet", ["https://polygon-bor-rpc.publicnode.com", "https://polygon-rpc.com"]),
    196: ("X Layer", "ethereum-mainnet-xlayer-1", ["https://xlayerrpc.okx.com", "https://rpc.xlayer.tech"]),
    57073: ("Ink", "ethereum-mainnet-ink-1", ["https://rpc-gel.inkonchain.com", "https://rpc-qnd.inkonchain.com"]),
    1868: ("Soneium", "soneium-mainnet", ["https://rpc.soneium.org"]),
    43114: ("Avalanche C-Chain", "avalanche-mainnet", ["https://avalanche-c-chain-rpc.publicnode.com", "https://api.avax.network/ext/bc/C/rpc"]),
    56: ("BNB Chain", "bsc-mainnet", ["https://bsc-rpc.publicnode.com", "https://bsc-dataseed1.bnbchain.org"]),
    42220: ("Celo", "celo-mainnet", ["https://forno.celo.org", "https://celo-rpc.publicnode.com"]),
    143: ("Monad", "monad-mainnet", ["https://rpc.monad.xyz"]),
    4326: ("MegaETH", "megaeth-mainnet", ["https://mainnet.megaeth.com/rpc"]),
    4217: ("Tempo", "tempo-mainnet", ["https://rpc.mainnet.tempo.xyz"]),
    4663: ("Robinhood Chain", "robinhood-mainnet", ["https://robinhood-rpc.publicnode.com", "https://rpc.mainnet.chain.robinhood.com"]),
    5042: ("Arc", "arc-mainnet", ["https://rpc.mainnet.arc.io", "https://rpc.drpc.mainnet.arc.io"]),
    999: ("HyperEVM", "hyperliquid-mainnet", ["https://rpc.hyperliquid.xyz/evm"]),
}

# The testnets this repository deploys to. Uniswap's token list has no testnet tokens, so each testnet lists its
# canonical tokens here (Circle's USDC and EURC, the chain's WETH, Chainlink's LINK). They are checked on the chain
# exactly like the list's tokens: a wrong address answers the wrong symbol or decimals and is refused.
TESTNETS = {
    11155111: ("Sepolia", "ethereum-testnet-sepolia", ["https://ethereum-sepolia-rpc.publicnode.com", "https://sepolia.drpc.org"], [
        ("WETH", "0xfFf9976782d46CC05630D1f6eBAb18b2324d6B14", 18),
        ("USDC", "0x1c7D4B196Cb0C7B01d743Fbc6116a902379C7238", 6),
        ("LINK", "0x779877A7B0D9E8603169DdbD7836e478b4624789", 18),
        ("EURC", "0x08210F9170F89Ab7658F0B5E3fF39b0E03C594D4", 6),
    ]),
    84532: ("Base Sepolia", "ethereum-testnet-sepolia-base-1", ["https://sepolia.base.org", "https://base-sepolia-rpc.publicnode.com"], [
        ("WETH", "0x4200000000000000000000000000000000000006", 18),
        ("USDC", "0x036CbD53842c5426634e7929541eC2318f3dCF7e", 6),
        ("LINK", "0xE4aB69C077896252FAFBD49EFD26B5D171A32410", 18),
    ]),
    1301: ("Unichain Sepolia", "ethereum-testnet-sepolia-unichain-1", ["https://sepolia.unichain.org", "https://unichain-sepolia-rpc.publicnode.com"], [
        ("WETH", "0x4200000000000000000000000000000000000006", 18),
        ("USDC", "0x31d0220469e10c4E71834a79b1f276d740d3768F", 6),
    ]),
    421614: ("Arbitrum Sepolia", "ethereum-testnet-sepolia-arbitrum-1", ["https://sepolia-rollup.arbitrum.io/rpc", "https://arbitrum-sepolia-rpc.publicnode.com"], [
        ("WETH", "0x980B62Da83eFf3D4576C647993b0c1D7faf17c73", 18),
        ("USDC", "0x75faf114eafb1BDbe2F0316DF893fd58CE46AA4d", 6),
    ]),
}
# Where a directory lists two live feeds for one pair with the same heartbeat, the one Chainlink's docs name.
PREFER = {"ethereum-testnet-sepolia": {"ETH": "0x694AA1769357215DE4FAC081bf1f309aDC325306"}}
# Chains with no sequencer: a sequencer feed in their directory belongs to some rollup, never to them.
L1 = {1, 11155111}
for _cid, (_n, _slug, _rpcs, _) in TESTNETS.items():
    CHAINS[_cid] = (_n, _slug, _rpcs)

# Wrapped and bridged forms priced by the underlying asset's feed.
ALIAS = {
    "WETH": "ETH", "WBTC": "BTC", "CBBTC": "BTC", "WPOL": "POL", "WMATIC": "MATIC", "WAVAX": "AVAX", "WBNB": "BNB",
    "WMON": "MON", "WCELO": "CELO", "USDC.E": "USDC", "USDBC": "USDC", "USDT0": "USDT", "USD₮0": "USDT",
    "WHYPE": "HYPE", "WOKB": "OKB", "EUROC": "EURC", "USD₮": "USDT",
}


def same(a, b):
    """Names equal ignoring case and the wrapped or bridged forms above."""
    if a is None or b is None:
        return False
    a, b = a.strip().upper(), b.strip().upper()
    # ".e" is the Avalanche Bridge's form of the same asset (AAVE.e is AAVE). USDC.E keeps its own alias above.
    a, b = (x[:-2] if x.endswith(".E") and x not in ALIAS else x for x in (a, b))
    return ALIAS.get(a, a) == ALIAS.get(b, b)


def fetch(url):
    req = urllib.request.Request(url, headers={"User-Agent": "feeds-build"})
    with urllib.request.urlopen(req, timeout=60) as r:
        return json.load(r)


def post(url, body):
    for attempt in range(5):
        req = urllib.request.Request(url, data=json.dumps(body).encode(), headers={
            "Content-Type": "application/json", "User-Agent": "feeds-build"})
        try:
            with urllib.request.urlopen(req, timeout=60) as r:
                return json.load(r)
        except urllib.error.HTTPError as e:
            if e.code != 429 or attempt == 4:
                raise
            time.sleep(2 * (attempt + 1))


def pick_rpc(chain_id, urls):
    """The first RPC that answers with this chain's id."""
    for url in urls:
        try:
            if int(post(url, {"jsonrpc": "2.0", "id": 1, "method": "eth_chainId", "params": []})["result"], 16) == chain_id:
                return url
        except Exception:  # an unreachable or wrong RPC is skipped
            continue
    raise RuntimeError("no RPC answered with this chain id")


def rpc_batch(url, calls):
    """eth_call each (to, data); returns hex results, None where the call failed. Small batches, and one call at a
    time when an RPC refuses batches."""
    out = []
    for i in range(0, len(calls), 10):
        chunk = calls[i:i + 10]
        body = [{"jsonrpc": "2.0", "id": j, "method": "eth_call", "params": [{"to": to, "data": data}, "latest"]}
                for j, (to, data) in enumerate(chunk)]
        try:
            res = post(url, body)
            if not isinstance(res, list):
                raise ValueError("no batch")
            by = {x.get("id"): x.get("result") for x in res}
            got = [by.get(j) for j in range(len(chunk))]
            if all(g is None for g in got):
                raise ValueError("empty batch")
        except Exception:
            got = []
            for b in body:
                try:
                    got.append(post(url, b).get("result"))
                except Exception:
                    got.append(None)
        out += got
        time.sleep(0.2)
    return out


def as_uint(h):
    return int(h, 16) if h and h != "0x" else None


def as_string(h):
    """ABI string, or a bytes32 string (some old tokens)."""
    if not h or h == "0x":
        return None
    b = bytes.fromhex(h[2:])
    try:
        if len(b) >= 64:
            off = int.from_bytes(b[:32], "big")
            n = int.from_bytes(b[off:off + 32], "big")
            return b[off + 32:off + 32 + n].decode()
        return b.rstrip(b"\0").decode()
    except (UnicodeDecodeError, ValueError):
        return None


def as_answer(h):
    """latestRoundData()'s answer, the second word, as a signed int."""
    if not h or len(h) < 2 + 64 * 2:
        return None
    return int.from_bytes(bytes.fromhex(h[2 + 64:2 + 128]), "big", signed=True)


DECIMALS, DESCRIPTION, SYMBOL, LATEST = "0x313ce567", "0x7284e416", "0x95d89b41", "0xfeaf968c"


def feeds_of(slug):
    usd, eth, sequencer = {}, {}, None
    for f in fetch(DIRECTORY.format(slug)):
        doc = f.get("docs") or {}
        proxy = f.get("proxyAddress")
        if not proxy:
            continue
        if doc.get("productTypeCode") == "Health" and "Sequencer" in (f.get("name") or ""):
            sequencer = proxy
            continue
        if f.get("feedCategory") in ("deprecating", "hidden"):
            continue
        if doc.get("productTypeCode"):
            if doc.get("productTypeCode") != "RefPrice":
                continue
            base, quote = (doc.get("baseAsset") or "").upper(), doc.get("quoteAsset")
        else:  # testnet directories: "ETH / USD"; anything with more words ("- TESTING", "Exchange Rate") is skipped
            parts = (f.get("name") or "").split(" / ")
            if len(parts) != 2 or " " in parts[0] or " " in parts[1]:
                continue
            base, quote = parts[0].upper(), parts[1]
        entry = {"feed": proxy, "decimals": f.get("decimals"), "heartbeat": f.get("heartbeat"),
                 "threshold": f.get("threshold"), "name": f.get("name")}
        book = usd if quote == "USD" else eth if quote == "ETH" else None
        if base in PREFER.get(slug, {}):
            if same(proxy, PREFER[slug][base]) and book is not None:
                book[base] = entry
            continue
        if book is not None and base and (base not in book or (entry["heartbeat"] or 1e9) < (book[base]["heartbeat"] or 1e9)):
            book[base] = entry
    return usd, eth, sequencer


def build(chain_id, tokens):
    name, slug, urls = CHAINS[chain_id]
    rpc = pick_rpc(chain_id, urls)
    usd, eth, sequencer = feeds_of(slug)
    if chain_id in L1:
        sequencer = None
    eth_usd = usd.get("ETH")
    listed = [t for t in tokens if t["chainId"] == chain_id]
    if chain_id in TESTNETS:
        listed = [{"chainId": chain_id, "symbol": sym, "address": a, "decimals": d} for sym, a, d in TESTNETS[chain_id][3]]
    cands = []
    for t in listed:
        base = ALIAS.get(t["symbol"].upper(), t["symbol"].upper())
        if base in usd:
            cands.append((t, usd[base], False, base))
        elif base in eth and eth_usd:
            cands.append((t, eth[base], True, base))

    # One batch per chain: each candidate's feed (decimals, description, latest) and token (symbol, decimals), plus
    # the ETH/USD feed.
    calls = []
    for t, f, _, _ in cands:
        calls += [(f["feed"], DECIMALS), (f["feed"], DESCRIPTION), (f["feed"], LATEST),
                  (t["address"], SYMBOL), (t["address"], DECIMALS)]
    if eth_usd:
        calls += [(eth_usd["feed"], DECIMALS), (eth_usd["feed"], DESCRIPTION), (eth_usd["feed"], LATEST)]
    res = rpc_batch(rpc, calls) if calls else []

    eth_ok = False
    if eth_usd:
        d, desc, ans = as_uint(res[-3]), as_string(res[-2]), as_answer(res[-1])
        eth_ok = d == eth_usd["decimals"] and same(desc, "ETH / USD") and (ans or 0) > 0

    entries, refused = [], []
    for i, (t, f, in_eth, base) in enumerate(cands):
        fd, desc, ans, sym, td = res[5 * i:5 * i + 5]
        fd, desc, ans, sym, td = as_uint(fd), as_string(desc), as_answer(ans), as_string(sym), as_uint(td)
        want = f"{base} / {'ETH' if in_eth else 'USD'}"
        why = []
        if fd != f["decimals"] or fd is None or fd > 18:
            why.append(f"feed decimals {fd}, directory says {f['decimals']}")
        if not same(desc, want):
            why.append(f"feed says {desc!r}, expected {want!r}")
        if not ans or ans <= 0:
            why.append("feed has no positive answer")
        if not same(sym, t["symbol"]):
            why.append(f"token symbol {sym!r}, list says {t['symbol']!r}")
        if td != t["decimals"] or td is None or td > 18:
            why.append(f"token decimals {td}, list says {t['decimals']}")
        if in_eth and not eth_ok:
            why.append("no working ETH/USD feed")
        row = {"symbol": t["symbol"], "token": t["address"], "decimals": t["decimals"], "feed": f["feed"],
               "feedName": f["name"], "inEth": in_eth, "heartbeat": f["heartbeat"], "threshold": f["threshold"]}
        (refused if why else entries).append({**row, "refused": why} if why else row)

    entries.sort(key=lambda r: r["symbol"].lower())
    doc = {
        "chainId": chain_id, "chain": name,
        "ethUsd": eth_usd["feed"] if eth_ok else None,
        "sequencer": sequencer,
        "listedTokens": len(listed), "usdFeeds": len(usd), "ethFeeds": len(eth),
        "tokens": entries, "refused": refused,
        # Exactly what script/AddTokens.s.sol sends, in the same order as "tokens".
        "register": {"tokens": [t["token"] for t in entries], "feeds": [t["feed"] for t in entries],
                     "inEth": [t["inEth"] for t in entries]},
    }
    OUT.mkdir(exist_ok=True)
    (OUT / f"{chain_id}.json").write_text(json.dumps(doc, indent=2, ensure_ascii=False) + "\n")
    return doc


def main():
    ids = [int(a) for a in sys.argv[1:]] or list(CHAINS)
    tokens = fetch(TOKEN_LIST)["tokens"]
    print(f"{'chain':20} {'id':>8} {'listed':>7} {'priced':>7} {'via ETH':>8} {'refused':>8}  ETH/USD  sequencer")
    for cid in ids:
        try:
            d = build(cid, tokens)
        except Exception as e:  # one chain's RPC failing must not stop the others
            print(f"{CHAINS[cid][0]:20} {cid:>8}  FAILED: {e}")
            continue
        via = sum(1 for t in d["tokens"] if t["inEth"])
        print(f"{d['chain']:20} {cid:>8} {d['listedTokens']:>7} {len(d['tokens']):>7} {via:>8} {len(d['refused']):>8}"
              f"  {'yes' if d['ethUsd'] else 'no ':3}      {'yes' if d['sequencer'] else 'no'}")


if __name__ == "__main__":
    main()
