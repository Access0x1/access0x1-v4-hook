#!/usr/bin/env bash
# WHAT THE DEPLOYER STILL NEEDS ON EACH MAIN NETWORK, read from the chains now. Sends nothing, signs nothing.
#
#   bash script/funding.sh                  every chain of script/mainnet.sh that has a rehearsal pin (deployments/<id>.rehearsal.json),
#                                           then Robinhood Chain (script/robinhood.sh's pin, deployments/4663.rehearsal.json)
#   bash script/funding.sh base ethereum    only those
#
# For each chain: the gas coin the stages NOT YET SENT may cost (the pin's kitGas + poolGas at twice the live gas price, plus
# mainnet.sh's 0.0003 ETH L1 data fee allowance per such stage on the OP chains). A stage counts as sent when the wrapper wrote
# its record: deployments/<id>.mandate.json exists after stage 1 (the kit), and holds "pool" (Robinhood: "pools") after stage 2.
# A chain with both sent needs nothing for Mandate. The Ethereum draw stage is counted only once its pin carries drawGas;
# until then the line says it is not counted. Then plus the pool's seed of coin0, against the deployer's balance; and
# the seed of coin1 against its coin1 balance. The chain table and the deployer are read from script/mainnet.sh itself (one
# source). The seed is 0 by default, as in mainnet.sh: the pool opens empty and anyone fills it through the public JOIN, so the
# deployer needs gas only (owner, 2026-11-22). SEED0 / SEED1 add a seed, as they do there. Prints one line per need: ok, or SHORT
# with the exact amount to send. Exits 1 when anything is short.
#
#   bash script/funding.sh --self-test     checks the stage rule on fixtures; reads no chain
set -euo pipefail
self_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$self_dir/.."

python3 - "$@" <<'PY'
import json, os, re, subprocess, sys
from decimal import Decimal

src = open("script/mainnet.sh", encoding="utf-8").read()
deployer = re.search(r"^DEPLOYER=(0x[0-9a-fA-F]{40})", src, re.M).group(1)
rows = {}
for m in re.finditer(r"^\s*(\w+)\)\s+ID=(\d+);\s+DEFAULT_RPC=(\S+);\s+COIN=(\w+);\s+OP=(\d)\s*\n(.*?)REHEARSAL_SEEDS=\"SEED0=(\d+) SEED1=(\d+)\"", src, re.M | re.S):
    name, cid, rpc, coin, op, body, s0, s1 = m.groups()
    c0 = re.search(r"C0=(0x[0-9a-fA-F]{40})", body).group(1)
    c1 = re.search(r"C1=(0x[0-9a-fA-F]{40})", body).group(1)
    rows[name] = dict(id=int(cid), rpc=rpc, coin=coin, op=int(op), c0=c0, c1=c1, seed0=int(os.environ.get("SEED0", "0")), seed1=int(os.environ.get("SEED1", "0")))
if (os.environ.get("SEED0", "0") == "0") != (os.environ.get("SEED1", "0") == "0"):
    sys.exit("STOP: SEED0 and SEED1: both set, or both 0 (the default) to open the pool empty")
if len(rows) != 5:
    sys.exit(f"STOP: read {len(rows)} chains from script/mainnet.sh, expected 5 (its table changed: fix this reader)")

def left(pin, state, pool_key="pool", draw=False):
    """(gas, stages, notes) still to send, from the pin and the wrapper's own record of what it sent."""
    gas, stages, notes = 0, 0, []
    if state is None:
        gas += int(pin["kitGas"]); stages += 1
    if state is None or pool_key not in state:
        if pin.get("poolGas") is None:
            notes.append("pool stage not pinned yet (run check pool), not counted")
        else:
            gas += int(pin["poolGas"]); stages += 1
    if draw and (state is None or "draw" not in state):
        if pin.get("drawGas") is None:
            notes.append("draw stage not pinned yet, not counted")
        else:
            gas += int(pin["drawGas"]); stages += 1
    return gas, stages, notes

if sys.argv[1:] == ["--self-test"]:
    pin = {"kitGas": 1000, "poolGas": 20}
    assert left(pin, None) == (1020, 2, []), left(pin, None)                         # nothing sent: both stages
    assert left(pin, {"hook": "0x1"}) == (20, 1, []), left(pin, {"hook": "0x1"})     # kit sent: the pool only
    assert left(pin, {"hook": "0x1", "pool": {}}) == (0, 0, [])                      # both sent: nothing
    assert left(pin, {"pools": {}}, "pools") == (0, 0, [])                           # Robinhood's key
    assert left({"kitGas": 1000}, None)[0:2] == (1000, 1)                            # no pool pin: kit only, said aloud
    assert left({"kitGas": 1000}, None)[2] == ["pool stage not pinned yet (run check pool), not counted"]
    assert left(pin, {"pool": {}}, draw=True)[2] == ["draw stage not pinned yet, not counted"]
    assert left(dict(pin, drawGas=7), {"pool": {}}, draw=True)[0:2] == (7, 1)
    assert left(dict(pin, drawGas=7), {"pool": {}, "draw": {}}, draw=True) == (0, 0, [])
    print("self-test ok: 9 cases"); sys.exit(0)

def state_of(cid):
    f = f"deployments/{cid}.mandate.json"
    return json.load(open(f)) if os.path.exists(f) else None

def cast(*a):
    return subprocess.run(["cast", *a], check=True, capture_output=True, text=True).stdout.strip().split()[0]

has_draw = bool(re.search(r"^\s+draw\)", src, re.M))   # mainnet.sh's "check draw" / "live draw" stage (Ethereum only)
rh = open("script/robinhood.sh", encoding="utf-8").read()
rh_rpc = re.search(r'^RPC="\$\{RPC_URL:-(\S+?)\}"', rh, re.M).group(1)
rh_deployer = re.search(r"^DEPLOYER=(0x[0-9a-fA-F]{40})", rh, re.M).group(1)

want = sys.argv[1:] or [*rows, "robinhood"]
short = 0
for name in want:
    if name == "robinhood":
        # Robinhood Chain: gas only (both pools open empty); its node checks each transaction alone against the balance, so the
        # wrapper refuses below both stages' pinned gas at twice the live price, the figure read here
        pin = "deployments/4663.rehearsal.json"
        if not os.path.exists(pin):
            print(f"skip robinhood: no {pin} (run bash script/robinhood.sh check, then check pools)"); continue
        p = json.load(open(pin))
        gas, stages, notes = left(p, state_of(4663), "pools")
        for n in notes: print(f"note {name:9} {n}")
        if stages == 0:
            print(f"done {name:9} both stages sent (deployments/4663.mandate.json): nothing left to fund for Mandate"); continue
        rpc = os.environ.get("RPC_URL", rh_rpc) if len(want) == 1 else rh_rpc
        if int(cast("chain-id", "--rpc-url", rpc)) != 4663:
            sys.exit("STOP: the RPC for robinhood is not chain 4663")
        price = int(cast("gas-price", "--rpc-url", rpc))
        held = int(cast("balance", rh_deployer, "--rpc-url", rpc))
        need = gas * price * 2
        unit = Decimal(10) ** 18
        line = f"{name:9} ETH: holds {Decimal(held)/unit} , needs {Decimal(need)/unit} (gas for {gas:,}, {stages} stage(s) left, at twice {Decimal(price)/Decimal(10**9)} gwei)"
        if held >= need:
            print(f"ok   {line}")
        else:
            short = 1; print(f"SHORT {line}: send {Decimal(need - held)/unit} ETH to {rh_deployer} on {name}")
        continue
    if name not in rows:
        sys.exit(f"STOP: unknown chain {name}")
    r = rows[name]
    pin = f"deployments/{r['id']}.rehearsal.json"
    if not os.path.exists(pin):
        print(f"skip {name}: no {pin} (run bash script/mainnet.sh {name} check first)"); continue
    p = json.load(open(pin))
    gas, stages, notes = left(p, state_of(r["id"]), "pool", draw=(r["id"] == 1 and has_draw))
    for n in notes: print(f"note {name:9} {n}")
    if stages == 0:
        print(f"done {name:9} every stage sent (deployments/{r['id']}.mandate.json): nothing left to fund for Mandate"); continue
    rpc = os.environ.get("RPC_URL", r["rpc"]) if len(want) == 1 else r["rpc"]
    if int(cast("chain-id", "--rpc-url", rpc)) != r["id"]:
        sys.exit(f"STOP: the RPC for {name} is not chain {r['id']}")
    price = int(cast("gas-price", "--rpc-url", rpc))
    held = int(cast("balance", deployer, "--rpc-url", rpc))
    gas_need = gas * price * 2 + r["op"] * stages * 300000000000000
    native0 = r["c0"] == "0x" + "0" * 40
    # Arc: the gas coin is USDC (18 decimals natively) and coin0 is the same USDC through its 6-decimal ERC-20 face
    seed0_native = r["seed0"] if native0 else (r["seed0"] * 10**12 if r["id"] == 5042 else 0)
    need = gas_need + seed0_native
    unit = Decimal(10) ** 18
    line = f"{name:9} {r['coin']}: holds {Decimal(held)/unit} , needs {Decimal(need)/unit} (gas for {gas:,}, {stages} stage(s) left, at twice {Decimal(price)/Decimal(10**9)} gwei"
    line += (f", L1 allowance x{stages}" if r["op"] else "") + (f", seed0 {Decimal(seed0_native)/unit}" if seed0_native else "") + ")"
    if held >= need:
        print(f"ok   {line}")
    else:
        short = 1; print(f"SHORT {line}: send {Decimal(need - held)/unit} {r['coin']} to {deployer} on {name}")
    if not native0 and r["id"] != 5042:
        sys.exit(f"STOP: {name}'s coin0 is a token this reader does not price")
    bal1 = int(cast("call", r["c1"], "balanceOf(address)(uint256)", deployer, "--rpc-url", rpc))
    dec1 = int(cast("call", r["c1"], "decimals()(uint8)", "--rpc-url", rpc))
    sym1 = subprocess.run(["cast", "call", r["c1"], "symbol()(string)", "--rpc-url", rpc], capture_output=True, text=True).stdout.strip().strip('"')
    u1 = Decimal(10) ** dec1
    if bal1 >= r["seed1"]:
        print(f"ok   {name:9} {sym1}: holds {Decimal(bal1)/u1}, seed1 needs {Decimal(r['seed1'])/u1}")
    else:
        short = 1; print(f"SHORT {name:9} {sym1}: holds {Decimal(bal1)/u1}, seed1 needs {Decimal(r['seed1'])/u1}: send {Decimal(r['seed1'] - bal1)/u1} {sym1} to {deployer} on {name}")
sys.exit(short)
PY
