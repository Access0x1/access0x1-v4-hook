#!/usr/bin/env bash
# seed-and-earn.sh — the money the hook makes, rehearsed with real liquidity on a fork of Unichain mainnet. It signs
# nothing and sends nothing to any live chain: there is no send mode. The live seed is a Safe transaction the Treasury
# Safe's owners sign themselves, after the kit is deployed (script/deploy.sh) and the pool opened (script/safe-curator.sh).
#
#   script/seed-and-earn.sh <sender> check      the live chain, read only: the Treasury Safe and what it holds against
#                                               config.toml's seed budget, Chainlink's ETH/USD and USDC/USD, the v4 and
#                                               Universal routers, and a REAL Uniswap v3 position to move in
#                                               (script/find-v3-position.py); ends in READY or STOP
#   script/seed-and-earn.sh <sender> rehearse   on a local anvil fork of Unichain mainnet at its latest block, in a
#                                               throwaway copy of this tree (the owner's private split file is never
#                                               read or touched; the copy gets five made-up recipients with the bps of
#                                               deployments/split.example.json):
#                                                1. the kit deployed by 00_DeployHook from <sender> (impersonated),
#                                                   curator splits included, and the Safe opening the ETH/USDC pool
#                                                   through the routed hook's split (SafeCurator rehearseOpen)
#                                                2. the Treasury Safe (impersonated) seeds a real deposit through the
#                                                   hook's ordinary public deposit, config.toml's seed_amount0/1 as budget
#                                                3. a real v3 position's owner (impersonated) moves it in by
#                                                   Access0x1Migrate: liquidity from another pool
#                                                4. a second account swaps through the chain's v4 router and once
#                                                   through the Universal Router, so the pool earns swap fees
#                                                5. Chainlink's ETH/USD moves down seed_dip_bps (checkpoint: no fee, the
#                                                   ratio is under the mark) and back (checkpoint: the fee is minted)
#                                                6. after the vest period, checkpointAndRelease through the split
#                                                7. per wallet: shares, their value at Chainlink's price, the proof that
#                                                   the wallets hold exactly what the hook vested to the split, and each
#                                                   wallet withdrawing every share for tokens
#                                               ends in PASS or DIFFERENT, and writes its output to
#                                               results/seed-and-earn-130.txt
#
# What it shows, honestly. The hook pays its curator only a performance fee: feeBps of the rise of the pool's value over
# simply holding (value / hold, both at Chainlink's price), above the high-water mark, minted as pool shares that vest
# over the vest period and are clawed back if the rise goes away. A seed of S dollars whose ratio rises g over the mark
# earns the curator about feeBps/10,000 * S * g (a little less, since the fee is new shares), and only once the ratio has
# passed the mark AND the vest period has run. Without swaps there is no gain; a price move alone only lowers a range's
# ratio. Every number this prints is what one fork did once: no yield is promised or implied. Liquidity from other pools
# comes only by providers moving it in (Access0x1Migrate); the hook does not draw on other pools by itself.
#
# Fork only: balances, Chainlink's two feeds (a stand-in at the real answer, dated each block, script/base/ForkFeed.sol)
# and the clock are set on the local fork, and printed when they are. Nothing else is read from the environment, with one
# exception, as in deploy.sh: FORK_RPC_URL, if set, is the upstream the fork reads the chain from (a keyed archive
# endpoint); anvil gets it as the name fork-upstream in its own environment, never on a command line, never printed.
set -euo pipefail
FORK_UPSTREAM=${FORK_RPC_URL:-}
unset FORK_RPC_URL
self="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"
REPO="$(cd "$(dirname "$self")/.." && pwd)"
cd "$REPO"

usage() { sed -n '2,/^set -euo/p' "$self" | sed '$d' >&2; exit 2; }
[ $# = 2 ] || usage
SENDER=$1 MODE=$2
[[ "$SENDER" =~ ^0x[0-9a-fA-F]{40}$ ]] || { echo "STOP: <sender> must be an address (the deployer's)" >&2; exit 2; }
CHAIN=130
RPC=https://mainnet.unichain.org   # keyless public endpoint
MULT=200
ZERO=0x0000000000000000000000000000000000000000
OUT=results/seed-and-earn-$CHAIN.txt

cfg() { # <section suffix> <key>: a value of [130.<section>] in config.toml, quotes removed
  awk -v s="[$CHAIN.$1]" -v k="$2" '$1 == s {f = 1; next} /^\[/ {f = 0} f && $1 == k {gsub(/"/, "", $3); print $3}' "${3:-config.toml}"
}
need() { local v; v=$(cfg "$1" "$2"); [ -n "$v" ] || { echo "STOP: config.toml [$CHAIN.$1] has no $2" >&2; exit 1; }; echo "$v"; }
sum() { cast to-check-sum-address "$1"; }
hashed() { sum "0x$(cast keccak "$1" | cut -c27-)"; }   # an address made from a hash: nobody holds its key
first() { awk '{print $1}'; }
on_chain() { [ "$(cast chain-id --rpc-url "$1")" = "$CHAIN" ] || { echo "STOP: the node at $1 is not chain $CHAIN" >&2; exit 1; }; }

SAFE=$(sum "$(need address owner)")
SWAP_ROUTER=$(need address swap_router)
UNIVERSAL=$(need address universal_router)
NFPM=$(need address v3_position_manager)
V3POOL=$(need address v3_pool)
SEED0=$(need uint seed_amount0)
SEED1=$(need uint seed_amount1)
DIP=$(need uint seed_dip_bps)
SCAN=$(need uint seed_scan_max)
MINV=$(need uint seed_migrate_min_value)
VEST=$(need uint pool_vest_seconds)
ETHUSD=$(jq -r '.ethUsd' feeds/$CHAIN.json)
USDC=$(jq -r '.tokens[] | select(.symbol == "USDC") | .token' feeds/$CHAIN.json)
USDCUSD=$(jq -r '.tokens[] | select(.symbol == "USDC") | .feed' feeds/$CHAIN.json)
PAIR=$(awk -v s="[$CHAIN.string]" '$0 == s {f = 1; next} /^\[/ {f = 0} f && $1 == "pair" {print}' config.toml | grep -o '"[^"]*"' | tr -d '"' | paste -sd ' ' -)
[ "$PAIR" = "ETH USDC" ] || { echo "STOP: this rehearsal seeds the ETH/USDC pool; config.toml names $PAIR" >&2; exit 1; }
TRADER=$(hashed "access0x1-v4-hook seed-and-earn fork-only trader")
HELPER=$(hashed "access0x1-v4-hook seed-and-earn fork-only helper")

warn() {
  echo "WARNING: the seed amounts are the owner's decision, not advice: config.toml seed_amount0 = $SEED0 wei of ETH ($(cast from-wei "$SEED0") ETH),"
  echo "         seed_amount1 = $SEED1 USDC units ($(cast to-unit "$SEED1" 6 2>/dev/null || echo "$SEED1") USDC). RSRV is never used: the seed is the pool's own pair."
}
age() { # <rpc> <feed>: answer and seconds since its round
  local r; r=$(cast call "$2" 'latestRoundData()(uint80,int256,uint256,uint256,uint80)' --rpc-url "$1")
  echo "$(sed -n 2p <<<"$r" | first) $(( $(date +%s) - $(sed -n 4p <<<"$r" | first) ))"
}

check() {
  on_chain "$RPC"
  local ok=1 t
  for t in anvil forge cast jq python3 rsync; do command -v "$t" >/dev/null || { echo "  FAIL no $t on this machine"; ok=0; }; done
  echo "chain $CHAIN, block $(cast block-number --rpc-url "$RPC"), sender $SENDER (nonce $(cast nonce "$SENDER" --rpc-url "$RPC"))"
  warn
  echo "== the Treasury Safe $SAFE"
  [ "$(cast code "$SAFE" --rpc-url "$RPC")" != 0x ] && echo "  ok   code at the Safe ($(cast call "$SAFE" 'VERSION()(string)' --rpc-url "$RPC" | tr -d '"'), $(cast call "$SAFE" 'getThreshold()(uint256)' --rpc-url "$RPC" | first) of $(cast call "$SAFE" 'getOwners()(address[])' --rpc-url "$RPC" | tr -cd ',' | wc -c | awk '{print $1 + 1}'))" \
    || { echo "  FAIL no code at the Safe"; ok=0; }
  local e u; e=$(cast balance "$SAFE" --rpc-url "$RPC"); u=$(cast call "$USDC" 'balanceOf(address)(uint256)' "$SAFE" --rpc-url "$RPC" | first)
  echo "  the Safe holds $(cast from-wei "$e") ETH and $u USDC units today"
  [ "$(python3 -c "print(int($e) >= int($SEED0))")" = True ] && echo "  ok   ETH covers seed_amount0" || echo "  --   ETH is short of seed_amount0 by $(python3 -c "print(int($SEED0) - int($e))") wei: the rehearsal tops it up on the fork only; live, the owner funds the Safe"
  [ "$(python3 -c "print(int($u) >= int($SEED1))")" = True ] && echo "  ok   USDC covers seed_amount1" || echo "  --   USDC is short of seed_amount1 by $(python3 -c "print(int($SEED1) - int($u))") units: the rehearsal tops it up on the fork only; live, the owner funds the Safe"
  echo "== Chainlink"
  local f a
  for f in "ETH/USD $ETHUSD" "USDC/USD $USDCUSD"; do
    read -r a t <<<"$(age "$RPC" "${f#* }")"
    if [ "$t" -le $((86400 + $(need uint pool_price_age_margin))) ]; then echo "  ok   ${f%% *} answers $a, $t s ago"
    else echo "  FAIL ${f%% *} answered $t s ago: stale"; ok=0; fi
  done
  echo "== the routers"
  for f in "v4 router $SWAP_ROUTER" "Universal Router $UNIVERSAL" "v3 positions $NFPM" "v3 pool $V3POOL"; do
    [ "$(cast code "${f##* }" --rpc-url "$RPC")" != 0x ] && echo "  ok   code at the ${f% *}: ${f##* }" || { echo "  FAIL no code at the ${f% *}: ${f##* }"; ok=0; }
  done
  echo "== a real v3 position to move in (the newest in range, owned by a plain account, worth $MINV token0 units or more)"
  local pos; pos=$(python3 -I script/find-v3-position.py "$RPC" "$NFPM" "$V3POOL" "$SCAN" "$MINV") || { echo "  FAIL none found"; ok=0; }
  [ -z "$pos" ] || echo "  ok   tokenId $(cut -d' ' -f1 <<<"$pos"), owner $(cut -d' ' -f2 <<<"$pos"), liquidity $(cut -d' ' -f3 <<<"$pos"), ticks $(cut -d' ' -f4,5 <<<"$pos"), pool tick $(cut -d' ' -f6 <<<"$pos") ($(cut -d' ' -f7 <<<"$pos") ids searched)"
  [ $ok = 1 ] && echo "READY: run rehearse" || { echo "STOP: fix the FAIL lines"; exit 1; }
}

# Fork only: a balance written straight into a token's storage (deploy.sh's method: try each slot, ask balanceOf).
deal() { # <token> <holder> <amount>
  local want slot key old
  want=$(cast to-uint256 "$3")
  for slot in $(seq 0 99); do
    key=$(cast index address "$2" "$slot"); old=$(cast storage "$1" "$key" --rpc-url "$FORK")
    cast rpc anvil_setStorageAt "$1" "$key" "$want" --rpc-url "$FORK" >/dev/null
    [ "$(cast call "$1" 'balanceOf(address)(uint256)' "$2" --rpc-url "$FORK" | first)" = "$3" ] && return 0
    cast rpc anvil_setStorageAt "$1" "$key" "$old" --rpc-url "$FORK" >/dev/null
  done
  echo "STOP: no balance slot for $1" >&2; exit 1
}
eth_at_least() { # <who> <wei>: tops an account up to <wei> on the fork; says so
  local have; have=$(cast balance "$1" --rpc-url "$FORK")
  if [ "$(python3 -c "print(int($have) < int($2))")" = True ]; then
    cast rpc anvil_setBalance "$1" "$(cast to-hex "$2")" --rpc-url "$FORK" >/dev/null
    echo "  fork only: $1 given ETH up to $(cast from-wei "$2") (it held $(cast from-wei "$have"))"
  fi
}

ANSWER_SLOT=$(cast keccak "access0x1-v4-hook fork feed: answer")
DECIMALS_SLOT=$(cast keccak "access0x1-v4-hook fork feed: decimals")
pin_feed() { # <feed> <answer> <decimals>: the stand-in's code at the feed's address, its answer and decimals written
  cast rpc anvil_setCode "$1" "$(jq -r '.deployedBytecode.object' "$W/out/ForkFeed.sol/ForkFeed.json")" --rpc-url "$FORK" >/dev/null
  set_answer "$1" "$2"
  cast rpc anvil_setStorageAt "$1" "$DECIMALS_SLOT" "$(cast to-uint256 "$3")" --rpc-url "$FORK" >/dev/null
}
set_answer() { cast rpc anvil_setStorageAt "$1" "$ANSWER_SLOT" "$(cast to-uint256 "$2")" --rpc-url "$FORK" >/dev/null; }

# One forge run of the rehearsal, in the throwaway copy, against the fork; its log lines indented, its failure a stop.
step() { # <label> <sender> <script> [forge args...]
  local label=$1 from=$2 file=$3; shift 3
  local out
  out=$(cd "$W" && forge script "script/$file" "$@" --rpc-url "$FORK" --sender "$from" --unlocked --broadcast --slow \
    --gas-estimate-multiplier $MULT 2>&1) || { echo "$out" | tail -25; different "$label failed on the fork"; }
  grep -qE 'ONCHAIN EXECUTION COMPLETE|SIMULATION COMPLETE|Script ran successfully' <<<"$out" || { echo "$out" | tail -25; different "$label did not complete"; }
  awk '/^== Logs ==/ {f = 1; next} /^(## |Setting up|==========|Chain [0-9]|Estimated|SIMULATION|ONCHAIN|Transactions saved|Sensitive values|\[Success\])/ {f = 0} f && NF' <<<"$out" | sed 's/^ */  /'
}
read_step() { # <label> <script> [forge args...]: read only, no broadcast
  local label=$1 file=$2; shift 2
  local out
  out=$(cd "$W" && forge script "script/$file" "$@" --rpc-url "$FORK" --sender "$TRADER" 2>&1) || { echo "$out" | tail -25; different "$label failed on the fork"; }
  awk '/^== Logs ==/ {f = 1; next} /^(## |Setting up|==========|Chain [0-9]|Estimated|SIMULATION|ONCHAIN|Transactions saved|Sensitive values|\[Success\])/ {f = 0} f && NF' <<<"$out" | sed 's/^ */  /'
}
different() { echo "DIFFERENT: $1 (paste this output)"; exit 1; }
some() { # <label> <pattern> <step args...>: a step, only the lines matching <pattern> shown (all of them if it fails)
  local o; o=$(step "$1" "${@:3}") || { echo "$o"; exit 1; }
  grep -E "$2" <<<"$o" || true
}
lens_word() { # <function>: a lens read of the pool on the fork (ratio(address,bytes32) and the like)
  cast call "$LENS" "$1(address,bytes32)(uint256)" "$HOOK" "$POOL_ID" --rpc-url "$FORK" | first
}
unvested() { cast call "$LENS" 'state(address,bytes32)((int24,int24,uint64,uint64,uint32,uint32,uint128,uint128,uint256,uint256,uint256,uint256,uint256,uint256,uint64,uint64,uint256,uint256,uint256))' "$HOOK" "$POOL_ID" --rpc-url "$FORK" | tr -d '()' | tr ',' '\n' | sed -n 12p | first; }

rehearse() {
  on_chain "$RPC"
  mkdir -p results
  exec > >(tee "$OUT") 2>&1
  echo "seed-and-earn rehearsal, $(date -u +%Y-%m-%dT%H:%M:%SZ), commit $(git rev-parse --short HEAD)$([ -z "$(git status --porcelain -- src script config.toml feeds)" ] || echo ' (with changes not committed)')"
  warn
  # The throwaway copy: every file the scripts read, the pinned libraries linked, the build reused. The owner's private
  # split file and every record of other runs stay out of it.
  local base; base=$(mktemp -d); W=$base/seed
  rsync -a --exclude /lib --exclude /out --exclude /cache --exclude /broadcast --exclude /app --exclude /subgraph \
    --exclude /.git --exclude /results --exclude 'deployments/*.private.json' --exclude 'deployments/anvil-*' "$REPO/" "$W/"
  ln -s "$REPO/lib" "$W/lib"
  cp -R "$REPO/out" "$W/out" 2>/dev/null || true
  mkdir -p "$W/cache"; cp "$REPO/cache/solidity-files-cache.json" "$W/cache/" 2>/dev/null || true
  export FOUNDRY_NO_STORAGE_CACHING=true
  # Five made-up recipients (addresses made from hashes: nobody holds their keys), the example file's basis points.
  jq --arg seed "access0x1-v4-hook seed-and-earn fork-only recipient" '{about: "FORK ONLY: made-up recipients for script/seed-and-earn.sh", recipients: [.recipients | to_entries[] | {account: "", bps: .value.bps, label: "fork-only recipient \(.key + 1)"}]}' \
    deployments/split.example.json > "$W/deployments/split.private.json"
  local n i a; n=$(jq '.recipients | length' "$W/deployments/split.private.json")
  [ "$n" = 5 ] || different "deployments/split.example.json names $n recipients, not five"
  for i in $(seq 0 $((n - 1))); do
    a=$(hashed "access0x1-v4-hook seed-and-earn fork-only recipient $((i + 1))")
    jq --argjson i "$i" --arg a "$a" '.recipients[$i].account = $a' "$W/deployments/split.private.json" > "$W/s.json" && mv "$W/s.json" "$W/deployments/split.private.json"
  done
  echo "the throwaway copy: $W (removed at the end); its split file names five made-up recipients:"
  jq -r '.recipients[] | "  \(.account)  \(.bps) bps  \(.label)"' "$W/deployments/split.private.json"

  local port=8581
  while (exec 3<>"/dev/tcp/127.0.0.1/$port") 2>/dev/null; do port=$((port + 1)); done
  FORK=http://127.0.0.1:$port
  if [ -n "$FORK_UPSTREAM" ]; then
    echo "the fork reads chain $CHAIN from FORK_RPC_URL (not shown)"
    (cd "$W" && FORK_RPC_URL=$FORK_UPSTREAM exec anvil --fork-url fork-upstream --port "$port" --auto-impersonate --silent) & PID=$!
  else
    (cd "$W" && exec anvil --fork-url "$RPC" --port "$port" --auto-impersonate --silent) & PID=$!
  fi
  FORK_UPSTREAM=
  trap 'kill $PID 2>/dev/null; rm -rf "'"$base"'"' EXIT
  for _ in $(seq 1 120); do cast chain-id --rpc-url "$FORK" >/dev/null 2>&1 && break; sleep 1; done
  kill -0 "$PID" 2>/dev/null || { echo "STOP: the fork did not start on port $port" >&2; exit 1; }
  on_chain "$FORK"
  case "$(cast rpc web3_clientVersion --rpc-url "$FORK")" in *anvil*) ;; *) echo "STOP: not anvil" >&2; exit 1 ;; esac
  local block; block=$(cast block-number --rpc-url "$FORK")
  echo "fork of chain $CHAIN at block $block, sender $SENDER at nonce $(cast nonce "$SENDER" --rpc-url "$FORK")"

  echo "== 0. Chainlink pinned at its real answers (fork only: dated each block, so a week can pass)"
  local p0 d0 u0 ud
  p0=$(cast call "$ETHUSD" 'latestRoundData()(uint80,int256,uint256,uint256,uint80)' --rpc-url "$FORK" | sed -n 2p | first)
  d0=$(cast call "$ETHUSD" 'decimals()(uint8)' --rpc-url "$FORK" | first)
  u0=$(cast call "$USDCUSD" 'latestRoundData()(uint80,int256,uint256,uint256,uint80)' --rpc-url "$FORK" | sed -n 2p | first)
  ud=$(cast call "$USDCUSD" 'decimals()(uint8)' --rpc-url "$FORK" | first)
  pin_feed "$ETHUSD" "$p0" "$d0"; pin_feed "$USDCUSD" "$u0" "$ud"
  [ "$(cast call "$ETHUSD" 'latestRoundData()(uint80,int256,uint256,uint256,uint80)' --rpc-url "$FORK" | sed -n 2p | first)" = "$p0" ] || different "the ETH/USD stand-in does not answer the real answer"
  echo "  ETH/USD  $ETHUSD  $p0 ($d0 decimals), Chainlink's own answer at block $block"
  echo "  USDC/USD $USDCUSD  $u0 ($ud decimals)"

  echo "== 1. the kit, deployed from $SENDER (impersonated), and the pool opened by the Safe through its split"
  eth_at_least "$SENDER" 1000000000000000000
  eth_at_least "$TRADER" 10000000000000000000 # it also runs the read-only steps, which forge prices as a call
  local pr pc
  pr=$(cfg address curator "$W/config.toml"); pc=$(cfg address curator_cow "$W/config.toml")
  local pred; pred=$(cd "$W" && forge script script/00_DeployHook.s.sol --sig 'predict()' --rpc-url "$FORK" --sender "$SENDER" 2>&1) || { echo "$pred" | tail -15; different "predict failed"; }
  local nr nc; nr=$(awk '$1 == "split" && $2 == "(routed)" {print $3}' <<<"$pred"); nc=$(awk '$1 == "split" && $2 == "(CoW)" {print $3}' <<<"$pred")
  if [ "$(sum "$nr")" != "$(sum "$pr")" ] || [ "$(sum "$nc")" != "$(sum "$pc")" ]; then
    echo "  the sender's nonce moved since config.toml's prediction: the copy's curator and curator_cow are set to $nr and $nc (config.toml itself is unchanged)"
    sed -i.bak -e "s/$pr/$nr/" -e "s/$pc/$nc/" "$W/config.toml" && rm -f "$W/config.toml.bak"
  else
    echo "  config.toml's curator and curator_cow are the splits this deploy creates ($pr, $pc)"
  fi
  some "the deploy" 'hook \(|lens  |price  |owner  |split pays' "$SENDER" 00_DeployHook.s.sol
  REC=$W/deployments/anvil-$CHAIN.json
  [ -f "$REC" ] || different "the deploy wrote no record"
  HOOK=$(jq -r '.hook' "$REC") LENS=$(jq -r '.lens' "$REC") SPLIT=$(jq -r '.split' "$REC")
  echo "  the routed hook $HOOK, its curator split $SPLIT (owner $(cast call "$SPLIT" 'owner()(address)' --rpc-url "$FORK"))"
  some "the Safe's open" 'opened pool|curator  |split pays|owners approved|safe nonce' "$SENDER" SafeCurator.s.sol --sig 'rehearseOpen(bool)' false
  POOL_ID=$(cast keccak "$(cast abi-encode 'f(address,address,uint24,int24,address)' "$(jq -r '.token0' "$REC")" "$(jq -r '.token1' "$REC")" "$(jq -r '.fee' "$REC")" "$(jq -r '.tickSpacing' "$REC")" "$HOOK")")
  echo "  pool $POOL_ID, its curator $(cast call "$LENS" 'rules(address,bytes32)((address,address,bytes32,uint24,uint16,uint32,uint128,uint128,address))' "$HOOK" "$POOL_ID" --rpc-url "$FORK" | tr -d '(' | cut -d, -f1) (the split)"

  echo "== 2. the Treasury Safe seeds a real deposit through the hook's public deposit"
  eth_at_least "$SAFE" "$(python3 -c "print(int($SEED0) + 50000000000000000)")"
  local u; u=$(cast call "$USDC" 'balanceOf(address)(uint256)' "$SAFE" --rpc-url "$FORK" | first)
  if [ "$(python3 -c "print(int($u) < int($SEED1))")" = True ]; then deal "$USDC" "$SAFE" "$SEED1"; echo "  fork only: the Safe given USDC up to $SEED1 units (it held $u)"; fi
  local from; from=$(( $(cast block-number --rpc-url "$FORK") + 1 ))
  step "the seed" "$SAFE" SeedAndEarn.s.sol --sig 'seed()'
  read_step "the seed's read-back" SeedAndEarn.s.sol --sig 'afterSeed(uint256)' "$from"

  echo "== 3. liquidity from another pool: a real Uniswap v3 position moved in"
  local pos tid holder
  pos=$(python3 -I script/find-v3-position.py "$RPC" "$NFPM" "$V3POOL" "$SCAN" "$MINV") || different "no real in-range v3 position found"
  tid=$(cut -d' ' -f1 <<<"$pos") holder=$(sum "$(cut -d' ' -f2 <<<"$pos")")
  echo "  found on the live chain: tokenId $tid, owner $holder ($(cut -d' ' -f7 <<<"$pos") newest ids searched); impersonated on the fork only"
  eth_at_least "$HELPER" 1000000000000000000
  eth_at_least "$holder" 50000000000000000
  local depth0 supply0 sid; sid=$(cast to-dec "$POOL_ID")
  depth0=$(cast call "$LENS" 'liquidity(address,bytes32)(uint128)' "$HOOK" "$POOL_ID" --rpc-url "$FORK" | first)
  supply0=$(cast call "$HOOK" 'totalSupply(uint256)(uint256)' "$sid" --rpc-url "$FORK" | first)
  from=$(( $(cast block-number --rpc-url "$FORK") + 1 ))
  step "the move" "$holder" SeedAndEarn.s.sol --sig 'migrate(uint256,address)' "$tid" "$HELPER"
  read_step "the move's read-back" SeedAndEarn.s.sol --sig 'afterMove(uint256,address,address,uint256,uint256)' "$from" "$holder" "$HELPER" "$depth0" "$supply0"
  local mshares; mshares=$(cast call "$HOOK" 'balanceOf(address,uint256)(uint256)' "$holder" "$sid" --rpc-url "$FORK" | first)
  cast call "$HOOK" 'withdraw((address,address,uint24,int24,address),uint256,uint256,uint256,address)(uint256,uint256)' \
    "($(jq -r '.token0' "$REC"),$(jq -r '.token1' "$REC"),$(jq -r '.fee' "$REC"),$(jq -r '.tickSpacing' "$REC"),$HOOK)" "$mshares" 0 0 "$holder" \
    --from "$holder" --rpc-url "$FORK" >/dev/null || different "the moved shares could not be withdrawn"
  echo "  exit open: a withdrawal of all $mshares moved shares, asked of the fork as an eth_call from $holder, succeeds"
  echo "  for that provider, in plain words: the position is now shares of one range the hook keeps centred on Chainlink's"
  echo "  price inside bounds fixed at the pool's opening, so it does not drift out of range on its own; the curator's"
  echo "  record and pay are on chain and clawed back if a gain goes away; the exit is never blocked. Swap fees depend on"
  echo "  volume nobody controls: no yield is promised."

  echo "== 4. a second account ($TRADER, fork only) trades through the pool"
  eth_at_least "$TRADER" 10000000000000000000
  from=$(( $(cast block-number --rpc-url "$FORK") + 1 ))
  step "the swaps" "$TRADER" SeedAndEarn.s.sol --sig 'swaps()'
  read_step "the swaps' read-back" SeedAndEarn.s.sol --sig 'afterSwaps(uint256)' "$from"

  echo "== 5. Chainlink's ETH/USD moves: down $DIP bps, a checkpoint; back, a checkpoint"
  local dipped; dipped=$(python3 -c "print(int($p0) * (10000 - int($DIP)) // 10000)")   # wider than bash integers
  set_answer "$ETHUSD" "$dipped"; cast rpc evm_mine --rpc-url "$FORK" >/dev/null
  echo "  fork only: ETH/USD $p0 -> $dipped"
  step "the dip's checkpoint" "$TRADER" SeedAndEarn.s.sol --sig 'checkpointNow(string)' "at the dip"
  read_step "the dip's marks" SeedAndEarn.s.sol --sig 'show(string)' "after the dip's checkpoint"
  [ "$(unvested)" = 0 ] || different "a fee was minted at the dip"
  echo "  no fee at the dip: the ratio is under the high-water mark (the range is worth less than holding at that price)"
  set_answer "$ETHUSD" "$p0"; cast rpc evm_mine --rpc-url "$FORK" >/dev/null
  echo "  fork only: ETH/USD $dipped -> $p0"
  step "the recovery's checkpoint" "$TRADER" SeedAndEarn.s.sol --sig 'checkpointNow(string)' "back at the real price"
  read_step "the recovery's marks" SeedAndEarn.s.sol --sig 'show(string)' "after the recovery's checkpoint"
  local fee; fee=$(unvested)
  [ "$fee" != 0 ] || different "no fee: the ratio did not pass the high-water mark"
  echo "  the fee: $fee pool shares minted to the hook, vesting to the split over $VEST s"

  echo "== 6. the vest period runs, then checkpointAndRelease through the split"
  cast rpc evm_increaseTime "$((VEST + 60))" --rpc-url "$FORK" >/dev/null; cast rpc evm_mine --rpc-url "$FORK" >/dev/null
  echo "  fork only: the clock moved $((VEST + 60)) s (Chainlink's stand-ins date their answer each block)"
  step "the release" "$TRADER" SeedAndEarn.s.sol --sig 'release()'
  read_step "the release's marks" SeedAndEarn.s.sol --sig 'show(string)' "after the release"

  echo "== 7. per wallet, from the chain: the proof, then every wallet withdrawing"
  read_step "the proof" SeedAndEarn.s.sol --sig 'proof(uint256)' "$((block + 1))"
  local r; for r in $(jq -r '.recipients[].account' "$W/deployments/split.private.json"); do eth_at_least "$r" 100000000000000000; done
  from=$(( $(cast block-number --rpc-url "$FORK") + 1 ))
  step "the payout" "$TRADER" SeedAndEarn.s.sol --sig 'payout()'
  read_step "the payout's read-back" SeedAndEarn.s.sol --sig 'afterPayout(uint256)' "$from"
  echo "PASS: the Safe's seed and a moved v3 position earned swap fees, the fee passed the mark only on the gain, vested, and the split paid five wallets that withdrew for tokens (fork of block $block)"
}

case "$MODE" in
  check) check ;;
  rehearse) rehearse ;;
  *) usage ;;
esac
