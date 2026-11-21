#!/usr/bin/env python3
"""How often a Chainlink feed prints, read from the chain: the gaps between its last N rounds.

A stock coin's print limit (StockGate.addCoin's maxPrint, at most 12 hours) must be longer than the longest gap between
prints while the market is open, or joins stop on a calm afternoon; and shorter than a closed market's silence, or
Friday's last print prices the weekend. This prints both, per feed, so the limit is chosen from the chain, not guessed.

    python3 script/feed-gaps.py [rounds] [rpc]          (defaults: 200 rounds, Robinhood Chain's public RPC)

A gap is counted as "open" when neither end falls on a Saturday or Sunday (UTC) and it is under 16 hours; the rest
(nights, weekends) are listed apart. Sends nothing; needs no key.
"""
import datetime as dt
import json
import sys
import urllib.request

RPC = sys.argv[2] if len(sys.argv) > 2 else "https://rpc.mainnet.chain.robinhood.com"
ROUNDS = int(sys.argv[1]) if len(sys.argv) > 1 else 200
FEEDS = {  # the addresses test/fork/RobinhoodChain.fork.t.sol pins and checks against the live feeds
    "NVDA/USD": "0x379EC4f7C378F34a1B47E4F3cbeBCbAC3E8E9F15",
    "TSLA/USD": "0x4A1166a659A55625345e9515b32adECea5547C38",
    "USDG/USD": "0x61B7e5650328764B076A108EFF5fa7282a1B9aD2",
}
LATEST = "0xfeaf968c"  # latestRoundData()
ROUND = "0x9a6fc8f5"  # getRoundData(uint80)


def call(to, data):
    body = json.dumps({"jsonrpc": "2.0", "id": 1, "method": "eth_call", "params": [{"to": to, "data": data}, "latest"]})
    # the public endpoint refuses Python's default user agent (403), so name a plain one
    req = urllib.request.Request(RPC, body.encode(), {"content-type": "application/json", "user-agent": "feed-gaps/1"})
    r = json.load(urllib.request.urlopen(req, timeout=20))
    if "result" not in r or len(r["result"]) < 2 + 64 * 5:
        return None
    w = [int(r["result"][2 + 64 * i: 2 + 64 * (i + 1)], 16) for i in range(5)]
    return w[0], w[3]  # roundId, updatedAt


def when(t):
    return dt.datetime.fromtimestamp(t, dt.timezone.utc)


def main():
    if call(FEEDS["USDG/USD"], LATEST) is None:
        sys.exit(f"STOP: no answer from {RPC}")
    for name, feed in FEEDS.items():
        rid, at = call(feed, LATEST)
        times = [at]
        for k in range(1, ROUNDS):
            got = call(feed, ROUND + format(rid - k, "064x"))
            if got is None or got[1] == 0:
                break
            times.append(got[1])
        times.sort()
        gaps = [(b - a, a, b) for a, b in zip(times, times[1:])]
        open_ = [g for g in gaps if g[0] < 16 * 3600 and when(g[1]).weekday() < 5 and when(g[2]).weekday() < 5]
        closed = [g for g in gaps if g not in open_]
        print(f"{name} {feed}: {len(times)} rounds from {when(times[0]):%Y-%m-%d %H:%M} to {when(times[-1]):%Y-%m-%d %H:%M} UTC")
        if open_:
            longest = max(open_)
            print(f"  open-market gaps: {len(open_)}, longest {longest[0]} s ({longest[0] / 3600:.2f} h) "
                  f"from {when(longest[1]):%a %H:%M} to {when(longest[2]):%a %H:%M} UTC")
        for g in sorted(closed, reverse=True)[:3]:
            print(f"  night/weekend gap: {g[0]} s ({g[0] / 3600:.2f} h) from {when(g[1]):%a %Y-%m-%d %H:%M} to {when(g[2]):%a %H:%M} UTC")


main()
