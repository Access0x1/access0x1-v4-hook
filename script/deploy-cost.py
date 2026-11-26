#!/usr/bin/env python3
"""What deploying Mandate costs on each main network today: the gas each chain's own fork rehearsal used, at that chain's gas
price now, plus the data fee its parent chain charges. Sends nothing.

    python3 script/deploy-cost.py

Gas (nothing typed in by hand but Robinhood Chain's two measured totals):
  Ethereum, Base, Unichain, Arc, Ink   kitGas and poolGas in deployments/<id>.rehearsal.json: the gas the fork's receipts show,
                                       written by `bash script/mainnet.sh <chain> check` (stage 1) and `check pool` (stage 2).
                                       The pin's nonce span must equal the stage-1 transactions listed here, or this stops.
  Robinhood Chain (4663)               `bash script/robinhood.sh check` and `check pools` on a fork of 4663, 2026-11-21:
                                       stage 1 40,764,774 gas in 18 transactions, stage 2 2,621,787 gas in 10. There is no pin file.
  Arc stage 2                          not measured: a local copy of Arc refuses every token transfer (plan 08 G-MN3), so it is left
                                       out of the sum and says so.

Data fee: a fork does not charge it, so it is asked of the chain itself for every transaction of both stages.
  Base, Unichain, Ink (OP Stack)       the GasPriceOracle's getL1FeeUpperBound(size), after isFjord() answers true.
  Robinhood Chain (Arbitrum Nitro)     NodeInterface's gasEstimateL1Component(to, create, data), in gas, added before pricing.
A transaction's size is its call data, encoded here from the built ABIs (.forge/out) with the kit's own arguments: the Safe's setup
with one owner and a 65-byte signature, the inner call each Safe transaction carries, the tip jar's prize coins (two where there
is a draw, none elsewhere), Mandate's 32-byte CREATE2 salt. Two parts are upper sides: openWith's four lists at FeeSplit's
MAX_RECIPIENTS each, and 157 bytes for the rest of an EIP-1559 transaction (each field at its largest RLP length).
Arc's gas coin is USDC, counted as 1 USD; the others' is ETH, at Chainlink's ETH / USD on Ethereum.
Not counted: the seeds (the owner's own coins, which stay his as pool shares), bridging onto each chain, the VRF subscription on
Ethereum and Base. Verification costs nothing anywhere: Etherscan's free key answers the contract module on every chain (the
only module the verifier calls; `explorer_verify.py free` proves it in every rehearsal), Blockscout needs no key, Sourcify is free.
"""
import hashlib
import json
import os
import re
import sys
import urllib.request

ETH_USD = "0x5f4eC3Df9cbd43714FE2740f5E3616155c5b8419"  # Chainlink "ETH / USD" on Ethereum (reference-data-directory, description() read)
GAS_ORACLE = "0x420000000000000000000000000000000000000F"  # the OP Stack GasPriceOracle predeploy
NODE_INTERFACE = "0x00000000000000000000000000000000000000C8"  # Arbitrum Nitro's NodeInterface (answers eth_call only)
ENVELOPE = 1 + 4 + 9 + 9 + 33 + 33 + 9 + 21 + 33 + 4 + 1  # type, list header, chain id, nonce, two fees, gas, to, value, data header, access list
DRAW = {1, 8453}  # MainnetKit.draw(): a VRF coordinator only on Ethereum and Base, so two prize coins there and none elsewhere
FLOOR = {1, 8453}  # MainnetKit.flEth(): NFTX's flETH only on Ethereum and Base, so FloorToDollars only there
NATIVE0 = {1, 8453, 130, 57073}  # coin0 is native ETH (one approval); Arc's pool is two ERC-20 coins (two approvals)
ROBINHOOD = (40_764_774, 18, 2_621_787)  # stage 1 gas, stage 1 transactions, stage 2 gas (see the docstring)


def chains():
    """The five source-kit chains, their RPC and gas coin as script/mainnet.sh names them, then Robinhood Chain as robinhood.sh does."""
    rows = re.findall(r"^\s*(\w+)\)\s*ID=(\d+);\s*DEFAULT_RPC=(\S+?);\s*COIN=(\w+);\s*OP=([01])", open("script/mainnet.sh").read(), re.M)
    if len(rows) != 5:
        sys.exit(f"STOP: script/mainnet.sh names {len(rows)} chains, this file expects 5")
    out = [(name.capitalize(), int(cid), rpc, coin, "op" if op == "1" else "none", "source") for name, cid, rpc, coin, op in rows]
    rh = re.search(r'^RPC="\$\{RPC_URL:-(\S+?)\}"', open("script/robinhood.sh").read(), re.M)
    if not rh:
        sys.exit("STOP: script/robinhood.sh names no RPC")
    return out + [("Robinhood Chain", 4663, rh.group(1), "ETH", "nitro", "stock")]


def constant(path, name):
    m = re.search(rf"\b{name}\s*=\s*(\d+)\s*;", open(path).read())
    if not m:
        sys.exit(f"STOP: no {name} in {path}")
    return int(m.group(1))


MAX_RECIPIENTS = constant("src/libraries/FeeSplit.sol", "MAX_RECIPIENTS")


def artifact(file, name):
    path = f".forge/out/{file}.sol/{name}.json"
    if not os.path.exists(path):
        sys.exit(f"STOP: no {path} (run forge build)")
    return json.load(open(path))


def entry(file, name, fn):
    got = [e for e in artifact(file, name)["abi"] if e["type"] == fn or (e["type"] == "function" and e.get("name") == fn)]
    if len(got) != 1:
        sys.exit(f"STOP: {name}.{fn} is in its ABI {len(got)} times")
    return got[0]


def dynamic(p):
    t = p["type"]
    if t in ("bytes", "string") or t.endswith("[]"):
        return True
    if t == "tuple":
        return any(dynamic(c) for c in p["components"])
    if "[" in t:
        sys.exit(f"STOP: fixed-length array {t}: not encoded here")
    return False


def encoded(p, lengths):
    """Bytes one value takes in its place (static) or in the tail (dynamic). A dynamic value's length comes from `lengths` by name."""
    t = p["type"]
    if t in ("bytes", "string"):
        n = lengths[p["name"]]
        return 32 + -(-n // 32) * 32
    if t.endswith("[]"):
        e, n = dict(p, type=t[:-2]), lengths[p["name"]]
        return 32 + n * (encoded(e, lengths) + (32 if dynamic(e) else 0))
    if t == "tuple":
        return tuple_size(p["components"], lengths)
    return 32


def tuple_size(params, lengths):
    return sum(encoded(p, lengths) + (32 if dynamic(p) else 0) for p in params)


def call_size(file, name, fn, **lengths):
    return 4 + tuple_size(entry(file, name, fn)["inputs"], lengths)


def creation_code(file, name):
    code = artifact(file, name)["bytecode"]["object"][2:]
    return bytes.fromhex(re.sub(r"__\$[0-9a-f]{34}\$__", "f" * 40, code))  # a library's link holds its 20-byte address


def creation(file, name, salt=False, **lengths):
    ctor = [e for e in artifact(file, name)["abi"] if e["type"] == "constructor"]
    args = tuple_size(ctor[0]["inputs"], lengths) if ctor else 0
    code = creation_code(file, name)
    return {"what": name, "size": (32 if salt else 0) + len(code) + args, "code": code, "create": not salt}


def call(what, size):
    return {"what": what, "size": size, "code": b"", "create": False}


def via_safe(what, inner):
    return call("Safe: " + what, call_size("SafeOwner", "ISafe", "execTransaction", data=inner, signatures=65))


def stage1(cid, kit):
    libs = [creation(n, n) for n in ("Curation", "Waits", "Opening", "Orders", "Swapping", "Money")]
    setup = call_size("SafeOwner", "ISafe", "setup", owners=1, data=0)
    safe = [call("Safe", call_size("SafeOwner", "ISafeProxyFactory", "createProxyWithNonce", initializer=setup))]
    hook = creation("Mandate", "Mandate", salt=True)  # sent to the CREATE2 deployer: salt, then init code
    pot = creation("HumanRebate", "HumanRebate")
    if kit == "stock":
        coin = call_size("StockGate", "StockGate", "addCoin")
        route = call_size("StockGate", "StockGate", "addRoute", hops=1)
        return libs + safe + [hook, creation("StockDoor", "StockDoor"), creation("StockGate", "StockGate"),
                              creation("MandateStats", "MandateStats")] + [via_safe("addCoin", coin)] * 3 + [
            via_safe("addRoute", route)] * 2 + [pot, creation("TipJar", "TipJar", coins_=0)]
    add = call_size("ChainlinkSource", "ChainlinkSource", "addCoin")
    txs = libs + safe + [creation("ChainlinkSource", "ChainlinkSource"), hook, creation("MandateStats", "MandateStats"),
                         via_safe("addCoin", add), via_safe("addCoin", add), pot,
                         creation("TipJar", "TipJar", coins_=2 if cid in DRAW else 0)]
    return txs + ([creation("FloorToDollars", "FloorToDollars")] if cid in FLOOR else [])


def stage2(cid, kit):
    lists = {k: MAX_RECIPIENTS for k in ("splitTo", "splitBps", "shareTo", "shareBps")}
    open_ = call("openWith", call_size("Mandate", "Mandate", "openWith", **lists))
    approve = call("approve", call_size("IERC20", "IERC20", "approve"))
    join = call("join", call_size("Mandate", "Mandate", "join"))
    terms = via_safe("setTerms", call_size("HumanRebate", "HumanRebate", "setTerms"))
    if kit == "stock":
        return [open_, approve, approve, join] * 2 + [terms] * 2
    return [open_] + [approve] * (1 if cid in NATIVE0 else 2) + [join, terms]


def rpc(url, method, params):
    body = json.dumps({"jsonrpc": "2.0", "id": 1, "method": method, "params": params}).encode()
    req = urllib.request.Request(url, body, {"content-type": "application/json", "user-agent": "deploy-cost/2"})
    r = json.load(urllib.request.urlopen(req, timeout=30))
    if "result" not in r:
        sys.exit(f"STOP: {url} {method}: {r.get('error')}")
    return r["result"]


def eth_call(url, to, data):
    return rpc(url, "eth_call", [{"to": to, "data": data}, "latest"])


def filler(n):
    """n bytes that do not compress (the upper side for a fee that compresses the data): sha256 in counter mode."""
    out = b"".join(hashlib.sha256(i.to_bytes(4, "big")).digest() for i in range(-(-n // 32)))
    return out[:n]


def nitro_l1_gas(url, tx):
    data = tx["code"] + filler(tx["size"] - len(tx["code"]))
    sel = "0x77d488a2"  # gasEstimateL1Component(address,bool,bytes)
    word = lambda v: format(v, "064x")
    body = sel + word(0) + word(1 if tx["create"] else 0) + word(96) + word(len(data)) + data.hex() + "00" * ((-len(data)) % 32)
    return int(eth_call(url, NODE_INTERFACE, body)[2:66], 16)


def pin(cid):
    path = f"deployments/{cid}.rehearsal.json"
    if not os.path.exists(path):
        sys.exit(f"STOP: {path} is missing (run bash script/mainnet.sh <chain> check)")
    return json.load(open(path))


def main():
    eth_url = chains()[0][2]
    r = eth_call(eth_url, ETH_USD, "0xfeaf968c")  # latestRoundData()
    eth_usd = int(r[2 + 64: 2 + 128], 16) / 1e8
    age = int(rpc(eth_url, "eth_getBlockByNumber", ["latest", False])["timestamp"], 16) - int(r[2 + 192: 2 + 256], 16)
    print(f"ETH / USD {eth_usd:,.8f} (Chainlink on Ethereum, answered {age:,} s before Ethereum's latest block)\n")
    rows, total, left_out = [], 0.0, []
    for name, cid, url, coin, l1, kit in chains():
        got = int(rpc(url, "eth_chainId", []), 16)
        if got != cid:
            sys.exit(f"STOP: {url} answers chain {got}, not {cid}")
        s1, s2 = stage1(cid, kit), stage2(cid, kit)
        if kit == "stock":
            gas1, n1, gas2 = ROBINHOOD
            src = "robinhood.sh check, check pools (2026-11-21)"
        else:
            p = pin(cid)
            gas1, n1, gas2 = p["kitGas"], p["nonceKitEnd"] - p["nonceKit"], p.get("poolGas")
            src = f"pin {p['rehearsedAtCommit'][:7]}, block {p['rehearsedAtBlock']:,}"
            if gas2 is None:
                left_out.append(f"{name}'s stage 2 ({len(s2)} transactions) is not measured and not in the sum")
                s2 = []
        if n1 != len(s1):
            sys.exit(f"STOP: {name}'s rehearsal sent {n1} stage-1 transactions, this file lists {len(s1)}")
        price = int(rpc(url, "eth_gasPrice", []), 16)
        fee, l1gas = 0, 0
        if l1 == "op":
            if int(eth_call(url, GAS_ORACLE, "0x960e3a23"), 16) != 1:  # isFjord()
                sys.exit(f"STOP: {name}'s GasPriceOracle does not answer isFjord() = true")
            fee = sum(int(eth_call(url, GAS_ORACLE, "0xf1c7a58b" + format(t["size"] + ENVELOPE, "064x")), 16)  # getL1FeeUpperBound
                      for t in s1 + s2)
        elif l1 == "nitro":
            l1gas = sum(nitro_l1_gas(url, t) for t in s1 + s2)
        gas = gas1 + (gas2 or 0) + l1gas
        wei = gas * price + fee
        amount = f"{wei // 10**18}.{wei % 10**18:018d}"  # exact: integer wei, never a float
        usd = wei / 1e18 * (1.0 if coin == "USDC" else eth_usd)
        total += usd
        rows.append((name, len(s1), gas1, len(s2), gas2, l1, l1gas, fee, price, amount, coin, usd, src,
                     max(t["size"] for t in s1 + s2)))
    print(f"{'chain':16} {'tx':>3} {'stage 1 gas':>12} {'tx':>3} {'stage 2 gas':>12} {'L1 gas':>7} {'L1 data fee':>18} "
          f"{'gas price (wei)':>16} {'cost':>27} {'USD':>10}  gas from")
    for name, n1, g1, n2, g2, l1, l1gas, fee, price, amount, coin, usd, src, _ in rows:
        g2s = f"{g2:,}" if g2 is not None else "not measured"
        l1g = f"{l1gas:,}" if l1 == "nitro" else "-"
        fees = f"{fee / 1e18:.18f}" if l1 == "op" else "-"
        print(f"{name:16} {n1:>3} {g1:>12,} {n2 or '-':>3} {g2s:>12} {l1g:>7} {fees:>18} {price:>16,} {amount:>22} {coin:4} "
              f"{usd:>10.2f}  {src}")
    print(f"\nlargest transaction: {max(r[13] for r in rows):,} bytes of call data")
    for line in left_out:
        print(line)
    what = "all six chains" if not left_out else "the sum above"
    print(f"{what} today: {total:,.2f} USD; at twice today's gas prices {2 * total:,.2f} USD")


if __name__ == "__main__":
    main()
