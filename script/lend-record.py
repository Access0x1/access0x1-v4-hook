#!/usr/bin/env python3
"""The Lend page's record, read from the chain: StockLend on Ethereum Sepolia and on Robinhood Chain testnet.

Run:  python3 script/lend-record.py          prints what it read
      python3 script/lend-record.py --app    also writes it into app/deployment.json (key "lend"), for the Lend page

What it reads, each at one block taken now, and nothing typed by hand:
  - the kit's addresses from deployments/<id>.testnet.json (written by the live kit run, every receipt read);
  - StockLend's own usdg(), gate(), hook(), feeTo(), openBps(), maxAge(), and each must equal the kit's record;
  - the coins a person may lend with: every tokenIn the routes run named (broadcast/TestnetKit.s.sol/<id>/routes-latest.json),
    kept only when the gate's routeOf(coin, USDG) on chain is active at this block (a queued or missing route is left out);
  - the pools a person may BRING to: each active one-hop route whose coin is a token (not the chain's own ETH: bring takes an
    ERC-20), its pool key read from the gate, its hook equal to the kit's hook;
  - each coin's symbol and decimals from the token itself.
Reads go to one fixed node (fleet scripts/alchemy-rpc.sh); the keyed address is never printed or written. A read that fails stops the
script and nothing is written. Nothing here signs or sends.
"""
import json, os, subprocess, sys, time

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.join(HERE, "..")
APP = os.path.join(ROOT, "app", "deployment.json")
ALCHEMY = os.path.expanduser("~/Desktop/claude/fleet/scripts/alchemy-rpc.sh")
ZERO = "0x0000000000000000000000000000000000000000"

# The public values a visitor's wallet is given and the page reads through (over Tor). Each answered eth_chainId on 2026-11-30.
NETWORKS = {
    11155111: {
        "chainName": "Ethereum Sepolia",
        "rpcUrls": ["https://ethereum-sepolia-rpc.publicnode.com"],
        "explorer": "https://sepolia.etherscan.io",
    },
    46630: {
        "chainName": "Robinhood Chain testnet",
        "rpcUrls": ["https://rpc.testnet.chain.robinhood.com"],
        "explorer": "https://explorer.testnet.chain.robinhood.com",
    },
}


def node(chain):
    out = subprocess.run(["bash", ALCHEMY, str(chain)], capture_output=True, text=True)
    if out.returncode or not out.stdout.strip():
        raise SystemExit(f"no node for chain {chain}")
    return out.stdout.strip()


def cast(rpc, *args):
    out = subprocess.run(["cast", *args, "--rpc-url", rpc], capture_output=True, text=True)
    if out.returncode:
        # the keyed address never reaches the terminal: only the first line of the error, scrubbed
        msg = out.stderr.strip().splitlines()[0] if out.stderr.strip() else "no answer"
        raise SystemExit(f"read failed: cast {args[0]} {args[1] if len(args) > 1 else ''}: {msg.replace(rpc, '<node>')[:200]}")
    return out.stdout.strip()


def local(*args):
    out = subprocess.run(["cast", *args], capture_output=True, text=True)
    if out.returncode:
        raise SystemExit(f"cast {args[0]} failed: {out.stderr.strip()[:200]}")
    return out.stdout.strip()


def call(rpc, block, to, sig, *args):
    return json.loads(cast(rpc, "call", "--json", "--block", str(block), to, sig, *args))


def addr(a):
    return a.lower()


def routes_coins(chain):
    path = os.path.join(ROOT, "broadcast", "TestnetKit.s.sol", str(chain), "routes-latest.json")
    coins = []
    for t in json.load(open(path))["transactions"]:
        inner = t["arguments"][2]
        if not inner.startswith("0xc9715748"):  # addRoute(address,(address,address,uint24,int24,address)[])
            raise SystemExit(f"{path}: a call that is not addRoute")
        coins.append("0x" + inner[10 + 24:10 + 64])
    return coins


def one(chain):
    kit = json.load(open(os.path.join(ROOT, "deployments", f"{chain}.testnet.json")))
    rpc = node(chain)
    block = int(cast(rpc, "block-number"))
    # a quiet testnet makes a block only when something is sent, so its head can be minutes old: a route whose time has come by the
    # clock counts in the next block, which is the one a person's call lands in
    now = max(int(cast(rpc, "block", str(block), "--field", "timestamp")), int(time.time()))
    lend = kit["stocklend"]
    got = {k: call(rpc, block, lend, f"{k}()(address)")[0] for k in ("usdg", "gate", "hook", "feeTo")}
    want = {"usdg": kit["usdg"], "gate": kit["gate"], "hook": kit["hook"], "feeTo": kit["lenderpot"]}
    for k in want:
        if addr(got[k]) != addr(want[k]):
            raise SystemExit(f"chain {chain}: StockLend.{k}() is {got[k]}, the kit's record says {want[k]}")
    open_bps = int(call(rpc, block, lend, "openBps()(uint256)")[0])
    max_age = int(call(rpc, block, lend, "maxAge()(uint256)")[0])

    def token(a):
        if addr(a) == ZERO:
            return {"address": ZERO, "symbol": "ETH", "decimals": 18}
        s = call(rpc, block, a, "symbol()(string)")[0]
        d = int(call(rpc, block, a, "decimals()(uint8)")[0])
        return {"address": local("to-check-sum-address", a), "symbol": s, "decimals": d}

    usdg = token(kit["usdg"])
    coins, pools = [], []
    for c in routes_coins(chain):
        active_at, hops = call(rpc, block, kit["gate"], "routeOf(address,address)(uint64,(address,address,uint24,int24,address)[])", c, kit["usdg"])
        active_at = int(active_at)
        if active_at == 0 or active_at > now:
            continue
        coins.append(token(c))
        if addr(c) != ZERO and len(hops) == 1:
            h = hops[0]
            if isinstance(h, str):  # cast prints a tuple as one string "(a, b, fee, spacing, hook)"
                h = [x.strip() for x in h.strip("()").split(",")]
            c0, c1, fee, spacing, hooks = h
            if addr(hooks) != addr(kit["hook"]):
                raise SystemExit(f"chain {chain}: the route of {c} names a pool of another hook")
            if addr(kit["usdg"]) not in (addr(c0), addr(c1)):
                continue
            key = {"currency0": local("to-check-sum-address", c0), "currency1": local("to-check-sum-address", c1), "fee": int(fee), "tickSpacing": int(spacing)}
            enc = local("abi-encode", "f(address,address,uint24,int24,address)", c0, c1, str(fee), str(spacing), hooks)
            pid = local("keccak", enc)
            pools.append({"id": pid, "stock": token(c), "key": key})
    if not coins:
        raise SystemExit(f"chain {chain}: no active route to USDG: nothing to lend with")
    net = NETWORKS[chain]
    return {
        "chainId": chain,
        "chainName": net["chainName"],
        "rpcUrls": net["rpcUrls"],
        "explorer": net["explorer"],
        "block": block,
        "stockLend": local("to-check-sum-address", lend),
        "lenderPot": local("to-check-sum-address", kit["lenderpot"]),
        "gate": local("to-check-sum-address", kit["gate"]),
        "hook": local("to-check-sum-address", kit["hook"]),
        "openBps": open_bps,
        "maxAge": max_age,
        "usdg": usdg,
        "coins": coins,
        "pools": pools,
    }


MAINNET = 4663
MAINNET_NET = {
    "chainName": "Robinhood Chain",
    "rpcUrls": ["https://rpc.mainnet.chain.robinhood.com"],
    "explorer": "https://explorer.mainnet.chain.robinhood.com",
}
# The gate's first CoinAdded is in block 125944667; the public node answers logs over at most 10,000,000 blocks at a time.
GATE_FROM = 125_900_000


def mainnet():
    """Robinhood Chain, real money (owner 2026-12-05: "add mainnet to the lend page"). The kit's record is deployments/4663.mandate.json;
    the coins are every coin the gate has listed (its CoinAdded events) whose route to USDG is active at this block; the pools a person
    may BRING to are the hook pools StockStarter opens (StockStarter.keyOf), each kept only when the hook already holds its settings."""
    kit = json.load(open(os.path.join(ROOT, "deployments", f"{MAINNET}.mandate.json")))
    rpc = node(MAINNET)
    logs_rpc = MAINNET_NET["rpcUrls"][0]  # the keyed node allows a 10-block log range only
    block = int(cast(rpc, "block-number"))
    now = max(int(cast(rpc, "block", str(block), "--field", "timestamp")), int(time.time()))
    lend = kit["stockLend"]["stockLend"]
    pot = kit["stockLend"]["lenderPot"]
    usdg_a = call(rpc, block, lend, "usdg()(address)")[0]
    got = {k: call(rpc, block, lend, f"{k}()(address)")[0] for k in ("gate", "hook", "feeTo")}
    want = {"gate": kit["gate"], "hook": kit["hook"], "feeTo": pot}
    for k in want:
        if addr(got[k]) != addr(want[k]):
            raise SystemExit(f"chain {MAINNET}: StockLend.{k}() is {got[k]}, the kit's record says {want[k]}")
    open_bps = int(call(rpc, block, lend, "openBps()(uint256)")[0])
    max_age = int(call(rpc, block, lend, "maxAge()(uint256)")[0])

    def token(a):
        if addr(a) == ZERO:
            return {"address": ZERO, "symbol": "ETH", "decimals": 18}
        return {"address": local("to-check-sum-address", a), "symbol": call(rpc, block, a, "symbol()(string)")[0],
                "decimals": int(call(rpc, block, a, "decimals()(uint8)")[0])}

    listed, start = [], GATE_FROM
    while start <= block:
        end = min(start + 9_999_999, block)
        out = cast(logs_rpc, "logs", "--json", "--from-block", str(start), "--to-block", str(end), "--address", kit["gate"],
                   "CoinAdded(address,address,bool,uint256,uint256)")
        for l in json.loads(out or "[]"):
            c = "0x" + l["topics"][1][-40:]
            if addr(c) not in [addr(x) for x in listed]:
                listed.append(c)
        start = end + 1
    if not listed:
        raise SystemExit(f"chain {MAINNET}: the gate has listed no coin")
    coins, pools = [], []
    for c in listed:
        if addr(c) == addr(usdg_a):
            continue
        active_at = int(call(rpc, block, kit["gate"], "routeOf(address,address)(uint64,(address,address,uint24,int24,address)[])", c, usdg_a)[0])
        if active_at == 0 or active_at > now:
            continue
        t = token(c)
        coins.append(t)
        if addr(c) == ZERO or t["symbol"] in ("WETH",):
            continue
        k = call(rpc, block, kit["starter"], "keyOf(address)((address,address,uint24,int24,address))", c)[0]
        if isinstance(k, str):
            k = [x.strip() for x in k.strip("()").split(",")]
        c0, c1, fee, spacing, hooks = k
        fee, spacing = int(str(fee).split()[0]), int(str(spacing).split()[0])
        if addr(hooks) != addr(kit["hook"]):
            raise SystemExit(f"chain {MAINNET}: StockStarter.keyOf({c}) names another hook")
        pid = local("keccak", local("abi-encode", "f(address,address,uint24,int24,address)", c0, c1, str(fee), str(spacing), hooks))
        curator = cast(rpc, "call", "--block", str(block), kit["hook"], "settingsOf(bytes32)(address)", pid).split()[0]
        if addr(curator) == ZERO:
            continue  # not opened yet: StockStarter.start opens it, then this script is run again
        pools.append({"id": pid, "stock": t, "key": {"currency0": local("to-check-sum-address", c0), "currency1": local("to-check-sum-address", c1),
                                                     "fee": fee, "tickSpacing": spacing}})
    return {
        "chainId": MAINNET,
        **MAINNET_NET,
        "block": block,
        "stockLend": local("to-check-sum-address", lend),
        "lenderPot": local("to-check-sum-address", pot),
        "gate": local("to-check-sum-address", kit["gate"]),
        "hook": local("to-check-sum-address", kit["hook"]),
        "openBps": open_bps,
        "maxAge": max_age,
        "usdg": token(usdg_a),
        "coins": coins,
        "pools": pools,
    }


def main():
    rec = [mainnet()] + [one(c) for c in sorted(NETWORKS)]
    print(json.dumps(rec, indent=1))
    if "--app" in sys.argv:
        d = json.load(open(APP))
        d["lend"] = rec
        with open(APP, "w") as f:
            json.dump(d, f, indent=2)
            f.write("\n")
        print("written: app/deployment.json lend", file=sys.stderr)


if __name__ == "__main__":
    main()
