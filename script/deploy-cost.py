#!/usr/bin/env python3
"""What deploying Mandate costs on each main network today: the gas the fork rehearsals measured, at each chain's gas price now.

    python3 script/deploy-cost.py

Two kits:
  stock   Robinhood Chain (4663): script/RobinhoodChain.s.sol, stage 1 (libraries, Safe, hook, StockDoor, StockGate, stats, five Safe
          calls) and stage 2 (two pools opened, approved, seeded). Gas measured by `bash script/robinhood.sh check` and
          `check pools` on a fork of 4663, 2026-11-21.
  source  Ethereum, Base, Unichain, Arc: the same libraries, Safe, hook and stats, a ChainlinkSource in place of the door and the gate,
          two coins added through the Safe, and two pools. The source's gas is the Unichain Sepolia kit's receipt (2026-11-21); its two
          coins are priced at the gate's two addCoin calls through the Safe, which cost more than the source's own (an upper side).

The gas a contract creation uses is the same on every EVM chain here (same code, same opcodes); what differs is the gas price, and on
Base and Unichain (OP Stack) an L1 data fee, asked here of each chain's GasPriceOracle for every transaction's size (its upper bound).
Arc's gas coin is USDC (18 decimals as gas); the others' is ETH, priced by Chainlink's ETH / USD feed on Ethereum. Sends nothing.
Not counted: the seeds (the owner's own tokens, which stay his as pool shares), bridging gas onto each chain, and Etherscan's paid plan
where its free key refuses verification (Sourcify verifies on all five for nothing).
"""
import json
import os
import sys
import urllib.request

ETH_USD = "0x5f4eC3Df9cbd43714FE2740f5E3616155c5b8419"  # Chainlink "ETH / USD" on Ethereum (reference-data-directory, description() read)
GAS_ORACLE = "0x420000000000000000000000000000000000000F"  # the OP Stack GasPriceOracle predeploy; isFjord() is read before use
CHAINS = [  # name, chain id, public RPC, gas coin, OP Stack, kit
    ("Robinhood Chain", 4663, "https://rpc.mainnet.chain.robinhood.com", "ETH", False, "stock"),
    ("Ethereum", 1, "https://ethereum-rpc.publicnode.com", "ETH", False, "source"),
    ("Base", 8453, "https://mainnet.base.org", "ETH", True, "source"),
    ("Unichain", 130, "https://mainnet.unichain.org", "ETH", True, "source"),
    ("Arc", 5042, "https://rpc.mainnet.arc.io", "USDC", False, "source"),
]

# (what, gas, contract whose creation code sizes the transaction or None, bytes of call data when it is a call)
LIBRARIES = [("Curation", 4_549_552, "Curation"), ("Waits", 2_448_365, "Waits"), ("Opening", 3_261_026, "Opening"),
             ("Orders", 2_687_011, "Orders"), ("Swapping", 1_892_651, "Swapping"), ("Money", 5_352_804, "Money")]
COMMON = [(n, g, c, 0) for n, g, c in LIBRARIES] + [
    ("Safe (proxy)", 262_468, None, 612), ("Mandate (hook)", 5_228_670, "Mandate", 0), ("MandateStats", 1_198_156, "MandateStats", 0)]
STOCK = [("StockDoor", 2_616_388, "StockDoor", 0), ("StockGate", 4_652_790, "StockGate", 0),
         ("Safe: addCoin NVDA", 138_164, None, 676), ("Safe: addCoin TSLA", 121_052, None, 676), ("Safe: addCoin USDG", 113_477, None, 676),
         ("Safe: addRoute TSLA", 167_597, None, 868), ("Safe: addRoute NVDA", 167_823, None, 868)]
SOURCE = [("ChainlinkSource", 1_005_102, "ChainlinkSource", 0),
          ("Safe: addCoin 1", 138_164, None, 676), ("Safe: addCoin 2", 121_052, None, 676)]
# stage 2, both pools (open, approve each coin, seed), measured by `bash script/robinhood.sh check pools` on a fork of 4663, 2026-11-21;
# call-data sizes from the Unichain Sepolia pool record (openWith 1,572 bytes, approve 68, join 324)
POOLS = [("openWith USDG/NVDA", 585_444, None, 1_572), ("approve", 57_976, None, 68), ("approve", 63_625, None, 68),
         ("join", 476_113, None, 324), ("openWith TSLA/USDG", 585_198, None, 1_572), ("approve", 63_625, None, 68),
         ("approve", 40_876, None, 68), ("join", 477_452, None, 324)]


def rpc(url, method, params):
    body = json.dumps({"jsonrpc": "2.0", "id": 1, "method": method, "params": params}).encode()
    req = urllib.request.Request(url, body, {"content-type": "application/json", "user-agent": "deploy-cost/1"})
    r = json.load(urllib.request.urlopen(req, timeout=20))
    if "result" not in r:
        raise RuntimeError(f"{url} {method}: {r.get('error')}")
    return r["result"]


def call(url, to, data):
    return rpc(url, "eth_call", [{"to": to, "data": data}, "latest"])


def creation_size(name):
    for root, _, files in os.walk(".forge/out"):
        if f"{name}.json" in files and root.endswith(".sol"):
            obj = json.load(open(os.path.join(root, f"{name}.json")))["bytecode"]["object"]
            return (len(obj) - 2) // 2
    sys.exit(f"STOP: no build of {name} in .forge/out (run forge build)")


def main():
    eth = call(CHAINS[1][2], ETH_USD, "0xfeaf968c")  # latestRoundData()
    eth_usd = int(eth[2 + 64: 2 + 128], 16) / 1e8
    updated = int(eth[2 + 192: 2 + 256], 16)
    print(f"ETH / USD {eth_usd:,.2f} (Chainlink on Ethereum, updated at {updated})\n")
    grand = 0.0
    rows = []
    for name, cid, url, coin, op, kit in CHAINS:
        got = int(rpc(url, "eth_chainId", []), 16)
        if got != cid:
            sys.exit(f"STOP: {url} answers chain {got}, not {cid}")
        price = int(rpc(url, "eth_gasPrice", []), 16)
        txs = COMMON + (STOCK if kit == "stock" else SOURCE)
        stage1 = sum(g for _, g, _, _ in txs)
        stage2 = sum(g for _, g, _, _ in POOLS)
        l1 = 0
        if op:
            if int(call(url, GAS_ORACLE, "0x960e3a23"), 16) != 1:  # isFjord()
                sys.exit(f"STOP: {name}'s GasPriceOracle does not answer isFjord() = true")
            for _, _, contract, calldata in txs + POOLS:
                size = (creation_size(contract) + 32 if contract else calldata)  # a CREATE2 send carries the 32-byte salt
                l1 += int(call(url, GAS_ORACLE, "0xf1c7a58b" + format(size, "064x")), 16)  # getL1FeeUpperBound(uint256)
        wei = (stage1 + stage2) * price + l1
        amount = wei / 1e18
        usd = amount * (1.0 if coin == "USDC" else eth_usd)
        grand += usd
        rows.append((name, stage1, stage2, price, l1, amount, coin, usd))
    print(f"{'chain':16} {'stage 1 gas':>12} {'stage 2 gas':>12} {'gas price (gwei)':>17} {'L1 data fee':>13} {'cost':>22} {'USD':>9}")
    for name, s1, s2, price, l1, amount, coin, usd in rows:
        l1s = f"{l1 / 1e18:.8f}" if l1 else "-"
        print(f"{name:16} {s1:>12,} {s2:>12,} {price / 1e9:>17.6f} {l1s:>13} {amount:>17.8f} {coin:4} {usd:>9.2f}")
    print(f"\nall five today: {grand:,.2f} USD; at twice today's gas prices {2 * grand:,.2f} USD (a busy day's margin)")


if __name__ == "__main__":
    main()
