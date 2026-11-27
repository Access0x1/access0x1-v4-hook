#!/usr/bin/env bash
# THE RHYTHM OF EACH PRICE FEED THE MAINNET KIT NAMES, read from the chains now. Sends nothing, signs nothing.
#
#   bash script/feed-rhythm.sh                 every feed of script/MainnetKit.s.sol's net()
#   bash script/feed-rhythm.sh ethereum base   only those chains
#   ROUNDS=40 bash script/feed-rhythm.sh       how many rounds back to read (default 25)
#
# Why: ChainlinkSource gives each feed its OWN age limit (review of 2026-11-27, finding 8): the feed's heartbeat plus a
# tenth. A heartbeat is the longest a feed stays silent when its price does not move, so it shows as the LARGEST gap
# between two answers in a row. For each feed this prints the rounds read, the largest and the median gap between answers,
# the age of the last answer, and the limit the kit holds for it, and it says STOP when a gap it read is longer than that
# limit (the pool would have had no price for that stretch) or when the kit's file no longer names the feed.
# The feed table below is checked against script/MainnetKit.s.sol: an address must be there exactly as written here.
# Exit 0 when every limit covers every gap read; 1 otherwise; 2 when a chain could not be read.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

python3 - "$@" <<'PY'
import os, re, statistics, subprocess, sys

KIT = open("script/MainnetKit.s.sol", encoding="utf-8").read()
WRAP = open("script/mainnet.sh", encoding="utf-8").read()
ROUNDS = int(os.environ.get("ROUNDS", "25"))

# chain -> (chain id, [(what, feed address)])
FEEDS = {
    "ethereum": (1, [("ETH / USD", "0x5f4eC3Df9cbd43714FE2740f5E3616155c5b8419"), ("USDC / USD", "0x8fFfFfd4AfB6115b954Bd326cbe7B4BA576818f6")]),
    "base": (8453, [("ETH / USD", "0x50015f8b17fb2C290Dde41fDc246ed0dcEE93a8b"), ("USDC / USD", "0x7e860098F58bBFC8648a4311b374B1D669a2bc6B")]),
    "unichain": (130, [("ETH / USD", "0xBcE70e194940a157f3A80566505a7E96f5238CCa"), ("USDC / USD", "0xbd1cD1518eFB92a92100da62D4C488c810dFd75b")]),
    "arc": (5042, [("USDC / USD", "0x84EA90AC252Dc437031461836DB5164219147905"), ("EURC / USD", "0x361b95c10b76Ca3f35C686d423e43A951755Bf23")]),
    "ink": (57073, [("ETH / USD", "0x963d5d3aD2Dfd3fe759d376fF62A0963176DBdF5"), ("USDC / USD", "0x89991637dbaCd0999dE1bc8e86330302EAd2CD89")]),
}

def rpc_of(chain):
    m = re.search(r"^\s*%s\)\s+ID=\d+;\s*DEFAULT_RPC=(\S+?);" % re.escape(chain), WRAP, re.M)
    if not m:
        sys.exit(f"STOP: script/mainnet.sh names no node for {chain}")
    return os.environ.get("RPC_URL_" + chain.upper(), m.group(1))

def limit_of(address):
    """The limit the kit holds beside this feed: the line after the feed's address in net()."""
    m = re.search(re.escape(f"IAggregator({address})") + r",\s*\n\s*([A-Za-z_0-9()]+),", KIT)
    if not m:
        return None, "the kit's file does not name this feed with a limit after it"
    expr = m.group(1)
    b = re.fullmatch(r"_beat\(([0-9_]+)\)", expr)
    if b:
        beat = int(b.group(1).replace("_", ""))
        return beat + beat // 10, expr
    n = re.fullmatch(r"[0-9_]+", expr)
    if n:
        return int(expr.replace("_", "")), expr
    c = re.search(r"uint32 internal constant %s = ([0-9_]+);" % re.escape(expr), KIT)
    if c:
        return int(c.group(1).replace("_", "")), expr
    return None, f"the limit {expr} could not be read as a number"

def cast(rpc, *args):
    p = subprocess.run(["cast", *args, "--rpc-url", rpc], capture_output=True, text=True)
    return p.stdout.strip() if p.returncode == 0 else None

def rounds(rpc, feed):
    out = cast(rpc, "call", feed, "latestRoundData()(uint80,int256,uint256,uint256,uint80)")
    if not out:
        return None
    rows = [x.split()[0] for x in out.splitlines()]
    rid, at = int(rows[0]), int(rows[3])
    stamps = [at]
    for k in range(1, ROUNDS):
        o = cast(rpc, "call", feed, "getRoundData(uint80)(uint80,int256,uint256,uint256,uint80)", str(rid - k))
        if not o:
            break
        t = int(o.splitlines()[3].split()[0])
        if t == 0:
            break
        stamps.append(t)
    return stamps

want = [a for a in sys.argv[1:]] or list(FEEDS)
bad = unread = 0
for chain in want:
    if chain not in FEEDS:
        sys.exit(f"STOP: no feeds listed here for {chain}")
    cid, feeds = FEEDS[chain]
    rpc = rpc_of(chain)
    now = cast(rpc, "block", "latest", "--field", "timestamp")
    if cast(rpc, "chain-id") != str(cid) or not now:
        print(f"UNREAD {chain}: the node did not answer as chain {cid}")
        unread += 1
        continue
    now = int(now)
    for what, feed in feeds:
        limit, how = limit_of(feed)
        if limit is None:
            print(f"STOP   {chain} {what} {feed}: {how}")
            bad += 1
            continue
        stamps = rounds(rpc, feed)
        if not stamps or len(stamps) < 3:
            print(f"UNREAD {chain} {what} {feed}: fewer than 3 rounds could be read")
            unread += 1
            continue
        gaps = [a - b for a, b in zip(stamps, stamps[1:])]
        big, mid, age = max(gaps), int(statistics.median(gaps)), now - stamps[0]
        verdict = "ok    " if big <= limit and age <= limit else "STOP  "
        if verdict.startswith("STOP"):
            bad += 1
        print(f"{verdict} {chain:9} {what:10} {feed}: {len(stamps)} rounds, largest gap {big} s, median {mid} s, last answer {age} s old; the kit's limit {limit} s ({how})")
print(f"feeds: {'every limit covers every gap read' if not bad and not unread else f'{bad} to fix, {unread} unread'}")
sys.exit(1 if bad else 2 if unread else 0)
PY
