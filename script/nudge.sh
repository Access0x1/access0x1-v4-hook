#!/usr/bin/env bash
# NUDGE: brings Mandate's public test pool (native ETH / Circle's USDC on Unichain Sepolia) back to Chainlink's price, so joins open again.
#
# Why: a join is let in only while the pool's tick is within offsetMax ticks of Chainlink's (src/libraries/Money.sol `_near`, refusal
# PoolPriceOff 0x324591dc), so a deposit is never put in at a price that was pushed away. On a test network nobody trades the price back,
# so the pool stays where its last swap left it while Chainlink moves: on 2026-11-21 (block 68,416,330) the first ETH/USDC pool was 258
# ticks away (limit 60) and a join could not even be estimated. The money page says so before anyone presses (app/extend/pool-view.ts joinBlocker).
#
# What it sends, from the keystore account ACCOUNT (default "default", 0xA121...8D73), each one mined before the next is sent:
#   1. the coin going in approved to v4's PoolSwapTest router for at most the plan's maximum (only when USDC goes in)
#   2. the swap: exact input, its price limit at Chainlink's own price, so it stops there and takes only what it needs
#   3. a swap of 1 unit, in a later block, its price limit one tick PAST Chainlink's price in its own direction (1 wei of ETH in when
#      the pool's price is at or above Chainlink's, else 1 USDC unit in, approved for that unit alone): the hook asks its rule on the
#      first swap of a block only (src/libraries/Swapping.sol `_rule`). A pool that holds both coins and floats (no liquidity at its
#      price) is first reset to Chainlink's price by the hook's own swap, and that reset is refused with PoolPriceOff (0x324591dc)
#      when the asking swap's limit is at or short of Chainlink's price (src/libraries/Curation.sol `_reset`). Step 2's limit is at
#      Chainlink's price, as every arbitrage swap's is, so step 2 cannot move the range; this one can. The pool's price must then be
#      within the move gap of Chainlink's (the base fee in pips / 50, Curation.sol `_near`). A pool that holds one coin is not reset.
#   4. the approval back to 0 (only when USDC went in)
#
#   bash script/nudge.sh read    sends nothing: the gap, the range, whether a join is let in
#   bash script/nudge.sh check   sends nothing: the plan, then all of it on a local fork of the live chain at its head, then the read
#   bash script/nudge.sh live    the same check at that moment, then SENDS, each limit the fork's gas used x 2, then the read
# Each gas limit comes from the fork's receipts, never from an estimate: an estimate at the latest block sees step 2's block as already
# looked at, leaves the re-centre out of step 3, and a re-centre that runs out of gas reverts the whole swap (Swapping.sol `_rule`).
# It refuses when Chainlink's price is outside the hook's range: the swap would sell all of the range's coin on that side, and the pool
# would hold one coin with no liquidity for good (the plan says why). Such a pool waits for Chainlink's price to come back to it, so the
# nudge is for small gaps, run before the pool drifts out of its range.
# A live run needs a terminal, the deployer's nonce latest AND pending equal, the typed word SEND, then the keystore password once per
# transaction. If it stops part way, do not run it again: paste the output.
set -euo pipefail
self="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"
cd "$(dirname "$self")/.."

RPC="${RPC_URL:-https://sepolia.unichain.org}"
ACCOUNT="${ACCOUNT:-default}"
DEPLOYER=0xA121e1eF31BbF0826aa67dc01e7977e80Af58D73
STATE=deployments/1301.mandate.json # the hook and the pool are the ones the deployment record names (script/unichain-sepolia.sh writes it)
read -r HOOK POOL SPACING BUILT < <(python3 -c "
import json, sys
d = json.load(open('$STATE'))
e = d.get('ethUsdc') or sys.exit('STOP: $STATE names no ETH/USDC pool')
print(d['hook'], e['poolId'], e['tickSpacing'], d.get('commit', '?'))") || exit 1
echo "hook $HOOK (built at $BUILT, from $STATE), pool $POOL"

MANAGER=0x00B036B58a818B1BC34d502D3fE730Db729e62AC
ROUTER=0x9140a78c1A137c7fF1c151EC8231272aF78a99A4 # v4-core's PoolSwapTest on Unichain Sepolia; manager() is MANAGER (checked below)
USDC=0x31d0220469e10c4E71834a79b1f276d740d3768F
ETH=0x0000000000000000000000000000000000000000
KEY="($ETH,$USDC,8388608,$SPACING,$HOOK)" # 8388608 = 0x800000, the changing-fee flag; the plan checks the key hashes to POOL
POKE=1                              # step 3: 1 unit (1 wei of ETH, or 1 USDC unit)
SWAP_SIG='swap((address,address,uint24,int24,address),(bool,int256,uint160),(bool,bool),bytes)'
PLAN=.forge/nudge-plan.json
GAS=.forge/nudge-gas.json

stop() { echo "STOP: $*" >&2; exit 1; }
mkdir -p .forge

# The plan, read at ONE block of the given node: the pool, Chainlink, the range, and what to send. Writes $PLAN, prints a summary.
plan() {
  python3 - "$1" "$HOOK" "$MANAGER" "$POOL" "$USDC" "$DEPLOYER" "$KEY" "$ROUTER" "$PLAN" <<'PY'
import json, math, subprocess, sys
from decimal import Decimal, getcontext
getcontext().prec = 80
rpc, hook, pm, pid, usdc, sender, key, router, out = sys.argv[1:10]
OFFLINE = {"keccak", "abi-encode"}
def cast(*a):
    p = subprocess.run(["cast", *a] + ([] if a[0] in OFFLINE else ["--rpc-url", rpc]), capture_output=True, text=True)
    if p.returncode:
        sys.exit(f"STOP cast {' '.join(a[:2])}: {p.stderr.strip()[:200]}")
    return p.stdout.strip()
def words(h):
    h = h[2:]
    return [int(h[i:i + 64], 16) for i in range(0, len(h), 64)]
def signed(v, bits=256):
    return v - (1 << bits) if v >= 1 << (bits - 1) else v
Q96 = 1 << 96
block = cast("block-number")
b = ["-b", block]
if cast("call", router, "manager()(address)", *b).lower() != pm.lower():
    sys.exit("STOP the router's manager() is not the PoolManager")
inner = key.strip("()").split(",")
if cast("keccak", cast("abi-encode", "f(address,address,uint24,int24,address)", *inner)).lower() != pid.lower():
    sys.exit("STOP the key's hash is not the pool id")
slot = cast("keccak", cast("abi-encode", "f(bytes32,uint256)", pid, "6"))
w0 = int(cast("call", pm, "extsload(bytes32)(bytes32)", slot, *b), 16)
sqrt = w0 & ((1 << 160) - 1)
tick = signed((w0 >> 160) & 0xFFFFFF, 24)
liq = int(cast("call", pm, "extsload(bytes32)(bytes32)", hex(int(slot, 16) + 3), *b), 16) & ((1 << 128) - 1)
names = "curator feeCapBps vestPeriod maxAge source widthMin widthMax offsetMax capacity feeBase feeCap".split()
st = dict(zip(names, words(cast("call", hook, "settingsOf(bytes32)", pid, *b))))
for n in ("widthMin", "widthMax", "offsetMax"):
    st[n] = signed(st[n])
bk = words(cast("call", hook, "bookOf(bytes32)", pid, *b))
lower, upper = signed(bk[0]), signed(bk[1])
source = "0x%040x" % st["source"]
ref_out = cast("call", source, "price(address,address)(uint160,uint256)", "0x" + "00" * 20, usdc, *b).split("\n")
sqrt_ref, updated = int(ref_out[0].split()[0]), int(ref_out[1].split()[0])
now = int(cast("block", block, "--field", "timestamp"))
if sqrt_ref == 0 or updated > now or now - updated > st["maxAge"]:
    sys.exit(f"STOP Chainlink's price is not live (updated {updated}, block time {now}, maxAge {st['maxAge']}): a swap cannot open joins")
def sqrt_at(t):
    return Decimal("1.0001") ** (Decimal(t) / 2) * Q96
def tick_at(s):  # TickMath.getTickAtSqrtPrice: the greatest tick whose price is at or below s
    t = math.floor((Decimal(s) / Q96 * (Decimal(s) / Q96)).ln() / Decimal("1.0001").ln())
    while sqrt_at(t + 1) <= s: t += 1
    while sqrt_at(t) > s: t -= 1
    return t
ref_tick = tick_at(sqrt_ref)
gap = tick - ref_tick
near = abs(gap) <= st["offsetMax"]
width, centre = upper - lower, lower + (upper - lower) // 2
inside = st["widthMin"] <= width <= st["widthMax"] and abs(centre - ref_tick) <= st["offsetMax"] and lower % 10 == 0 and upper % 10 == 0
sl, su = int(sqrt_at(lower)), int(sqrt_at(upper))
direction, need = "none", 0
if not near:
    if sqrt < sqrt_ref:  # the pool's ETH is cheap: USDC in, the price goes up to Chainlink's
        direction = "usdc_in"
        a, z = max(sqrt, sl), min(sqrt_ref, su)
        need = -(-liq * (z - a) // Q96) if z > a else 0
    else:  # the pool's ETH is dear: ETH in, the price goes down to Chainlink's
        direction = "eth_in"
        a, z = max(sqrt_ref, sl), min(sqrt, su)
        need = -(-liq * (z - a) * Q96 // (z * a)) if z > a else 0
fee_cap = st["feeCap"]  # pips: the most any swap pays
max_in = 0
if direction != "none":
    max_in = (need * 1_000_000 * 11) // ((1_000_000 - fee_cap) * 10) + (10_000 if direction == "usdc_in" else 10**12)
# A swap to a price outside the range sells ALL of the range's coin on that side: the hook is left holding one coin, its re-centred range
# then holds nothing (Curation.sol `_move` adds liquidity from idle at the spot, and needs both coins), and every later join pays that one
# coin only (Money.sol `_more`: pro rata), so the pool never holds both again. Measured on a fork of block 68416330 (2026-11-21): active
# liquidity 13,768,721,795,610 before, 0 after. The nudge refuses it; such a pool waits for Chainlink's price to come back to it.
blocked = ""
if direction != "none" and not (sl <= sqrt_ref <= su):
    blocked = (f"Chainlink's tick {ref_tick} is outside the range [{lower}, {upper}]: a swap there would sell all of the range's "
               f"{'ETH' if direction == 'usdc_in' else 'USDC'} and leave the pool holding one coin, with no liquidity, for good. Nothing is sent; "
               f"joins open again by themselves when Chainlink's price comes back within {st['offsetMax']} ticks of the pool's ({tick}).")
# step 3: one unit, its limit one tick past Chainlink's price in its own direction, so the hook's reset of a floating pool that holds
# both coins is not refused by this swap's limit (Curation.sol `_reset`). After step 2 the pool sits at Chainlink's price: ETH in.
poke_eth = direction != "none" or sqrt >= sqrt_ref
poke_limit = int(sqrt_at(ref_tick - 1)) if poke_eth else int(sqrt_at(ref_tick + 1))
if poke_eth and poke_limit >= sqrt_ref or not poke_eth and poke_limit <= sqrt_ref:
    sys.exit("STOP step 3's limit is not past Chainlink's price")
plan = dict(block=int(block), now=now, tick=tick, sqrt=sqrt, liquidity=liq, sqrtRef=sqrt_ref, refTick=ref_tick, priceAge=now - updated,
            maxAge=st["maxAge"], gap=gap, offsetMax=st["offsetMax"], near=near, lower=lower, upper=upper, inside=inside,
            direction=direction, need=need, maxIn=max_in, feeCap=fee_cap, blocked=blocked, pokeLimit=poke_limit, pokeEth=poke_eth,
            usdc=int(cast("call", usdc, "balanceOf(address)(uint256)", sender, *b).split()[0]),
            eth=int(cast("balance", sender, "--block", block)),
            allowance=int(cast("call", usdc, "allowance(address,address)(uint256)", sender, router, *b).split()[0]))
json.dump(plan, open(out, "w"), indent=1)
def price(s):
    return float((Decimal(s) / Q96) ** 2 * Decimal(10) ** 12)
print(f"block {block}: pool tick {tick} ({price(sqrt):,.2f} USDC per ETH), Chainlink tick {ref_tick} ({price(sqrt_ref):,.2f}), "
      f"gap {gap} (limit {st['offsetMax']}): joins {'OPEN' if near else 'PAUSED'}")
print(f"range [{lower}, {upper}] {'inside' if inside else 'NOT inside'} the bounds around Chainlink's tick; active liquidity {liq:,}; "
      f"Chainlink's price {now - updated} s old (limit {st['maxAge']})")
if direction == "usdc_in":
    print(f"plan: USDC in up to Chainlink's price: about {need:,} units needed in range, at most {max_in:,} (fee cap {fee_cap} pips + a tenth)")
elif direction == "eth_in":
    print(f"plan: ETH in down to Chainlink's price: about {need:,} wei needed in range, at most {max_in:,} wei")
if blocked:
    print("refused: " + blocked)
PY
}

field() { python3 -c "import json,sys;print(json.load(open('$PLAN'))[sys.argv[1]])" "$1"; }

# One transaction. $1 = the node, $2 = "fork" or the nonce to send at, $3 = the step's name, then the cast send arguments.
# Prints "name status block gasUsed hash" and stops unless the receipt's status is 1.
tx() {
  local node="$1" how="$2" name="$3"; shift 3
  local auth=() out
  if [ "$how" = fork ]; then
    auth=(--from "$DEPLOYER" --unlocked)
  else
    local limit
    limit="$(python3 -c "import json;print(json.load(open('$GAS'))['$name'] * 2)")"
    auth=(--account "$ACCOUNT" --from "$DEPLOYER" --nonce "$how" --gas-limit "$limit")
  fi
  out="$(cast send --rpc-url "$node" "${auth[@]}" --json "$@")" || stop "$name was not sent or not mined: $out"
  python3 - "$name" "$out" <<'PY'
import json, sys
name, r = sys.argv[1], json.loads(sys.argv[2])
line = f"{name} status {int(r['status'], 16)} block {int(r['blockNumber'], 16)} gas {int(r['gasUsed'], 16)} {r['transactionHash']}"
print(line)
sys.exit(0 if int(r["status"], 16) == 1 else f"STOP {name} reverted on chain: {line}")
PY
}

# The steps of the plan in $PLAN, on one node. $1 = the node, $2 = "fork" or the first nonce.
steps() {
  local node="$1" how="$2" k=0 dir max sqrt_ref
  dir="$(field direction)"; max="$(field maxIn)"; sqrt_ref="$(field sqrtRef)"
  # the k-th step's nonce (k counts in this function, never inside a $(...), which would lose the count)
  at() { if [ "$how" = fork ]; then echo fork; else echo $((how + k)); fi; }
  if [ "$dir" = usdc_in ]; then
    tx "$node" "$(at)" approve "$USDC" 'approve(address,uint256)' "$ROUTER" "$max"; k=$((k + 1))
    tx "$node" "$(at)" swap "$ROUTER" "$SWAP_SIG" "$KEY" "(false,-$max,$sqrt_ref)" "(false,false)" 0x; k=$((k + 1))
  elif [ "$dir" = eth_in ]; then
    tx "$node" "$(at)" swap "$ROUTER" "$SWAP_SIG" "$KEY" "(true,-$max,$sqrt_ref)" "(false,false)" 0x --value "$max"; k=$((k + 1))
  fi
  if [ "$(field pokeEth)" = True ]; then
    tx "$node" "$(at)" recentre "$ROUTER" "$SWAP_SIG" "$KEY" "(true,-$POKE,$(field pokeLimit))" "(false,false)" 0x --value "$POKE"; k=$((k + 1))
  else
    tx "$node" "$(at)" approve "$USDC" 'approve(address,uint256)' "$ROUTER" "$POKE"; k=$((k + 1))
    tx "$node" "$(at)" recentre "$ROUTER" "$SWAP_SIG" "$KEY" "(false,-$POKE,$(field pokeLimit))" "(false,false)" 0x; k=$((k + 1))
  fi
  if [ "$dir" = usdc_in ] || [ "$(field pokeEth)" = False ]; then
    tx "$node" "$(at)" unapprove "$USDC" 'approve(address,uint256)' "$ROUTER" 0
  fi
}

count() {
  local n=1
  if [ "$(field direction)" = usdc_in ]; then n=$((n + 3)); elif [ "$(field direction)" = eth_in ]; then n=$((n + 1)); fi
  if [ "$(field pokeEth)" = False ]; then n=$((n + 2)); fi
  echo "$n"
}

# The read after a run: joins open, the range inside the bounds, nothing left approved, every step in its own block.
verdict() {
  plan "$1" >/dev/null
  python3 - "$PLAN" "$2" <<'PY'
import json, sys
p, log = json.load(open(sys.argv[1])), open(sys.argv[2]).read().split("\n")
blocks = [int(l.split()[4]) for l in log if " status " in l]
bad = []
if not p["near"]: bad.append(f"the gap is {p['gap']} ticks, over the limit {p['offsetMax']}")
if not p["inside"]: bad.append(f"the range [{p['lower']}, {p['upper']}] is not inside the bounds around Chainlink's tick {p['refTick']}")
if p["liquidity"] == 0: bad.append("the range holds no liquidity: the hook is left with one coin")
if p["allowance"] != 0: bad.append(f"{p['allowance']} USDC units are still approved to the router")
if blocks != sorted(set(blocks)): bad.append(f"two steps share a block: {blocks}")
print(f"after: gap {p['gap']} (limit {p['offsetMax']}), range [{p['lower']}, {p['upper']}], active liquidity {p['liquidity']:,}, "
      f"deployer holds {p['usdc']:,} USDC units and {p['eth']:,} wei")
for b in bad: print("STOP " + b)
sys.exit(1 if bad else 0)
PY
}

fork_up() {
  pgrep -fl 'anvil|forge (test|build|script)|vitest|next build' | grep -v pgrep && stop "another heavy job is running (one at a time)"
  local port=8548
  anvil --fork-url "$RPC" --port "$port" --auto-impersonate --silent & apid=$!
  trap 'kill $apid 2>/dev/null || true' EXIT
  for _ in $(seq 1 40); do cast chain-id --rpc-url "http://127.0.0.1:$port" >/dev/null 2>&1 && break; sleep 0.5; done
  local_rpc="http://127.0.0.1:$port"
  case "$(cast rpc web3_clientVersion --rpc-url "$local_rpc")" in *anvil*) ;; *) stop "the local node is not anvil";; esac
}

rehearse() {
  echo "== the plan, on the live chain"
  plan "$RPC"
  if [ "$(field direction)" = none ] && [ "$(field inside)" = True ]; then echo "nothing to send: joins are open and the range is in place"; exit 0; fi
  [ -z "$(field blocked)" ] || stop "nothing is sent (see 'refused' above)"
  local dir max
  dir="$(field direction)"; max="$(field maxIn)"
  if [ "$dir" = usdc_in ]; then [ "$(field usdc)" -ge "$max" ] || stop "the deployer holds $(field usdc) USDC units, the plan may take $max"; fi
  # ETH for what goes in (step 2 when ETH goes in, step 3 always) plus 0.001 ETH for the network fees
  local eth_need=$((POKE + 1000000000000000))
  if [ "$dir" = eth_in ]; then eth_need=$((eth_need + max)); fi
  python3 -c "import sys;sys.exit(int($(field eth) < $eth_need))" || stop "the deployer holds $(field eth) wei, the plan may take $eth_need"
  cp "$PLAN" .forge/nudge-plan-live.json
  echo "== the same steps on a local fork of the live chain at its head"
  fork_up
  steps "$local_rpc" fork | tee .forge/nudge-fork.log
  python3 - .forge/nudge-fork.log "$GAS" <<'PY'
import json, sys
gas = {l.split()[0]: int(l.split()[6]) for l in open(sys.argv[1]) if " status " in l}
json.dump(gas, open(sys.argv[2], "w"))
PY
  verdict "$local_rpc" .forge/nudge-fork.log || stop "the fork run did not open joins: nothing is sent"
  cp .forge/nudge-plan-live.json "$PLAN" # the live steps use the live plan, not the fork's after-state
  kill "$apid" 2>/dev/null || true; trap - EXIT
}

case "${1:-}" in
  read) plan "$RPC" ;;
  check)
    rehearse
    echo "check done: on a fork of block $(field block) the $(count) steps open joins; live sends them with each limit the fork's gas x 2: $(cat "$GAS")"
    ;;
  live)
    [ "$(cast chain-id --rpc-url "$RPC")" = 1301 ] || stop "the RPC is not Unichain Sepolia"
    latest="$(cast nonce "$DEPLOYER" --rpc-url "$RPC")"
    pending="$(cast nonce "$DEPLOYER" --block pending --rpc-url "$RPC")"
    [ "$latest" = "$pending" ] || stop "deployer nonce is latest $latest / pending $pending: a send is still waiting"
    rehearse
    [ -t 0 ] || stop "a live run needs a terminal"
    printf 'Type SEND to send %s transactions from %s on Unichain Sepolia, nonces %s on: ' "$(count)" "$DEPLOYER" "$latest"
    read -r word
    [ "$word" = SEND ] || stop "not sent"
    [ "$(cast nonce "$DEPLOYER" --block pending --rpc-url "$RPC")" = "$latest" ] || stop "the nonce moved while you read: nothing sent"
    steps "$RPC" "$latest" | tee .forge/nudge-live.log
    verdict "$RPC" .forge/nudge-live.log || stop "the steps were mined but the read above is not what the fork showed: paste the output"
    echo "live done: joins are open on the money page"
    ;;
  *) sed -n 2,30p "$self"; exit 1 ;;
esac
