#!/usr/bin/env bash
# Mandate on Ethereum, Base, Unichain, Arc and Ink, the main networks: the Safe, the price source it owns, the hook, the stats helper,
# then the chain's pool. script/MainnetKit.s.sol holds what is sent; this file decides when (plan 08 part Q).
#
#   bash script/mainnet.sh <chain> check        sends nothing: committed tree, chain, the deployer's nonce now, stage 1 on a local
#                                               fork of the live chain, the live node's gas for it; writes what the rehearsal put
#                                               where into deployments/<id>.rehearsal.json (commit it before the live stage)
#   bash script/mainnet.sh <chain> check pool   sends nothing: stage 1 (or the live kit, once sent), a day passed, stage 2 with the
#                                               real split file, and a swap each way through the new pool, all on a local fork
#                                               (live kit runs check itself, and commits the new pin, when the pin is missing or stale:
#                                               what gets deployed changed since it, or the nonce moved; every address follows)
#   bash script/mainnet.sh <chain> live kit     SENDS stage 1 (14 transactions, 15 on Ethereum and Base): six linked libraries,
#                                               the Safe, the source, the hook mined for 0x28C8, the stats helper, through the Safe
#                                               the pool's two coins with their Chainlink feeds, the pot (HumanRebate, plan 08 part
#                                               R), which the pool's lists name at open, and last the tip jar (TipJar: the daily
#                                               draw on Ethereum and Base, DONATE only on Unichain, Arc, Ink) and, on Ethereum and
#                                               Base, the floor helper (FloorToDollars); verifies every contract on Sourcify and on
#                                               the chain's Etherscan, Blockscout on Ink (the explorers the Uniswap hooklist reads;
#                                               HOOKLIST.md)
#   (wait a day: a coin the source lists counts a day after it is added)
#   bash script/mainnet.sh <chain> live pool    SENDS stage 2 (2 transactions): the pool opened EMPTY with the pot at 1,000 of
#                                               10,000 on both lists, then through the Safe the pot's terms (a tenth of the lowest
#                                               fee, 5 dollars' worth of each coin a day). Anyone fills it through JOIN. With
#                                               SEED0 and SEED1 set, also the coins' approvals and a seed from the deployer (4
#                                               transactions with ETH, 5 on Arc)
#   bash script/mainnet.sh <chain> read         sends nothing: reads the deployment back from the chain
#   bash script/mainnet.sh <chain> sourcify     sends nothing: asks Sourcify whether every contract is verified
#   bash script/mainnet.sh <chain> explorer     sends no transaction: verifies on Etherscan (Blockscout on Ink) any contract of
#                                               stage 1 not verified there yet (or, where the key's plan does not cover the
#                                               chain, writes the files for Etherscan's own Verify and Publish page into
#                                               .forge/verify-json/<id>/)
#   FUND_WEI=<wei> bash script/mainnet.sh ethereum check draw
#                                               sends nothing (plan 08 R4, G-D1, G-D2): on a local fork of Ethereum, one whole day
#                                               simulated (script/EthereumDraw.s.sol rehearseDraw), then the 5 sends of live draw
#                                               broadcast on the fork, the Safe's batch file sent from the Safe there, both
#                                               verification payloads built; writes .forge/draw-rehearsed.json (nonce plan, gas,
#                                               spend ceiling). Needs AWS (the KMS issuer) and the Access0x1 repository (the badge)
#   FUND_WEI=<wei> bash script/mainnet.sh ethereum live draw
#                                               SENDS 5 (G-D5): CredentialSbt (admin the Safe), HumanCheck, createSubscription,
#                                               fundSubscriptionWithNative{FUND_WEI}, addConsumer(the tip jar); verifies both
#                                               contracts on Sourcify and Etherscan; writes "draw" into deployments/1.mandate.json;
#                                               prints the Safe's batch. Refuses unless check draw ran at this nonce and commit
#   bash script/mainnet.sh ethereum verify draw sends no transaction: verifies the badges and the check again
#   bash script/mainnet.sh ethereum safe draw   sends nothing: the Safe's batch (grant ISSUER_ROLE, setHuman, setSubscription)
#                                               as the Transaction Builder's file .forge/draw-safe-batch.json, from the live addresses
# <chain> is ethereum, base, unichain, arc or ink.
#
# The split (the wallets and their basis points) is read from a PRIVATE file, never from this repository:
#   SPLIT_FILE (default ~/.config/estate/mandate-split-<id>.json), shaped like script/mandate-split.example.json.
# No seed by default: the pool opens empty (the deployer buys nothing). SEED0 and SEED1, set together, are the most a seed from the
# deployer may take, in raw units: SEED0 of coin0 (ETH in wei; USDC on Arc, 6 decimals) and SEED1 of coin1 (USDC, or EURC on Arc). The deployer is the keystore account ACCOUNT (default "default", 0xA121...8D73).
# The live kit refuses unless the deployer's nonce, latest AND pending, is the one deployments/<id>.rehearsal.json was rehearsed at
# (every address follows from it), and the run itself stops before sending if the source, the hook, the stats helper, the pot, the
# tip jar or the floor helper would land anywhere else. Each live stage needs a terminal, the typed word SEND, then the keystore password.
# If a live stage stops part way, do not run it again: paste the output.
set -euo pipefail
self="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"
cd "$(dirname "$self")/.."

CHAIN="${1:-}"
shift || true
case "$CHAIN" in
  ethereum) ID=1;    DEFAULT_RPC=https://ethereum-rpc.publicnode.com; COIN=ETH;  OP=0
            MANAGER=0x000000000004444c5dc75cB358380D2e3dE08A90; C0=0x0000000000000000000000000000000000000000; C1=0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48
            REHEARSAL_SEEDS="SEED0=30000000000000000 SEED1=60000000";;
  base)     ID=8453; DEFAULT_RPC=https://mainnet.base.org; COIN=ETH; OP=1
            MANAGER=0x498581fF718922c3f8e6A244956aF099B2652b2b; C0=0x0000000000000000000000000000000000000000; C1=0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913
            REHEARSAL_SEEDS="SEED0=30000000000000000 SEED1=60000000";;
  unichain) ID=130;  DEFAULT_RPC=https://mainnet.unichain.org; COIN=ETH; OP=1
            MANAGER=0x1F98400000000000000000000000000000000004; C0=0x0000000000000000000000000000000000000000; C1=0x078D782b760474a361dDA0AF3839290b0EF57AD6
            REHEARSAL_SEEDS="SEED0=30000000000000000 SEED1=60000000";;
  arc)      ID=5042; DEFAULT_RPC=https://rpc.mainnet.arc.io; COIN=USDC; OP=0
            MANAGER=0x8366a39CC670B4001A1121B8F6A443A643e40951; C0=0x3600000000000000000000000000000000000000; C1=0xbEf5f6d51CB62b58e6A8f77868681825C6fe21c1
            REHEARSAL_SEEDS="SEED0=50000000 SEED1=50000000";;
  ink)      ID=57073; DEFAULT_RPC=https://rpc-gel.inkonchain.com; COIN=ETH; OP=1
            MANAGER=0x360E68faCcca8cA495c1B759Fd9EEe466db9FB32; C0=0x0000000000000000000000000000000000000000; C1=0x2D270e6886d130D724215A266106e6832161EAEd
            REHEARSAL_SEEDS="SEED0=30000000000000000 SEED1=60000000";;
  *) echo "usage: bash script/mainnet.sh ethereum|base|unichain|arc|ink check | check pool | live kit | live pool | read | sourcify | explorer; ethereum only: check draw | live draw | verify draw | safe draw" >&2; exit 2;;
esac

EXPLORER=Etherscan; [ "$ID" = 57073 ] && EXPLORER=Blockscout  # Etherscan's API does not list Ink (57073)
RPC="${RPC_URL:-$DEFAULT_RPC}"
ACCOUNT="${ACCOUNT:-default}"
DEPLOYER=0xA121e1eF31BbF0826aa67dc01e7977e80Af58D73
SPLIT_FILE="${SPLIT_FILE:-$HOME/.config/estate/mandate-split-$ID.json}"
SCRIPT=script/MainnetKit.s.sol:MainnetKit
PIN=deployments/$ID.rehearsal.json         # what the rehearsal put where (public: addresses, nonces, gas)
STATE=deployments/$ID.mandate.json         # what the live stages sent (public: addresses, pool id, hashes)
KIT_RECORD=broadcast/MainnetKit.s.sol/$ID/kit-latest.json
POOL_RECORD=broadcast/MainnetKit.s.sol/$ID/pool-latest.json  # holds the split's addresses: never committed
LOCAL_DIR=broadcast/local/MainnetKit.s.sol/$ID

stop() { echo "STOP: $*" >&2; exit 1; }
lower() { tr '[:upper:]' '[:lower:]'; }
same() { [ "$(echo "$1" | lower)" = "$(echo "$2" | lower)" ]; }
add() { python3 -c "import sys;print(sum(int(x) for x in sys.argv[1:]))" "$@"; }  # token amounts pass bash's 64 bits
jget() { python3 -c "import json,sys;print(json.load(open(sys.argv[1]))[sys.argv[2]])" "$1" "$2"; }

# forge builds the files on disk, not the commit: a send from a half-edited tree deploys code no commit holds
clean() {
  local dirty
  dirty="$(git status --porcelain -- src script/MainnetKit.s.sol script/utils script/mainnet.sh foundry.toml foundry.lock lib remappings.txt "$@")"
  [ -z "$dirty" ] || stop "uncommitted changes in what gets deployed:
$dirty"
  echo "ok   src, the deploy script and foundry.toml are committed ($(git rev-parse --short HEAD))"
}

on_chain() {
  [ "$(cast chain-id --rpc-url "$1")" = "$ID" ] || stop "the RPC is not $CHAIN ($ID)"
}

nonce_now() {
  local latest pending
  latest="$(cast nonce "$DEPLOYER" --rpc-url "$RPC")"
  pending="$(cast nonce "$DEPLOYER" --block pending --rpc-url "$RPC")"
  [ "$latest" = "$pending" ] || stop "deployer nonce is latest $latest / pending $pending: wait for the pending send"
  echo "$latest"
}

# why the pin no longer describes what live kit would send, or nothing when it still does: no pin, a change in what gets deployed
# since the rehearsal, or a deployer nonce that moved (every address follows from it)
pin_stale() {
  local commit n
  [ -f "$PIN" ] || { echo "no $PIN yet"; return; }
  commit="$(jget "$PIN" rehearsedAtCommit)"
  git cat-file -e "$commit^{commit}" 2>/dev/null || { echo "the pin's commit ${commit:0:7} is not in this repository"; return; }
  git diff --quiet "$commit" HEAD -- src script/MainnetKit.s.sol script/utils script/mainnet.sh foundry.toml foundry.lock lib remappings.txt \
    || { echo "what gets deployed changed since the rehearsal at ${commit:0:7}"; return; }
  n="$(nonce_now)" || { echo "the deployer has a send pending"; return; }
  [ "$n" = "$(jget "$PIN" nonceKit)" ] || echo "the deployer's nonce is $n, the rehearsal ran at $(jget "$PIN" nonceKit)"
}

# the deployer's gas coin against the most stage 1 may cost: the fork's gas at twice the live gas price, plus the L1 data fee's
# allowance on Base and Unichain (refused below it on the live chain, so a send never stops half way for gas)
ceiling() {
  local gas="$1" wei price need
  wei="$(cast balance "$DEPLOYER" --rpc-url "$RPC")"
  price="$(cast gas-price --rpc-url "$RPC")"
  need="$(python3 -c "print($gas * $price * 2 + ($OP * 300000000000000))")"
  echo "ok   deployer holds $(cast from-wei "$wei") $COIN on $CHAIN; stage 1 may cost up to $(cast from-wei "$need") $COIN ($gas gas at twice $(cast from-wei "$price" gwei) gwei$([ "$OP" = 1 ] && echo ', plus 0.0003 ETH for the L1 data fee'))"
  [ "$(python3 -c "print(int($wei >= $need))")" = 1 ] || {
    [ "${2:-}" = live ] && stop "the deployer holds under $(cast from-wei "$need") $COIN on $CHAIN: send $COIN to $DEPLOYER on $CHAIN first"
    echo "NOTE the deployer holds under that on $CHAIN: the live stage refuses until $COIN is sent to it there (the fork gives itself gas)"
  }
}

confirm() {
  [ -t 0 ] || stop "a live stage needs a terminal"
  printf 'Type SEND to send %s from %s on %s (%s, the MAIN network): ' "$1" "$DEPLOYER" "$CHAIN" "$ID"
  read -r word
  [ "$word" = SEND ] || stop "not sent"
}

# the split from the private file, checked, as the three variables the script reads (or five stand-ins for a rehearsal)
split_env() {
  python3 - "$SPLIT_FILE" "${1:-live}" <<'PY2'
import json, os, re, sys
path, mode = sys.argv[1:3]
if not os.path.exists(path):
    if mode == "live":
        sys.exit(f"STOP: no split file at {path} (see script/mandate-split.example.json)")
    print("export SPLIT_TO=" + ",".join(f"0x50000000000000000000000000000000000000{i:02x}" for i in range(1, 6)))
    print("export SPLIT_BPS=2000,2000,2000,2000,2000 SHARE_BPS=1000")
    print("echo 'note the rehearsal uses five STAND-IN wallets: the live stage refuses without the split file' >&2")
    sys.exit(0)
d = json.load(open(path))
w = d.get("wallets") or []
share = d.get("shareBps")
bad = []
if not 1 <= len(w) <= 8: bad.append(f"{len(w)} wallets (1 to 8)")
seen = set()
for i, x in enumerate(w, 1):
    a, b = str(x.get("to", "")), x.get("bps")
    if not re.fullmatch(r"0x[0-9a-fA-F]{40}", a) or int(a, 16) == 0: bad.append(f"wallet {i}: {a!r} is not an address")
    elif a.lower() in seen: bad.append(f"wallet {i} repeats {a}")
    seen.add(a.lower())
    if not isinstance(b, int) or b <= 0: bad.append(f"wallet {i}: bps {b!r}")
if sum(x.get("bps", 0) for x in w if isinstance(x.get("bps"), int)) != 10000: bad.append("the bps do not sum to 10,000")
if not isinstance(share, int) or not 1 <= share <= 3000: bad.append(f"shareBps {share!r} (1 to 3,000)")
if bad: sys.exit("STOP: split file " + path + ": " + "; ".join(bad))
print("export SPLIT_TO=" + ",".join(x["to"] for x in w))
print("export SPLIT_BPS=" + ",".join(str(x["bps"]) for x in w) + f" SHARE_BPS={share}")
print(f"echo 'ok   split: {len(w)} wallets from {path}, {share} bps of the swap fees to the same wallets' >&2")
PY2
}

# the seed: none by default, and the pool opens EMPTY (owner, 2026-11-22: the deployer buys nothing; anyone fills the pool through the
# public JOIN). SEED0 and SEED1 set together give it a seed from the deployer's own coins. On a fork, an empty pool is then joined by a
# stand-in provider with the rehearsal's amounts (JOIN0, JOIN1), so the swaps and gate G-R3 still run.
seeds() {
  if [ -z "${SEED0:-}" ] && [ -z "${SEED1:-}" ]; then SEED0=0 SEED1=0; fi
  { [ -n "${SEED0:-}" ] && [ -n "${SEED1:-}" ]; } || stop "set both SEED0 and SEED1, or neither (the pool then opens empty)"
  export SEED0 SEED1
  if [ "$SEED0" = 0 ] && [ "$SEED1" = 0 ]; then
    EMPTY=1
    echo "ok   the pool opens EMPTY: no seed, the deployer buys nothing; anyone fills it through JOIN"
    if [ "${1:-}" != live ]; then
      eval "$(echo "$REHEARSAL_SEEDS" | sed 's/SEED/JOIN/g')"; export JOIN0 JOIN1
      echo "note on the fork a stand-in provider ($STRANGER, no part in the kit) then joins with JOIN0=$JOIN0 JOIN1=$JOIN1"
    fi
  else
    { [ "$SEED0" != 0 ] && [ "$SEED1" != 0 ]; } || stop "SEED0 and SEED1: both set, or both 0"
    EMPTY=0
    echo "ok   the pool opens with a seed of at most $SEED0 of coin0 and $SEED1 of coin1"
  fi
}

# the fork's stand-in for any provider: an address no key of ours controls (keccak of a label), impersonated on the fork only
STRANGER="0x$(cast keccak 'mandate.any-provider' | cut -c27-66)"
fund_stranger() {
  cast rpc anvil_setBalance "$STRANGER" 0x8AC7230489E80000 --rpc-url "$local_rpc" >/dev/null
  if ! same "$C0" 0x0000000000000000000000000000000000000000; then
    cast send "$C0" 'transfer(address,uint256)' "$STRANGER" "$JOIN0" --from "$MANAGER" --unlocked --rpc-url "$local_rpc" >/dev/null \
      || stop "the fork could not move coin0 to the stand-in provider"
  fi
  cast send "$C1" 'transfer(address,uint256)' "$STRANGER" "$JOIN1" --from "$MANAGER" --unlocked --rpc-url "$local_rpc" >/dev/null \
    || stop "the fork could not move coin1 to the stand-in provider"
  echo "note the fork gives the stand-in provider its coins from the PoolManager (fork only)"
}

# the deployer's coins against the seed (refused below them on the live chain)
holdings() {
  local rpc="$1" have
  [ "${EMPTY:-0}" = 1 ] && { echo "ok   no seed: the pool opens empty and the deployer needs gas only"; return 0; }
  if same "$C0" 0x0000000000000000000000000000000000000000; then
    have="$(cast balance "$DEPLOYER" --rpc-url "$rpc")"
  else
    have="$(cast call "$C0" 'balanceOf(address)(uint256)' "$DEPLOYER" --rpc-url "$rpc" | cut -d' ' -f1)"
  fi
  [ "$(python3 -c "print(int($have >= $SEED0))")" = 1 ] || stop "the deployer holds $have of coin0, the seed needs $SEED0"
  have="$(cast call "$C1" 'balanceOf(address)(uint256)' "$DEPLOYER" --rpc-url "$rpc" | cut -d' ' -f1)"
  [ "$(python3 -c "print(int($have >= $SEED1))")" = 1 ] || stop "the deployer holds $have of coin1, the seed needs $SEED1"
  echo "ok   deployer holds the seed: at least $SEED0 of coin0 and $SEED1 of coin1"
}

# a local fork of the live chain at its head; a rehearsal never writes into the live records
fork_up() {
  local port=8551
  anvil --fork-url "$RPC" --port "$port" --auto-impersonate --silent & apid=$!
  trap 'kill $apid 2>/dev/null || true; rm -rf broadcast/local/MainnetKit.s.sol .forge/cache/local' EXIT
  for _ in $(seq 1 60); do cast chain-id --rpc-url "http://127.0.0.1:$port" >/dev/null 2>&1 && break; sleep 0.5; done
  local_rpc="http://127.0.0.1:$port"
  case "$(cast rpc web3_clientVersion --rpc-url "$local_rpc")" in *anvil*) ;; *) stop "the local node is not anvil";; esac
  on_chain "$local_rpc"
  # the pot's credits are read from the fork's first own block on (gate G-R3): every block in that range is local, so the read never
  # goes to the public endpoint (mainnet.base.org answered 429 to a range starting at the forked block, 2026-11-21)
  fork_block="$(( $(cast block-number --rpc-url "$local_rpc") + 1 ))"
  export FOUNDRY_BROADCAST=broadcast/local FOUNDRY_CACHE_PATH=.forge/cache/local
  # the fork gives the deployer gas (on the fork only: the live stage refuses without the deployer's own)
  cast rpc anvil_setBalance "$DEPLOYER" 0x8AC7230489E80000 --rpc-url "$local_rpc" >/dev/null
  echo "note the fork gives the deployer 10 $COIN of gas (fork only)"
}

# stage 1 on the fork, from the deployer's nonce now; prints what landed where
kit_on_fork() {
  local start out=.forge/mn-kit.out
  start="$(cast nonce "$DEPLOYER" --rpc-url "$local_rpc")"
  forge script "$SCRIPT" --sig 'kit()' --rpc-url "$local_rpc" --sender "$DEPLOYER" --unlocked --broadcast --slow -vv \
    > "$out" 2>&1 || { cat "$out"; stop "stage 1 failed on the fork"; }
  grep -E "^ *(CHAIN|SAFE|SOURCE|HOOK|STATS|POT|TIPJAR|FLOOR) " "$out"
  fork_safe="$(awk '$1=="SAFE"{print $2}' "$out")"; fork_source="$(awk '$1=="SOURCE"{print $2}' "$out")"
  fork_hook="$(awk '$1=="HOOK"{print $2}' "$out")"; fork_stats="$(awk '$1=="STATS"{print $2}' "$out")"
  fork_pot="$(awk '$1=="POT"{print $2}' "$out")"; fork_tipjar="$(awk '$1=="TIPJAR"{print $2}' "$out")"
  fork_floor="$(awk '$1=="FLOOR"{print $2}' "$out")"
  [ -n "$fork_tipjar" ] && [ -n "$fork_floor" ] || stop "stage 1 on the fork did not print the tip jar and the floor helper"
  rm -f "$out"
  fork_start="$start"; fork_end="$(cast nonce "$DEPLOYER" --rpc-url "$local_rpc")"
  kit_txs="$(python3 -c "import json,sys;print(len(json.load(open(sys.argv[1]))['transactions']))" "$LOCAL_DIR/kit-latest.json")"
  [ "$((fork_end - fork_start))" = "$kit_txs" ] || stop "the deployer's nonce moved $((fork_end - fork_start)) on the fork, the record holds $kit_txs transactions"
  echo "ok   stage 1 on the fork: $kit_txs transactions from nonce $fork_start (14, 15 on Ethereum and Base, when no library is on the chain yet)"
}

# The gas each stage-1 transaction may use, against the limit actually sent (read from the node by hash: forge's record shows the
# wrong limit for the Safe's calls). The need is the LIVE node's estimate for a transaction that needs nothing earlier ones leave (the
# libraries, the Safe), and the fork's own gas used for the rest. Stops if need x 1.2 > the limit sent. Prints the stage's total.
node_gas() {
  python3 - "$LOCAL_DIR/$1-latest.json" "$RPC" "$local_rpc" "$DEPLOYER" <<'PY2'
import json, subprocess, sys
path, rpc, fork, sender = sys.argv[1:5]
def rpc_call(url, method, params):
    p = subprocess.run(["cast", "rpc", method, *params, "--rpc-url", url], capture_output=True, text=True)
    return json.loads(p.stdout) if p.returncode == 0 else None
bad, total = 0, 0
txs = json.load(open(path))["transactions"]
first_source = next(i for i, t in enumerate(txs) if t.get("contractName") == "ChainlinkSource")
for i, t in enumerate(txs):
    tx = rpc_call(fork, "eth_getTransactionByHash", [t["hash"]])
    rc = rpc_call(fork, "eth_getTransactionReceipt", [t["hash"]])
    if not tx or not rc or rc.get("status") != "0x1":
        print(f"STOP the fork has no good receipt for transaction {i}"); bad = 1; continue
    limit, used = int(tx["gas"], 16), int(rc["gasUsed"], 16)
    total += used
    what = t.get("function") or t.get("contractName") or t["transactionType"]
    need, src = used, "fork used"
    if i < first_source:  # the libraries and the Safe: nothing they need is made earlier in the stage, so the live node prices them
        where = ["--create", t["transaction"]["input"]] if t["transaction"].get("to") is None else [t["transaction"]["to"], t["transaction"]["input"]]
        p = subprocess.run(["cast", "estimate", "--from", sender, "--rpc-url", rpc, *where], capture_output=True, text=True)
        if p.returncode != 0:
            print(f"STOP the live node refused {what} (transaction {i}): {p.stderr.strip()[:160]}"); bad = 1; continue
        need, src = max(int(p.stdout.strip()), used), "live node"
    fits = need * 12 // 10 <= limit
    bad |= not fits
    print(f"{'ok  ' if fits else 'STOP'} tx {i:>2} {what[:34]:34} needs {need:>9,} ({src}), limit sent {limit:>9,}")
print(f"ok   stage total {total:,} gas")
print(f"GAS_TOTAL {total}")
sys.exit(bad)
PY2
}

# the gas each transaction of a fork stage used, read from the fork's receipts (what a live stage pays at the chain's gas price)
used_gas() {
  python3 - "$LOCAL_DIR/$1-latest.json" "$local_rpc" <<'PY2'
import json, subprocess, sys
path, fork = sys.argv[1:3]
total = 0
for t in json.load(open(path))["transactions"]:
    p = subprocess.run(["cast", "rpc", "eth_getTransactionReceipt", t["hash"], "--rpc-url", fork], capture_output=True, text=True)
    used = int(json.loads(p.stdout)["gasUsed"], 16)
    total += used
    print(f"ok   {(t.get('function') or t.get('contractName') or '')[:40]:40} used {used:>9,} gas")
print(f"ok   stage total {total:,} gas")
print(f"GAS_TOTAL {total}")
PY2
}

# the rehearsal's addresses, nonces and gas, for the live stage to hold itself to
write_pin() {
  python3 - "$PIN" "$ID" "$CHAIN" "$(git rev-parse HEAD)" "$(cast block-number --rpc-url "$RPC")" "$DEPLOYER" \
    "$fork_start" "$fork_end" "$fork_safe" "$fork_source" "$fork_hook" "$fork_stats" "$fork_pot" "$fork_tipjar" "$fork_floor" "$1" \
    .forge/mn-code.json <<'PY2'
import json, sys
path, cid, name, commit, block, deployer, n0, n1, safe, source, hook, stats, pot, tipjar, floor, gas, code = sys.argv[1:]
json.dump({"chainId": int(cid), "chain": name, "rehearsedAtCommit": commit, "rehearsedAtBlock": int(block), "deployer": deployer,
           "nonceKit": int(n0), "nonceKitEnd": int(n1), "safe": safe, "source": source, "hook": hook, "stats": stats, "pot": pot,
           "tipJar": tipjar, "floor": floor, "kitGas": int(gas), "code": json.load(open(code))}, open(path, "w"), indent=2)
open(path, "a").write("\n")
print("wrote", path)
PY2
}

# stage 1's public record into deployments/<id>.mandate.json
write_kit() {
  python3 - "$KIT_RECORD" "$STATE" "$PIN" <<'PY2'
import json, sys
rec_path, state_path, pin_path = sys.argv[1:4]
rec, pin = json.load(open(rec_path)), json.load(open(pin_path))
r = rec["returns"]
got = {k: r[k]["value"] for k in ("safe", "source", "hook", "stats", "pot", "tipJar", "floor")}
for k, g in got.items():
    if g.lower() != pin[k].lower():
        sys.exit(f"STOP: stage 1's record names the {k} {g}, the rehearsal put it at {pin[k]}; nothing written")
state = {"chainId": pin["chainId"], "chain": pin["chain"], "deployer": rec["transactions"][0]["transaction"]["from"],
         "commit": rec.get("commit"), **got, "libraries": rec.get("libraries", []),
         "kitTransactions": [{"hash": t["hash"], "contract": t.get("contractName"), "address": t.get("contractAddress"),
                              "function": t.get("function")} for t in rec["transactions"]]}
json.dump(state, open(state_path, "w"), indent=2)
open(state_path, "a").write("\n")
print("wrote", state_path)
PY2
}

# the pool's id into deployments/<id>.mandate.json (never the split's addresses: those are on chain only)
write_pool() {
  python3 - "$POOL_RECORD" "$STATE" "$C0" "$C1" <<'PY2'
import json, sys
rec_path, state_path, c0, c1 = sys.argv[1:5]
rec = json.load(open(rec_path))
state = json.load(open(state_path))
state["pool"] = {"poolId": rec["returns"]["id"]["value"], "currency0": c0, "currency1": c1, "fee": "0x800000", "tickSpacing": 10,
                 "transactions": [t["hash"] for t in rec["transactions"]]}
json.dump(state, open(state_path, "w"), indent=2)
open(state_path, "a").write("\n")
print("wrote", state_path)
PY2
}

# a day later on the fork, and every feed with a fresh answer: the USDC / USD feeds print once a day, so a day ahead most real feeds
# are past the pool's maxAge; the rehearsal puts script/utils/FreshFeed.sol's code at each such feed's address holding that feed's own
# last answer (FORK ONLY, said aloud)
fresh_feeds() {
  cast rpc evm_increaseTime 86460 --rpc-url "$local_rpc" >/dev/null
  cast rpc evm_mine --rpc-url "$local_rpc" >/dev/null
  local code feed answer dec round updated now source desc
  code="$(forge inspect script/utils/FreshFeed.sol:FreshFeed deployedBytecode)"
  now="$(cast block latest --field timestamp --rpc-url "$local_rpc")"
  source="$(cast call "$1" 'sources()(address)' --rpc-url "$local_rpc")"
  for coin in "$C0" "$C1"; do
    feed="$(cast call "$source" 'feeds(address)(address,uint8,uint8,uint64)' "$coin" --rpc-url "$local_rpc" | head -1)"
    read -r round answer _ updated _ <<< "$(cast call "$feed" 'latestRoundData()(uint80,int256,uint256,uint256,uint80)' --rpc-url "$local_rpc" | awk '{print $1}' | tr '\n' ' ')"
    if [ $((now - updated)) -le 3600 ]; then echo "ok   feed $feed printed $((now - updated)) s ago on the fork: kept"; continue; fi
    dec="$(cast call "$feed" 'decimals()(uint8)' --rpc-url "$local_rpc")"
    desc="$(cast call "$feed" 'description()(string)' --rpc-url "$local_rpc" | tr -d '"')"
    cast rpc anvil_setCode "$feed" "$code" --rpc-url "$local_rpc" >/dev/null
    cast rpc anvil_setStorageAt "$feed" 0x3 "$(python3 -c "import sys;b=sys.argv[1].encode();assert len(b)<32;print('0x'+(b.ljust(31,b'\\0')+bytes([2*len(b)])).hex())" "$desc")" --rpc-url "$local_rpc" >/dev/null
    cast rpc anvil_setStorageAt "$feed" 0x0 "$(cast to-uint256 "$answer")" --rpc-url "$local_rpc" >/dev/null
    cast rpc anvil_setStorageAt "$feed" 0x1 "$(cast to-uint256 "$dec")" --rpc-url "$local_rpc" >/dev/null
    cast rpc anvil_setStorageAt "$feed" 0x2 "$(cast to-uint256 "$round")" --rpc-url "$local_rpc" >/dev/null
    echo "NOTE feed $feed ($desc) last printed $((now - updated)) s before the fork's clock (a day ahead): the FORK ONLY answers its last real answer $answer now"
  done
}

# the deployer's seed on the fork: ETH by the fork's own balance, the coins from the PoolManager's balance (FORK ONLY: the live stage
# needs the owner's own coins)
fund_on_fork() {
  cast rpc anvil_setBalance "$MANAGER" 0xDE0B6B3A7640000 --rpc-url "$local_rpc" >/dev/null
  if ! same "$C0" 0x0000000000000000000000000000000000000000; then
    cast send "$C0" 'transfer(address,uint256)' "$DEPLOYER" "$(add "$SEED0" 10000000)" --from "$MANAGER" --unlocked --rpc-url "$local_rpc" >/dev/null \
      || stop "the fork could not move coin0 from the PoolManager"
  fi
  cast send "$C1" 'transfer(address,uint256)' "$DEPLOYER" "$(add "$SEED1" 10000000)" --from "$MANAGER" --unlocked --rpc-url "$local_rpc" >/dev/null \
    || stop "the fork could not move coin1 from the PoolManager"
  if [ "${EMPTY:-0}" = 1 ]; then echo "note the fork moves a little of each coin for the swaps from the PoolManager to the deployer (fork only)"
  else echo "note the fork moves the seed, and a little for the swaps, from the PoolManager to the deployer (fork only)"; fi
}

pool_on_fork() {
  local out=.forge/mn-pool.out
  HOOK="$1" forge script "$SCRIPT" --sig 'pool()' --rpc-url "$local_rpc" --sender "$DEPLOYER" --unlocked --broadcast --slow -vv \
    > "$out" 2>&1 || { cat "$out"; stop "stage 2 failed on the fork"; }
  grep -A1 -E "POOL_ID|SHARES" "$out"
  used_gas pool > "$out.gas"
  grep -v '^GAS_TOTAL' "$out.gas"
  pool_gas="$(awk '$1=="GAS_TOTAL"{print $2}' "$out.gas")"; rm -f "$out.gas"
  [ ! -f "$PIN" ] || python3 - "$PIN" "$pool_gas" <<'PY2'
import json, sys
path, gas = sys.argv[1], int(sys.argv[2])
pin = json.load(open(path))
pin["poolGas"] = gas
json.dump(pin, open(path, "w"), indent=2)
open(path, "a").write("\n")
print(f"ok   wrote poolGas {gas:,} into {path}")
PY2
  if [ "$EMPTY" = 1 ]; then
    grep -q OPENED_EMPTY .forge/mn-pool.out || stop "the pool did not open empty"
    fund_stranger
    HOOK="$1" forge script "$SCRIPT" --sig 'joinAny()' --rpc-url "$local_rpc" --sender "$STRANGER" --unlocked --broadcast --slow -vv \
      > "$out" 2>&1 || { cat "$out"; stop "the stand-in provider could not join the empty pool on the fork"; }
    grep -A1 JOINED "$out"
    echo "ok   an address with no part in the kit joined the empty pool through the public JOIN"
  fi
  HOOK="$1" forge script "$SCRIPT" --sig 'swaps()' --rpc-url "$local_rpc" --sender "$DEPLOYER" --unlocked --broadcast --slow -vv \
    > "$out" 2>&1 || { cat "$out"; stop "a swap through the new pool failed on the fork"; }
  grep -q "SWAPS 2" "$out" || stop "the swaps did not both run"
  # gate G-R3 (plan 08 part R2): SETTLE UP credits the share list from the swaps' fees; the pot's COLLECT must move exactly what
  # the hook logged for it, and the node must show nothing more owed to it
  FROM_BLOCK="$fork_block" HOOK="$1" forge script "$SCRIPT" --sig 'collectShare()' --rpc-url "$local_rpc" --sender "$DEPLOYER" --unlocked \
    --broadcast --slow -vv > "$out" 2>&1 || { cat "$out"; stop "gate G-R3 failed on the fork: the output above says which check"; }
  grep -E "POT_CREDIT_LOGS|POT_COLLECTED" "$out"
  local pid owed
  pid="$(grep -A1 POOL_ID "$out" | tail -1 | tr -d ' ')"
  owed="$(cast call "$1" 'owedOf(bytes32,address)(uint256,uint256)' "$pid" "$POT" --rpc-url "$local_rpc" | awk '{print $1}' | tr '\n' ' ')"
  [ "$owed" = "0 0 " ] || stop "after COLLECT the fork's hook still owes the pot $owed"
  rm -f "$out"
  echo "ok   stage 2 on the fork: the pool open with every switch on and filled (by a stand-in provider when opened empty), a swap each way through it, and the pot collected exactly its credited share (gate G-R3)"
}

# plan 13 M4: the pages' own reads on this fork, held to the contracts' answers at the same block
# (app/extend/tests/partr.fork.test.ts). The facts file names only what the kit put on the fork: no split, no key; it goes with the fork.
pages_on_fork() {
  local facts=.forge/mn-pages.json out=.forge/mn-pages.out
  # the facts are addresses and the fork's first own block only: the test reads the pool's key from the PoolManager's own Initialize log
  # from that block on (every block in that range is local, so the read never goes to the public endpoint)
  python3 - "$facts" "$ID" "$CHAIN" "$MANAGER" "$@" "$C0" "$C1" "$fork_block" <<'PY2'
import json, sys
path, cid, chain, manager, hook, pot, tipjar, floor, stats, source, safe, c0, c1, start = sys.argv[1:]
json.dump({"chainId": int(cid), "chainName": chain.capitalize() + " (a local fork)", "poolManager": manager, "hook": hook, "pot": pot,
           "tipJar": tipjar, "floor": floor, "stats": stats, "source": source, "safe": safe, "coin0": c0, "coin1": c1,
           "fromBlock": int(start)}, open(path, "w"), indent=2)
PY2
  (cd app && MANDATE_RPC_URL="$local_rpc" MANDATE_FORK_FACTS="../$facts" npx vitest run extend/tests/partr.fork.test.ts --silent=false) > "$out" 2>&1 \
    || { cat "$out"; rm -f "$facts"; stop "the pages' reads disagree with the contracts on the fork: the test above says which"; }
  grep -E "Tests |✓" "$out" | sed -E 's/0x[0-9a-fA-F]{40}/<addr>/g'
  rm -f "$facts" "$out"
  echo "ok   the pages' own reads, sentences and calls agree with the kit's contracts on the fork (plan 13 M4)"
}

read_back() {
  local rpc="$1" safe="$2" source="$3" hook="$4" stats="$5" pot="$6" tipjar="$7" floor="$8"
  [ "$(cast codesize "$hook" --rpc-url "$rpc")" -gt 0 ] || stop "no code at the hook"
  [ "$(python3 -c "print(hex(int('$hook',16) & 0x3fff))")" = 0x28c8 ] || stop "the hook's address bits are not 0x28C8"
  same "$(cast call "$hook" 'poolManager()(address)' --rpc-url "$rpc")" "$MANAGER" || stop "the hook's PoolManager"
  same "$(cast call "$hook" 'sources()(address)' --rpc-url "$rpc")" "$source" || stop "the hook's price source"
  same "$(cast call "$source" 'owner()(address)' --rpc-url "$rpc")" "$safe" || stop "the source's owner is not the Safe"
  same "$(cast call "$stats" 'hook()(address)' --rpc-url "$rpc")" "$hook" || stop "the stats helper's hook"
  echo "ok   the hook (bits 0x28C8, $CHAIN's PoolManager) names the source; the Safe owns the source; the stats helper names the hook"
  [ "$(cast codesize "$pot" --rpc-url "$rpc")" -gt 0 ] || stop "no code at the pot"
  same "$(cast call "$pot" 'hook()(address)' --rpc-url "$rpc")" "$hook" || stop "the pot's hook"
  same "$(cast call "$pot" 'safe()(address)' --rpc-url "$rpc")" "$safe" || stop "the pot's Safe"
  echo "ok   the pot $pot swaps through the hook; the Safe sets its terms; human check $(cast call "$pot" 'human()(address)' --rpc-url "$rpc")"
  # the tip jar and the floor helper, held to the kit's own read-back (MainnetKit.readParts) against this node's state
  forge script "$SCRIPT" --sig 'readParts(address,address,address,address)' "$tipjar" "$floor" "$hook" "$safe" --rpc-url "$rpc" \
    > .forge/mn-parts.out 2>&1 || { cat .forge/mn-parts.out; stop "the tip jar or the floor helper does not read back as the kit built them"; }
  grep -q PARTS_OK .forge/mn-parts.out || { cat .forge/mn-parts.out; stop "the read-back of the tip jar and the floor helper did not finish"; }
  rm -f .forge/mn-parts.out
  echo "ok   the tip jar $tipjar donates through the hook; draw coordinator $(cast call "$tipjar" 'coordinator()(address)' --rpc-url "$rpc"), confirmations $(cast call "$tipjar" 'confirmations()(uint16)' --rpc-url "$rpc"), prize coins $(cast call "$tipjar" 'coins()(address[])' --rpc-url "$rpc"); human check $(cast call "$tipjar" 'human()(address)' --rpc-url "$rpc"), VRF subscription $(cast call "$tipjar" 'subId()(uint256)' --rpc-url "$rpc" | cut -d' ' -f1)"
  if same "$floor" 0x0000000000000000000000000000000000000000; then
    echo "ok   no floor helper on $CHAIN (NFTX's flETH is not on this chain)"
  else
    echo "ok   the floor helper $floor sells into the hook's pools and unwraps flETH $(cast call "$floor" 'flEth()(address)' --rpc-url "$rpc")"
  fi
  echo "ok   the Safe $safe: owners $(cast call "$safe" 'getOwners()(address[])' --rpc-url "$rpc"), threshold $(cast call "$safe" 'getThreshold()(uint256)' --rpc-url "$rpc")"
  echo "ok   the source waits $(cast call "$source" 'wait()(uint256)' --rpc-url "$rpc" | cut -d' ' -f1) s; sequencer feed $(cast call "$source" 'sequencer()(address)' --rpc-url "$rpc")"
  for coin in "$C0" "$C1"; do
    echo "ok   source coin $coin: $(cast call "$source" 'feeds(address)(address,uint8,uint8,uint64)' "$coin" --rpc-url "$rpc" | tr '\n' ' ')"
  done
  if [ -f "$STATE" ] && python3 -c "import json,sys;sys.exit(0 if 'pool' in json.load(open('$STATE')) else 1)"; then
    pid="$(python3 -c "import json;print(json.load(open('$STATE'))['pool']['poolId'])")"
    echo "ok   pool $pid: deployer shares $(cast call "$hook" 'balanceOf(address,uint256)(uint256)' "$DEPLOYER" "$(cast to-dec "$pid")" --rpc-url "$rpc")"
    echo "ok   the pot's terms for the pool (rate, cap0, cap1): $(cast call "$pot" 'termsOf(bytes32)(uint16,uint112,uint112)' "$pid" --rpc-url "$rpc" | tr '\n' ' ')"
  fi
}

sourcify() {
  local a status bad=0
  for a in $(jget "$STATE" source) $(jget "$STATE" hook) $(jget "$STATE" stats) $(jget "$STATE" pot) $(jget "$STATE" tipJar) $(python3 -c "import json;f=json.load(open('$STATE'))['floor'];print(f if int(f,16) else '')") $(python3 -c "import json;[print(l.split(':')[-1]) for l in json.load(open('$STATE')).get('libraries',[])]"); do
    status="$(curl -sS --max-time 15 "https://sourcify.dev/server/v2/contract/$ID/$a" | python3 -c "import json,sys;d=json.load(sys.stdin);print(d.get('match') or d.get('error') or d.get('message') or 'unknown')" 2>/dev/null || echo unreachable)"
    case "$status" in exact_match|match) echo "ok   Sourcify $a: $status";; *) echo "MISS Sourcify $a: $status"; bad=1;; esac
  done
  return $bad
}

# ------------------------------------------------------------------------------------------------------------------------------
# The draw on Ethereum (plan 08 R4, gates G-D1, G-D2, G-D5): stage 1's tip jar names no human check and no VRF subscription. The
# deployer sends 5 transactions (CredentialSbt with the Safe as its admin, HumanCheck, createSubscription, fundSubscriptionWithNative,
# addConsumer); the Safe then signs one batch (grant ISSUER_ROLE to the KMS issuer, setHuman, setSubscription). script/EthereumDraw.s.sol
# holds what is sent. FUND_WEI is the subscription's balance in wei, the owner's number: no default.
DRAW_SCRIPT=script/EthereumDraw.s.sol:EthereumDraw
DRAW_REHEARSED=.forge/draw-rehearsed.json  # what check draw saw: nonce, both commits, issuer, balance, addresses, gas, ceiling
DRAW_DIR=broadcast/EthereumDraw.s.sol/$ID
DRAW_LOCAL=broadcast/local/EthereumDraw.s.sol/$ID
DRAW_SAFE_JSON=.forge/draw-safe-batch.json
ACCESS0X1_REPO="${ACCESS0X1_REPO:-$HOME/Desktop/access0x1/Access0x1}"
ISSUER_KMS_KEY_ID=75041140-3f9c-42e3-adba-e297515147a0  # alias/mandate-human-issuer, us-east-1 (toolkit knowledge/aws/kms-keys.md)
ZERO=0x0000000000000000000000000000000000000000
# reads after a live send go to the public node: Flashbots Protect (the Ethereum RPC_URL) refused the wrapper's post-send read on
# 2026-11-24 ("rpc method is not whitelisted"), so nothing after the sends reads through it
READ_RPC="${READ_RPC_URL:-$DEFAULT_RPC}"

draw_only() {
  [ "$ID" = 1 ] || stop "the draw stage is Ethereum's only (plan 08 R4)"
  [ -f "$STATE" ] || stop "no $STATE: stage 1 is not recorded"
}

clean_access0x1() {
  local dirty
  dirty="$(git -C "$ACCESS0X1_REPO" status --porcelain -- src foundry.toml foundry.lock lib remappings.txt)"
  [ -z "$dirty" ] || stop "uncommitted changes in the badge's repository $ACCESS0X1_REPO:
$dirty"
  echo "ok   the badge's repository is committed ($(git -C "$ACCESS0X1_REPO" rev-parse --short HEAD))"
}

# the issuer's address from the key service's own public key: the last 64 bytes of the key's DER form, hashed (never typed)
kms_issuer() {
  local der h
  der="$(aws kms get-public-key --region us-east-1 --key-id "$ISSUER_KMS_KEY_ID" --query PublicKey --output text | base64 -d | xxd -p | tr -d '\n')" \
    || stop "could not read the issuer key's public half from KMS"
  [ "${#der}" -ge 130 ] && [ "${der: -130:2}" = 04 ] || stop "KMS did not return an uncompressed secp256k1 key"
  h="$(cast keccak "0x${der: -128}")"
  echo "0x${h: -40}"
}

# the badge's creation code, built in its own repository
cred_code() {
  local code
  code="$(cd "$ACCESS0X1_REPO" && forge inspect src/CredentialSbt.sol:CredentialSbt bytecode 2>/dev/null | grep -E '^0x[0-9a-fA-F]+$' | tail -1)"
  [ "${#code}" -gt 1000 ] || stop "could not build CredentialSbt in $ACCESS0X1_REPO"
  echo "$code"
}

# what every draw command reads: the jar and the Safe from stage 1's record, the issuer from KMS, the badge's code, the balance
draw_env() {
  TIPJAR="$(jget "$STATE" tipJar)"; SAFE="$(jget "$STATE" safe)"
  [[ "${FUND_WEI:-}" =~ ^[1-9][0-9]*$ ]] || stop "FUND_WEI: the subscription's balance in wei (the owner's number, once G-D2 measures it)"
  ISSUER="$(kms_issuer)"
  [[ "$ISSUER" =~ ^0x[0-9a-fA-F]{40}$ ]] || stop "the issuer from KMS is not an address: $ISSUER"
  ! same "$ISSUER" "$DEPLOYER" && ! same "$ISSUER" "$SAFE" || stop "the issuer is the deployer or the Safe"
  CRED_CODE="$(cred_code)"
  export TIPJAR SAFE ISSUER CRED_CODE FUND_WEI
  echo "ok   tip jar $TIPJAR, Safe $SAFE (from $STATE); issuer $ISSUER (from KMS); subscription balance $(cast from-wei "$FUND_WEI") ETH"
}

# the jar must still name nothing: human() and subId() both zero
draw_untouched() {  # <rpc>
  local h s
  h="$(cast call "$TIPJAR" 'human()(address)' --rpc-url "$1")"; s="$(cast call "$TIPJAR" 'subId()(uint256)' --rpc-url "$1")"
  same "$h" "$ZERO" || stop "the tip jar already names the human check $h"
  [ "$s" = 0 ] || stop "the tip jar already names the subscription $s"
  echo "ok   the tip jar names no human check and no subscription yet"
}

# a forge run to a file (the fork), or to the terminal (live: the keystore asks for its password there)
run_to() {  # <file or -> <command...>
  local out="$1"; shift
  if [ "$out" = - ]; then "$@"; else "$@" > "$out" 2>&1 || { cat "$out"; return 1; }; fi
}

# the subscription id the chain gave, from the receipt's SubscriptionCreated log (owner = the deployer): the coordinator derives it from
# the previous block's hash, so the id a script simulates is not the one a mined send gets
draw_sub_id() {  # <record> <coordinator>
  python3 - "$1" "$2" "$DEPLOYER" "$(cast keccak 'SubscriptionCreated(uint256,address)')" <<'PY2'
import json, sys
path, co, deployer, topic = sys.argv[1:5]
rec = json.load(open(path))
ids = [int(l["topics"][1], 16) for r in rec.get("receipts", []) for l in r.get("logs", [])
       if l["address"].lower() == co.lower() and l["topics"][0].lower() == topic.lower()
       and int(l["data"][2:66], 16) == int(deployer, 16)]
if len(ids) != 1: sys.exit(f"STOP: {len(ids)} SubscriptionCreated logs for the deployer in {path}")
print(ids[0])
PY2
}

# the 5 sends, in three forge runs: human() (2), newSubscription() (1), fundSubscription(the receipt's id) (2)
draw_send() {  # <rpc> <record dir> <out prefix or -> <signer args...>
  local rpc="$1" dir="$2" out="$3" co o; shift 3
  co="$(cast call "$TIPJAR" 'coordinator()(address)' --rpc-url "$rpc")"
  o="$out"; [ "$out" = - ] || o="$out-human.out"
  run_to "$o" forge script "$DRAW_SCRIPT" --sig 'human()' --rpc-url "$rpc" --sender "$DEPLOYER" "$@" --broadcast --slow -vv \
    || stop "human() failed (above): nothing after it was sent"
  o="$out"; [ "$out" = - ] || o="$out-new.out"
  run_to "$o" forge script "$DRAW_SCRIPT" --sig 'newSubscription()' --rpc-url "$rpc" --sender "$DEPLOYER" "$@" --broadcast --slow -vv \
    || stop "newSubscription() failed (above): the badges and the check are sent, nothing after them"
  draw_sub="$(draw_sub_id "$dir/newSubscription-latest.json" "$co")" || exit 1
  echo "ok   subscription $draw_sub created, owned by the deployer (from the receipt's log)"
  o="$out"; [ "$out" = - ] || o="$out-fund.out"
  run_to "$o" forge script "$DRAW_SCRIPT" --sig 'fundSubscription(uint256)' "$draw_sub" --rpc-url "$rpc" --sender "$DEPLOYER" "$@" \
    --broadcast --slow -vv || stop "fundSubscription($draw_sub) failed (above): the subscription exists, unfunded or without the jar"
  draw_badges="$(python3 -c "import json,sys;print(json.load(open(sys.argv[1]))['returns']['badges']['value'])" "$dir/human-latest.json")"
  draw_check="$(python3 -c "import json,sys;print(json.load(open(sys.argv[1]))['returns']['check']['value'])" "$dir/human-latest.json")"
}

# each of the 5 sends' gas, from the receipts in the three records; prints DRAW_GAS <total>
draw_gas() {  # <record dir>
  python3 - "$1" <<'PY2'
import json, sys
total = n = 0
for s in ("human", "newSubscription", "fundSubscription"):
    rec = json.load(open(f"{sys.argv[1]}/{s}-latest.json"))
    for t, r in zip(rec["transactions"], rec["receipts"]):
        used = int(r["gasUsed"], 16) if isinstance(r["gasUsed"], str) else int(r["gasUsed"])
        total += used; n += 1
        print(f"ok   {s:17} {(t.get('function') or t.get('contractName') or 'create')[:40]:40} used {used:>9,} gas")
print(f"ok   the draw's {n} sends used {total:,} gas")
print(f"DRAW_GAS {total} {n}")
PY2
}

# the Safe's batch from the chain's own state, through safeBatch(), as the Transaction Builder's file
draw_safe_json() {  # <rpc> <badges> <check> <issuer> <subId>
  BADGES="$2" CHECK="$3" ISSUER="$4" SUB_ID="$5" forge script "$DRAW_SCRIPT" --sig 'safeBatch()' --rpc-url "$1" -vv \
    > .forge/draw-safe.out 2>&1 || { cat .forge/draw-safe.out; stop "safeBatch() refused (above)"; }
  python3 - .forge/draw-safe.out "$DRAW_SAFE_JSON" "$ID" <<'PY2'
import json, re, sys, time
out, path, cid = sys.argv[1:4]
text = open(out).read()
safe = re.search(r"^\s*SAFE (0x[0-9a-fA-F]{40})", text, re.M).group(1)
calls = re.findall(r"^\s*CALL (\d) (0x[0-9a-fA-F]{40}) (\d+) (0x[0-9a-fA-F]*)", text, re.M)
if [c[0] for c in calls] != ["0", "1", "2"]: sys.exit(f"STOP: safeBatch printed {len(calls)} calls, not 3 in order")
json.dump({"version": "1.0", "chainId": cid, "createdAt": int(time.time() * 1000),
           "meta": {"name": "Mandate draw: issuer, human check, subscription", "description":
                    "grantRole(ISSUER_ROLE, the KMS issuer) on the badges; setHuman(the check) and setSubscription(id, true) on the tip jar",
                    "txBuilderVersion": "1.18.0", "createdFromSafeAddress": safe, "createdFromOwnerAddress": "", "checksum": ""},
           "transactions": [{"to": to, "value": v, "data": d, "contractMethod": None, "contractInputsValues": None} for _, to, v, d in calls]},
          open(path, "w"), indent=2)
print(f"ok   the Safe's batch ({safe}): 3 calls written to {path}")
PY2
  rm -f .forge/draw-safe.out
}

draw_rehearsed() { python3 -c "import json,sys;print(json.load(open(sys.argv[1]))[sys.argv[2]])" "$DRAW_REHEARSED" "$1"; }

HUMAN_PKG="${HUMAN_PKG:-$HOME/Desktop/claude/fleet/packages/@access0x1/human}"
DRAW_PROBE_SUBJECT=0x50000000000000000000000000000000000000bb  # a stand-in wallet the real key's voucher is for, on the fork only

# setHuman is once for ever (TipJar: HumanAlreadySet): the Safe naming the check again is refused. Asked by eth_call from the Safe's
# address, as script/unichain-sepolia.sh does for the pot (a broadcast from the Safe would need the Safe to hold gas)
draw_once_on_fork() {  # <check>
  local out want
  want="$(cast sig 'HumanAlreadySet()')"
  if out="$(cast call "$TIPJAR" 'setHuman(address)' "$1" --from "$SAFE" --rpc-url "$local_rpc" 2>&1)"; then
    stop "a second setHuman went through on the fork"
  fi
  case "$out" in *"$want"*) echo "ok   a second setHuman is refused (HumanAlreadySet, $want), even naming the same check";;
    *) stop "a second setHuman failed for another reason: $out";; esac
}

# G-D1's "a KMS voucher for chain 1 mints one badge": the server's own code (issueBadge with the real KMS key, World's answer stood in
# by a fork-only nullifier, fleet scripts/human-probe/probe-voucher.ts) signs a voucher for Ethereum's badges (EIP-712 chainId 1); a fork
# wallet sends the claim it returns and then counts as human for the jar; the same voucher again is refused
draw_kms_probe_on_fork() {  # <badges>
  local now out data nullifier
  [ -d "$HUMAN_PKG/node_modules/@aws-sdk/client-kms" ] || stop "the human package at $HUMAN_PKG has no node_modules (npm ci there)"
  [ -f "$HUMAN_PKG/../../../scripts/human-probe/probe-voucher.ts" ] || stop "no fleet scripts/human-probe beside $HUMAN_PKG"
  now="$(cast block latest --field timestamp --rpc-url "$local_rpc")"
  nullifier="$(cast keccak "fork only: the KMS probe's nullifier")"
  out="$(cd "$HUMAN_PKG/../../.." && AWS_REGION=us-east-1 ISSUER_KMS_KEY_ID="$ISSUER_KMS_KEY_ID" ISSUER_ADDRESS="$ISSUER" \
    node --experimental-strip-types --no-warnings --import ./scripts/human-probe/ts-ext.mjs scripts/human-probe/probe-voucher.ts \
    "$1" 1 "$DRAW_PROBE_SUBJECT" "$nullifier" "$now" "$(cast keccak access0x1.human)")" \
    || stop "the server's code did not sign a voucher for chain 1 with the KMS key"
  data="$(echo "$out" | python3 -c 'import json,sys;print(json.load(sys.stdin)["data"])')"
  [ "$(cast call "$TIPJAR" 'isHuman(address)(bool)' "$DRAW_PROBE_SUBJECT" --rpc-url "$local_rpc")" = false ] || stop "the probe wallet counts before claiming"
  cast rpc anvil_setBalance "$DRAW_PROBE_SUBJECT" 0x2386F26FC10000 --rpc-url "$local_rpc" >/dev/null   # 0.01 ETH, on the fork only
  cast send "$1" "$data" --from "$DRAW_PROBE_SUBJECT" --unlocked --rpc-url "$local_rpc" >/dev/null || stop "the fork refused the real key's voucher"
  [ "$(cast call "$TIPJAR" 'isHuman(address)(bool)' "$DRAW_PROBE_SUBJECT" --rpc-url "$local_rpc")" = true ] || stop "a badge from the real key's voucher does not count for the jar"
  if cast send "$1" "$data" --from "$DRAW_PROBE_SUBJECT" --unlocked --rpc-url "$local_rpc" >/dev/null 2>&1; then stop "the real key's voucher minted twice"; fi
  echo "ok   the server's code signed with the KMS key ($ISSUER) for chain 1; a fork wallet claimed it and counts as human for the jar; the same voucher again was refused"
}

# why check draw's record no longer describes what live draw would send, or nothing when it still does
draw_stale() {
  local commit n
  [ -f "$DRAW_REHEARSED" ] || { echo "no rehearsal on this machine yet"; return; }
  commit="$(draw_rehearsed commit)"
  git cat-file -e "$commit^{commit}" 2>/dev/null || { echo "the rehearsal's commit ${commit:0:7} is not in this repository"; return; }
  git diff --quiet "$commit" HEAD -- src script/EthereumDraw.s.sol script/mainnet.sh foundry.toml foundry.lock lib remappings.txt \
    || { echo "the draw's files changed since the rehearsal at ${commit:0:7}"; return; }
  [ "$(git -C "$ACCESS0X1_REPO" rev-parse HEAD)" = "$(draw_rehearsed access0x1Commit)" ] || { echo "the badge's repository moved since the rehearsal"; return; }
  [ "$(cast keccak "$CRED_CODE")" = "$(draw_rehearsed credCodeHash)" ] || { echo "the badge's creation code is not the rehearsed one"; return; }
  same "$ISSUER" "$(draw_rehearsed issuer)" || { echo "the issuer is $ISSUER, the rehearsal's $(draw_rehearsed issuer)"; return; }
  [ "$FUND_WEI" = "$(draw_rehearsed fundWei)" ] || { echo "FUND_WEI is $FUND_WEI, the rehearsal funded $(draw_rehearsed fundWei)"; return; }
  n="$(nonce_now)" || { echo "the deployer has a send pending"; return; }
  [ "$n" = "$(draw_rehearsed nonce)" ] || echo "the deployer's nonce is $n, the rehearsal ran at $(draw_rehearsed nonce)"
}

# the most the 5 sends may cost: their fork gas at twice the live gas price, plus the subscription's balance
draw_ceiling() {  # <gas> <check|live>
  local wei price need
  wei="$(cast balance "$DEPLOYER" --rpc-url "$RPC")"
  price="$(cast gas-price --rpc-url "$RPC")"
  need="$(python3 -c "print($1 * $price * 2 + $FUND_WEI)")"
  draw_need="$need"; draw_price="$price"
  echo "ok   deployer holds $(cast from-wei "$wei") ETH; the draw's sends may cost up to $(cast from-wei "$need") ETH ($1 gas at twice $(cast from-wei "$price" gwei) gwei, plus $(cast from-wei "$FUND_WEI") ETH into the subscription)"
  [ "$(python3 -c "print(int($wei >= $need))")" = 1 ] || {
    [ "$2" = live ] && stop "the deployer holds under $(cast from-wei "$need") ETH: send ETH to $DEPLOYER on Ethereum first"
    echo "NOTE the deployer holds under that: live draw refuses until it holds it (the fork gives itself gas)"
  }
}

write_draw_rehearsed() {  # <nonce> <gas> <txs> <subId on the fork>
  python3 - "$DRAW_REHEARSED" "$1" "$2" "$3" "$4" "$(git rev-parse HEAD)" "$(git -C "$ACCESS0X1_REPO" rev-parse HEAD)" "$ISSUER" \
    "$(cast keccak "$CRED_CODE")" "$FUND_WEI" "$draw_badges" "$draw_check" "$draw_price" "$draw_need" "$(cast block-number --rpc-url "$RPC")" <<'PY2'
import json, sys
out, nonce, gas, txs, sub, commit, acommit, issuer, codehash, fund, badges, check, price, need, block = sys.argv[1:16]
n = int(nonce)
json.dump({"chainId": 1, "rehearsedAtBlock": int(block), "commit": commit, "access0x1Commit": acommit, "issuer": issuer,
           "credCodeHash": codehash, "fundWei": fund, "nonce": n, "transactions": int(txs),
           "noncePlan": {"CredentialSbt": n, "HumanCheck": n + 1, "createSubscription": n + 2, "fundSubscriptionWithNative": n + 3,
                         "addConsumer": n + 4},
           "badges": badges, "check": check, "subIdOnFork": sub, "gas": int(gas), "gasPriceWei": price, "spendCeilingWei": need},
          open(out, "w"), indent=2)
print(f"ok   rehearsed at nonce {n}, commit {commit[:7]} (badge repository {acommit[:7]}): badges {badges}, check {check}, {txs} sends, ceiling {need} wei")
PY2
}

# the live answers into deployments/1.mandate.json under "draw", after reading them back from the chain
write_draw() {
  python3 - "$DRAW_DIR" "$STATE" "$DRAW_REHEARSED" "$READ_RPC" "$draw_sub" <<'PY2'
import json, subprocess, sys
d, state_path, reh_path, rpc, sub = sys.argv[1:6]
reh = json.load(open(reh_path)); state = json.load(open(state_path))
h = json.load(open(f"{d}/human-latest.json"))["returns"]
badges, check = h["badges"]["value"], h["check"]["value"]
for k, v in (("badges", badges), ("check", check)):
    if v.lower() != reh[k].lower(): sys.exit(f"STOP: the send returned {k} {v}, the rehearsal {reh[k]}; nothing written")
def call(to, sig, *a):
    p = subprocess.run(["cast", "call", to, sig, *a, "--rpc-url", rpc], capture_output=True, text=True)
    if p.returncode: sys.exit(f"STOP: {sig} on {to}: {p.stderr.strip()[:200]}")
    return p.stdout.strip()
if call(check, "badges()(address)").lower() != badges.lower(): sys.exit("STOP: the check reads other badges")
co = call(state["tipJar"], "coordinator()(address)")
if state["tipJar"].lower() not in call(co, "getSubscription(uint256)(uint96,uint96,uint64,address,address[])", sub).lower():
    sys.exit("STOP: the tip jar is not a consumer of the subscription")
txs = []
for s in ("human", "newSubscription", "fundSubscription"):
    for t in json.load(open(f"{d}/{s}-latest.json"))["transactions"]:
        txs.append({"hash": t["hash"], "step": s, "function": t.get("function"), "address": t.get("contractAddress")})
state["draw"] = {"badges": badges, "check": check, "subId": sub, "issuer": reh["issuer"], "fundWei": reh["fundWei"],
                 "safeBatchSigned": False, "transactions": txs}
json.dump(state, open(state_path, "w"), indent=2); open(state_path, "a").write("\n")
print(f"wrote {state_path}: badges {badges}, check {check}, subscription {sub}; the Safe's batch is next (safe draw)")
PY2
}

# both new contracts verified on Etherscan and Sourcify, each from its own repository; DRY=1 builds both payloads offline only
verify_draw() {  # [badges] [check]
  local badges="${1:-}" check="${2:-}" one addr where what n=0 ok=0 failed="" url="https://api.etherscan.io/v2/api?chainid=1"
  [ -n "$badges" ] || badges="$(python3 -c "import json;print(json.load(open('$STATE'))['draw']['badges'])")"
  [ -n "$check" ] || check="$(python3 -c "import json;print(json.load(open('$STATE'))['draw']['check'])")"
  if [ -z "${DRY:-}" ]; then
    local f="${ENV_FILE:-$HOME/.config/estate/etherscan.env}"
    [ -f "$f" ] || stop "no Etherscan key file at $f"
    set -a; . "$f"; set +a
    [ -n "${ETHERSCAN_API_KEY:-}" ] || stop "ETHERSCAN_API_KEY is empty in $f"
  fi
  for one in "$check|.|src/helpers/HumanCheck.sol:HumanCheck" "$badges|$ACCESS0X1_REPO|src/CredentialSbt.sol:CredentialSbt"; do
    IFS='|' read -r addr where what <<< "$one"
    n=$((n + 1))
    if [ -n "${DRY:-}" ]; then
      (cd "$where" && env -u FOUNDRY_CACHE_PATH -u FOUNDRY_BROADCAST forge verify-contract "$addr" "$what" --chain 1 --show-standard-json-input) > .forge/verify-payload.json \
        || stop "could not build the verification payload of $what"
      echo "ok   payload built for $what in $where ($(wc -c < .forge/verify-payload.json | tr -d ' ') bytes)"
      rm -f .forge/verify-payload.json
      continue
    fi
    echo "     verifying $what at $addr (from $where)"
    (cd "$where" && env -u FOUNDRY_CACHE_PATH -u FOUNDRY_BROADCAST forge verify-contract "$addr" "$what" --verifier sourcify --chain 1 --guess-constructor-args --rpc-url "$READ_RPC" \
      --watch) > .forge/verify.out 2>&1 || tail -4 .forge/verify.out >&2
    (cd "$where" && env -u FOUNDRY_CACHE_PATH -u FOUNDRY_BROADCAST forge verify-contract "$addr" "$what" --verifier etherscan --verifier-url "$url" --chain 1 \
      --guess-constructor-args --rpc-url "$READ_RPC" --watch --retries 10 --delay 6) > .forge/verify.out 2>&1 \
      || { sed -E "s/${ETHERSCAN_API_KEY:-nokey}/<key>/g" .forge/verify.out | tail -4 >&2; }
    if printf 'url = "%s&module=contract&action=getsourcecode&address=%s&apikey=%s"\n' "$url" "$addr" "$ETHERSCAN_API_KEY" \
      | curl -sS --max-time 15 -K - | python3 -c 'import json,sys;r=json.load(sys.stdin).get("result");sys.exit(0 if isinstance(r,list) and r and r[0].get("SourceCode") else 1)'; then
      ok=$((ok + 1)); echo "ok   verified on Etherscan: $addr ($what)"
    else
      failed="$failed $addr"
    fi
  done
  rm -f .forge/verify.out
  [ -n "${DRY:-}" ] && { echo "ok   $n contracts would be verified for the draw"; return 0; }
  echo "verified on Etherscan $ok of $n"
  [ "$ok" = "$n" ] || stop "not verified:$failed. Nothing needs resending; finish it with:  bash script/mainnet.sh ethereum verify draw"
}

case "${1:-}" in
  check)
    clean
    forge build >/dev/null
    on_chain "$RPC"
    case "${2:-kit}" in
      kit)
        n="$(nonce_now)"
        echo "ok   chain $ID ($CHAIN), deployer $DEPLOYER nonce $n (latest and pending)"
        mark=".forge/analyze-ok-$(git rev-parse HEAD)"
        if [ -f "$mark" ]; then
          echo "ok   the analysis gate passed at this commit already"
        else
          bash script/analyze.sh > .forge/mn-analyze.out 2>&1 || { tail -40 .forge/mn-analyze.out; stop "the analysis gate is not clean"; }
          rm -f .forge/mn-analyze.out; touch "$mark"
          echo "ok   the analysis gate is clean"
        fi
        fork_up
        kit_on_fork
        node_gas kit > .forge/mn-gas.out || { cat .forge/mn-gas.out; stop "a stage-1 transaction's limit is too tight"; }
        grep -v '^GAS_TOTAL' .forge/mn-gas.out
        gas="$(awk '$1=="GAS_TOTAL"{print $2}' .forge/mn-gas.out)"; rm -f .forge/mn-gas.out
        [ -n "$gas" ] || stop "no gas total from the fork"
        ceiling "$gas" check
        read_back "$local_rpc" "$fork_safe" "$fork_source" "$fork_hook" "$fork_stats" "$fork_pot" "$fork_tipjar" "$fork_floor"
        python3 script/utils/explorer_verify.py json "$LOCAL_DIR/kit-latest.json" "$ID" > .forge/mn-explorer.out 2>&1 \
          || { cat .forge/mn-explorer.out; stop "the $EXPLORER files for stage 1 could not be built from the fork's record"; }
        echo "ok   $EXPLORER's files for every stage-1 contract build from the fork's record (constructor arguments = the bytes sent)"
        rm -rf .forge/mn-explorer.out ".forge/verify-json/$ID"
        python3 script/utils/code_match.py "$LOCAL_DIR/kit-latest.json" "$local_rpc" "Mandate=$fork_hook" > .forge/mn-code.json \
          || stop "the fork's code is not this commit's build"
        write_pin "$gas"
        echo "check done: stage 1 passes on a fork of $CHAIN from nonce $n. Commit $PIN; the live kit sends $kit_txs transactions from nonce $n"
        ;;
      pool)
        [ "$CHAIN" = arc ] && stop "a local copy of Arc refuses every token transfer (measured 2026-10-12): Arc's pool is rehearsed on Arc's test network (plan 08 part Q, G-MN3)"
        envs="$(split_env check)" || exit 1; eval "$envs"
        seeds check
        fork_up
        if [ -f "$STATE" ]; then
          hook="$(jget "$STATE" hook)"; pot="$(jget "$STATE" pot)"
          tipjar="$(jget "$STATE" tipJar)"; floor="$(jget "$STATE" floor)"; stats="$(jget "$STATE" stats)"
          source="$(jget "$STATE" source)"; safe="$(jget "$STATE" safe)"
          echo "ok   the live kit is on chain: the fork starts from it"
        else
          echo "note stage 1 is not on chain yet: the fork runs it first"
          kit_on_fork
          hook="$fork_hook"; pot="$fork_pot"; tipjar="$fork_tipjar"; floor="$fork_floor"; stats="$fork_stats"
          source="$fork_source"; safe="$fork_safe"
        fi
        export POT="$pot"
        fresh_feeds "$hook"
        fund_on_fork
        holdings "$local_rpc"
        pool_on_fork "$hook"
        pages_on_fork "$hook" "$pot" "$tipjar" "$floor" "$stats" "$source" "$safe"
        echo "check pool done: stage 2, a swap each way through the pool and the pages' own reads pass on a fork of $CHAIN"
        ;;
      draw)
        draw_only
        clean script/EthereumDraw.s.sol
        clean_access0x1
        draw_env
        draw_untouched "$RPC"
        n="$(nonce_now)"
        echo "ok   chain 1 (ethereum), deployer $DEPLOYER nonce $n (latest and pending)"
        fork_up
        trap 'kill $apid 2>/dev/null || true; rm -rf broadcast/local/MainnetKit.s.sol broadcast/local/EthereumDraw.s.sol .forge/cache/local' EXIT
        # 1. one whole day, simulated on the fork (time moves): the 5 sends, the Safe's batch impersonated, two badge holders, a
        #    stranger refused, a tip, close, the coordinator's word, the winner's claim
        FORK=true forge script "$DRAW_SCRIPT" --sig 'rehearseDraw()' --rpc-url "$local_rpc" --sender "$DEPLOYER" -vv \
          > .forge/draw-rehearse.out 2>&1 || { cat .forge/draw-rehearse.out; stop "the draw rehearsal failed on the fork"; }
        grep -E "REHEARSED:" .forge/draw-rehearse.out
        grep -q "REHEARSED: the draw" .forge/draw-rehearse.out || stop "the draw rehearsal did not finish"
        sim_badges="$(awk '/REHEARSED: badges/{print $NF}' .forge/draw-rehearse.out)"
        sim_check="$(awk '/REHEARSED: check/{print $NF}' .forge/draw-rehearse.out)"
        rm -f .forge/draw-rehearse.out
        # 2. the live path itself, broadcast on the fork exactly as live draw sends it (the id from the receipt, not the simulation)
        draw_send "$local_rpc" "$DRAW_LOCAL" .forge/draw-fork --unlocked
        rm -f .forge/draw-fork-*.out
        same "$draw_badges" "$sim_badges" && same "$draw_check" "$sim_check" \
          || stop "the sends put the badges at $draw_badges and the check at $draw_check, the rehearsal at $sim_badges and $sim_check"
        [ "$(cast nonce "$DEPLOYER" --rpc-url "$local_rpc")" = "$((n + 5))" ] || stop "the deployer's nonce did not move by exactly 5 on the fork"
        draw_gas "$DRAW_LOCAL" > .forge/draw-gas.out || { cat .forge/draw-gas.out; stop "no gas from the fork's receipts"; }
        grep -v '^DRAW_GAS' .forge/draw-gas.out
        read -r gas txs <<< "$(awk '$1=="DRAW_GAS"{print $2, $3}' .forge/draw-gas.out)"; rm -f .forge/draw-gas.out
        [ "$txs" = 5 ] || stop "the fork's records hold $txs sends, not 5"
        # 3. the Safe's batch: the very file safe draw prints, each call sent from the Safe's address on the fork
        draw_safe_json "$local_rpc" "$draw_badges" "$draw_check" "$ISSUER" "$draw_sub"
        cast rpc anvil_setBalance "$SAFE" 0xDE0B6B3A7640000 --rpc-url "$local_rpc" >/dev/null   # 1 ETH of gas, on the fork only
        while read -r to data; do
          cast send "$to" "$data" --from "$SAFE" --unlocked --rpc-url "$local_rpc" >/dev/null || stop "the Safe's call to $to failed on the fork"
        done < <(python3 -c "import json,sys;[print(t['to'], t['data']) for t in json.load(open(sys.argv[1]))['transactions']]" "$DRAW_SAFE_JSON")
        same "$(cast call "$TIPJAR" 'human()(address)' --rpc-url "$local_rpc")" "$draw_check" || stop "after the batch the jar does not name the check"
        [ "$(cast call "$TIPJAR" 'subId()(uint256)' --rpc-url "$local_rpc" | awk '{print $1}')" = "$draw_sub" ] || stop "after the batch the jar does not name the subscription"
        [ "$(cast call "$TIPJAR" 'payInNative()(bool)' --rpc-url "$local_rpc")" = true ] || stop "after the batch the jar does not pay in ETH"
        [ "$(cast call "$draw_badges" 'hasRole(bytes32,address)(bool)' "$(cast keccak ISSUER_ROLE)" "$ISSUER" --rpc-url "$local_rpc")" = true ] \
          || stop "after the batch the issuer does not hold ISSUER_ROLE"
        echo "ok   the Safe's batch file, sent from the Safe on the fork: the jar names the check and subscription $draw_sub (in ETH), the issuer holds the role"
        draw_once_on_fork "$draw_check"
        draw_kms_probe_on_fork "$draw_badges"
        DRY=1 verify_draw "$draw_badges" "$draw_check"
        draw_ceiling "$gas" check
        write_draw_rehearsed "$n" "$gas" "$txs" "$draw_sub"
        rm -f "$DRAW_SAFE_JSON"
        echo "check draw done: the draw passes on a fork of Ethereum from nonce $n. live draw sends 5 transactions from nonce $n"
        ;;
      *) stop "check | check pool | check draw";;
    esac
    ;;
  live)
    [ "${2:-}" = kit ] || [ -f "$PIN" ] || stop "no $PIN: stage 1 has not been rehearsed on this machine"
    case "${2:-}" in
      kit)
        clean "$PIN"
        on_chain "$RPC"
        [ ! -f "$STATE" ] || stop "$STATE exists: stage 1 was sent already"
        # a stale pin is rehearsed again here, on a fork of the live head (it sends nothing), and committed; the live stage goes on
        # only from a fresh one, so every address it prints before SEND is the address it lands on
        why="$(pin_stale)"
        if [ -n "$why" ]; then
          echo "note the pin is stale ($why): rehearsing stage 1 again now, on a fork of $CHAIN (sends nothing)"
          bash "$self" "$CHAIN" check || stop "the fresh rehearsal failed (above): nothing was sent"
          git add -- "$PIN" && git commit -q -m "$CHAIN pin, rehearsed again by live kit: $why" -- "$PIN" || stop "could not commit the new $PIN"
          why="$(pin_stale)"; [ -z "$why" ] || stop "still stale after the fresh rehearsal: $why"
          echo "ok   the new pin is committed ($(git rev-parse --short HEAD)): on to the live stage"
        fi
        n="$(nonce_now)"
        [ "$n" = "$(jget "$PIN" nonceKit)" ] || stop "deployer nonce is $n, the rehearsal ran at $(jget "$PIN" nonceKit)"
        echo "ok   chain $ID ($CHAIN), deployer nonce $n, as rehearsed"
        ceiling "$(jget "$PIN" kitGas)" live
        [ "$EXPLORER" != Etherscan ] || [ -f "${ENV_FILE:-$HOME/.config/estate/etherscan.env}" ] || stop "no Etherscan key file: verification on Etherscan runs in this command"
        confirm "stage 1 (libraries, the Safe, the source, the hook mined for 0x28C8, the stats helper, the source's two coins, the pot, the tip jar$([ "$ID" = 1 ] || [ "$ID" = 8453 ] && echo ', the floor helper'))"
        EXPECT_SOURCE="$(jget "$PIN" source)" EXPECT_HOOK="$(jget "$PIN" hook)" EXPECT_STATS="$(jget "$PIN" stats)" EXPECT_POT="$(jget "$PIN" pot)" \
          EXPECT_TIPJAR="$(jget "$PIN" tipJar)" EXPECT_FLOOR="$(jget "$PIN" floor)" \
          forge script "$SCRIPT" --sig 'kit()' --rpc-url "$RPC" --account "$ACCOUNT" --sender "$DEPLOYER" --broadcast --slow \
          --verify --verifier sourcify --chain "$ID" -vv
        write_kit
        bash "$self" "$CHAIN" read
        sourcify || echo "NOTE a contract is not on Sourcify yet: run bash script/mainnet.sh $CHAIN sourcify again in a minute"
        python3 script/utils/explorer_verify.py verify "$KIT_RECORD" "$ID" \
          || echo "NOTE not every contract is on $EXPLORER yet: bash script/mainnet.sh $CHAIN explorer (the hooklist reads $EXPLORER, not Sourcify)"
        echo "stage 1 sent. After a day: bash script/mainnet.sh $CHAIN check pool, then live pool"
        ;;
      pool)
        clean "$STATE"
        on_chain "$RPC"
        [ -f "$STATE" ] || stop "no $STATE: stage 1 has not been recorded"
        envs="$(split_env live)" || exit 1; eval "$envs"   # a refusal must stop here, not pass as an empty eval
        seeds live
        holdings "$RPC"
        if [ "$EMPTY" = 1 ]; then
          confirm "stage 2 (the pool opened EMPTY with every switch on and the pot on both lists, then the pot's terms; no seed)"
        else
          confirm "stage 2 (the pool with every switch on and the pot on both lists, its approvals, its seed, the pot's terms)"
        fi
        HOOK="$(jget "$STATE" hook)" POT="$(jget "$STATE" pot)" forge script "$SCRIPT" --sig 'pool()' --rpc-url "$RPC" --account "$ACCOUNT" --sender "$DEPLOYER" \
          --broadcast --slow --chain "$ID" -vv
        write_pool
        bash "$self" "$CHAIN" read
        ;;
      draw)
        draw_only
        clean script/EthereumDraw.s.sol
        clean_access0x1
        on_chain "$RPC"
        draw_env
        draw_untouched "$RPC"
        why="$(draw_stale)"
        [ -z "$why" ] || stop "the draw's rehearsal is stale ($why): run  FUND_WEI=$FUND_WEI bash script/mainnet.sh ethereum check draw  first"
        n="$(nonce_now)"
        echo "ok   chain 1 (ethereum), deployer nonce $n, as rehearsed"
        draw_ceiling "$(draw_rehearsed gas)" live
        [ -f "${ENV_FILE:-$HOME/.config/estate/etherscan.env}" ] || stop "no Etherscan key file: verification on Etherscan runs in this command"
        confirm "the draw (5 transactions: CredentialSbt with the Safe as admin, HumanCheck, a VRF subscription created, funded with $(cast from-wei "$FUND_WEI") ETH, the tip jar added as its consumer)"
        EXPECT_BADGES="$(draw_rehearsed badges)" EXPECT_CHECK="$(draw_rehearsed check)" \
          draw_send "$RPC" "$DRAW_DIR" - --account "$ACCOUNT"
        write_draw
        verify_draw
        bash "$self" ethereum safe draw
        echo "the draw's 5 sends are done. The Safe signs the batch in $DRAW_SAFE_JSON (Transaction Builder, import); then read back human() and subId()"
        ;;
      *) stop "live kit | live pool | live draw";;
    esac
    ;;
  read)
    [ -f "$STATE" ] || stop "no $STATE yet"
    read_back "$RPC" "$(jget "$STATE" safe)" "$(jget "$STATE" source)" "$(jget "$STATE" hook)" "$(jget "$STATE" stats)" "$(jget "$STATE" pot)" "$(jget "$STATE" tipJar)" "$(jget "$STATE" floor)"
    ;;
  sourcify)
    [ -f "$STATE" ] || stop "no $STATE yet"
    sourcify
    ;;
  explorer)
    [ -f "$KIT_RECORD" ] || stop "no $KIT_RECORD: stage 1 has not been sent"
    forge build >/dev/null
    python3 script/utils/explorer_verify.py verify "$KIT_RECORD" "$ID"
    ;;
  verify)
    [ "${2:-}" = draw ] || stop "verify draw"
    draw_only
    python3 -c "import json;json.load(open('$STATE'))['draw']" 2>/dev/null || stop "no draw in $STATE: live draw has not run"
    verify_draw
    ;;
  safe)
    [ "${2:-}" = draw ] || stop "safe draw"
    draw_only
    on_chain "$READ_RPC"
    python3 -c "import json;json.load(open('$STATE'))['draw']" 2>/dev/null || stop "no draw in $STATE: live draw has not run"
    TIPJAR="$(jget "$STATE" tipJar)"; SAFE="$(jget "$STATE" safe)"
    export TIPJAR SAFE
    read -r d_badges d_check d_issuer d_sub <<< "$(python3 -c "import json;d=json.load(open('$STATE'))['draw'];print(d['badges'], d['check'], d['issuer'], d['subId'])")"
    draw_safe_json "$READ_RPC" "$d_badges" "$d_check" "$d_issuer" "$d_sub"
    cat "$DRAW_SAFE_JSON"
    ;;
  *) echo "usage: bash script/mainnet.sh ethereum|base|unichain|arc|ink check | check pool | live kit | live pool | read | sourcify | explorer; ethereum only: check draw | live draw | verify draw | safe draw" >&2; exit 2;;
esac
