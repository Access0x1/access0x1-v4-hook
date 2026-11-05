#!/usr/bin/env bash
# pool-life.sh — the pool's life on a live testnet (open the config's pair and deposit, then one swap), made safe to run:
# predict on a fork, then send, then read back. Testnets only.
#
#   script/pool-life.sh <chain> <sender> check      the live chain: chain id, nonce, balances, and a dry run of each step
#   script/pool-life.sh <chain> <sender> rehearse   both steps on a local fork, the sender impersonated; forge's records go
#                                                   to broadcast/rehearsal and cache/rehearsal, never the live folders;
#                                                   a pass is stamped for this commit
#   script/pool-life.sh <chain> <sender> send [ks]  signs from the Foundry keystore [ks] (default `deployer`), in a real
#                                                   terminal, after you type SEND; refuses unless this exact commit, with a
#                                                   clean tree, passed a rehearsal in the last hour
#   script/pool-life.sh <chain> <sender> read       the pool's record and the sender's holdings, from the chain
#
# 05 is the curator's rebalance: the keystore signs the new range (EIP-712) and sends it in one transaction.
# One password per step: 01 registers any token the price source does not price yet (the owner's AddTokens, folded
# in), opens the pool and deposits; 03 swaps native ETH in (one transaction, no approval).
# Endpoint: the owner's Alchemy key from the login keychain; the public endpoint only when it is missing (said aloud).
# Between steps it waits for the node to reach the last receipt's block; finished steps are remembered and skipped.
# Gas: every transaction goes out at twice forge's estimate. Measured 2026-11-05 on a Unichain Sepolia fork: the swap
# ran out of gas at forge's own limit (177,308).
set -euo pipefail
self="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"
cd "$(dirname "$self")/.."

usage() { sed -n '2,24p' "$self" >&2; exit 2; }
[ $# = 3 ] || [ $# = 4 ] || usage
CHAIN_NAME=$1 SENDER=$2 MODE=$3
case "$CHAIN_NAME" in
  unichain-sepolia) CHAIN=1301;   AN=unichain-sepolia; RPC=https://sepolia.unichain.org ;;
  base-sepolia)     CHAIN=84532;  AN=base-sepolia;     RPC=https://sepolia.base.org ;;
  arbitrum-sepolia) CHAIN=421614; AN=arb-sepolia;      RPC=https://sepolia-rollup.arbitrum.io/rpc ;;
  *) echo "STOP: testnets with a v4 router only (unichain-sepolia, base-sepolia, arbitrum-sepolia)" >&2; exit 2 ;;
esac
# The owner's Alchemy key, from the login keychain (service estate.alchemy.api-key, set by fleet/scripts/alchemy-key.sh).
# The URL carries the key, so it is never printed; forge's cache/ (gitignored) is the only place it is written.
if key=$(security find-generic-password -a "$USER" -s estate.alchemy.api-key -w 2>/dev/null) && [ -n "$key" ]; then
  RPC=https://$AN.g.alchemy.com/v2/$key; ENDPOINT="Alchemy ($AN)"
else
  ENDPOINT="PUBLIC endpoint $RPC (no Alchemy key in the login keychain)"
fi
unset key
[[ "$SENDER" =~ ^0x[0-9a-fA-F]{40}$ ]] || { echo "STOP: <sender> must be an address" >&2; exit 2; }
ACCOUNT=${4:-deployer}
[[ "$ACCOUNT" =~ ^[A-Za-z0-9_.-]+$ ]] || { echo "STOP: keystore name must be letters, digits, . _ -" >&2; exit 2; }
[ -f "deployments/$CHAIN.json" ] || { echo "STOP: no deployment record for chain $CHAIN; deploy first" >&2; exit 1; }

STEPS=(script/01_OpenPoolAndDeposit.s.sol script/03_Swap.s.sol script/05_Rebalance.s.sol)
MULT=200
FORK_PORT=8563
STAMP=cache/rehearsal/PASS-$CHAIN
SENT=cache/rehearsal/SENT-$CHAIN   # steps already sent live on this chain: send and rehearse skip them (no second deposit)

on_chain() {
  local label=$1; [ "$1" = "$RPC" ] && label=$ENDPOINT
  [ "$(cast chain-id --rpc-url "$1" 2>/dev/null)" = "$CHAIN" ] || { echo "STOP: the node at $label is not chain $CHAIN" >&2; exit 1; }
  echo "  endpoint   $label"
}
commit() { git rev-parse HEAD; }

state() {
  local rpc=$1
  echo "  chain      $CHAIN at block $(cast block-number --rpc-url "$rpc")"
  echo "  sender     $SENDER, nonce $(cast nonce "$SENDER" --rpc-url "$rpc") (pending $(cast nonce "$SENDER" --rpc-url "$rpc" --block pending))"
  echo "  balance    $(cast balance "$SENDER" --rpc-url "$rpc" --ether) ETH"
}

done_live() { [ -f "$SENT" ] && grep -qx "$1" "$SENT"; }

# Public endpoints are load-balanced: the next step's simulation can reach a node that has not seen the last receipt
# (measured 2026-11-05: 03 simulated "PoolNotInitialized" right after 01 landed). Wait until the node is at that block.
settle() {
  local rpc=$1 rec=$2 want have n=0 t=0
  want=$(jq -r '[.receipts[].blockNumber | if type=="string" then (ltrimstr("0x") | explode | reduce .[] as $c (0; .*16 + (if $c>=97 then $c-87 elif $c>=65 then $c-55 else $c-48 end))) else . end] | max' "$rec")
  while :; do
    have=$(cast block-number --rpc-url "$rpc")
    if [ "$have" -ge "$want" ]; then n=$((n+1)); [ $n -ge 3 ] && return 0; else n=0; fi
    t=$((t+2)); [ $t -le 90 ] || { echo "STOP: the node is still behind block $want after 90 s; run send again later (finished steps are skipped)" >&2; exit 1; }
    sleep 2
  done
}

holdings() { forge script script/Holdings.s.sol --rpc-url "$1" --sig 'show(address)' "$SENDER" 2>&1 | sed -n '/chain /,/^$/p'; }

case "$MODE" in
  check)
    on_chain "$RPC"; state "$RPC"
    for s in "${STEPS[@]}"; do
      echo "== dry run: $s"
      # A dry run of 03 before the pool exists stops at "no pool in the record": that is expected, 01 comes first.
      forge script "$s" --rpc-url "$RPC" --sender "$SENDER" --gas-estimate-multiplier $MULT 2>&1 | grep -E 'registered|opened|paid|shares|swapped|Error|error' || true
    done ;;

  rehearse)
    on_chain "$RPC"
    anvil --fork-url "$RPC" --port $FORK_PORT --auto-impersonate --silent >/dev/null 2>&1 &
    ap=$!
    trap 'kill $ap 2>/dev/null; rm -f deployments/anvil-$CHAIN.json' EXIT
    fork=http://127.0.0.1:$FORK_PORT
    for _ in $(seq 1 30); do cast chain-id --rpc-url $fork >/dev/null 2>&1 && break; sleep 1; done
    vm=$(cast rpc web3_clientVersion --rpc-url $fork)
    [[ "$vm" == *anvil* ]] || { echo "STOP: $fork is not anvil ($vm)" >&2; exit 1; }
    cp "deployments/$CHAIN.json" "deployments/anvil-$CHAIN.json"
    # A fork keeps the live chain's id, and forge caches RPC state by chain id and block number (~/.foundry/cache/rpc),
    # for the local fork too: a second run at a block number the fork reached before, after evm_revert, read an owner's
    # balance from that cache, not the fork (measured 2026-11-05: a Safe owner's approval failed, "Insufficient funds"). No
    # fork run reads or writes that cache.
    export FOUNDRY_BROADCAST=broadcast/rehearsal FOUNDRY_CACHE_PATH=cache/rehearsal FOUNDRY_NO_STORAGE_CACHING=true
    mkdir -p cache/rehearsal; rm -f "$STAMP"
    state $fork
    for s in "${STEPS[@]}"; do
      if done_live "$s"; then echo "== already sent live: $s"; continue; fi
      echo "== rehearse: $s"
      out=$(forge script "$s" --rpc-url $fork --broadcast --unlocked --sender "$SENDER" --gas-estimate-multiplier $MULT 2>&1) \
        || { echo "$out" | tail -15; echo "REHEARSAL FAILED at $s: nothing to send" >&2; exit 1; }
      echo "$out" | grep -E 'registered|opened|paid|shares|swapped|pool tick|range|chainlink|liquidity|rehearsal:' || true
    done
    state $fork; holdings $fork
    echo "$(commit) $(date +%s)" > "$STAMP"
    echo "REHEARSAL PASS for $(commit | cut -c1-7): send is open for one hour" ;;

  send)
    on_chain "$RPC"
    [ -t 0 ] || { echo "STOP: run this in a real terminal (the keystore asks for its password)" >&2; exit 1; }
    [ -z "$(git status --porcelain -- . ':!deployments')" ] || { echo "STOP: the working tree is not clean; commit, then rehearse again" >&2; exit 1; }
    [ -f "$STAMP" ] || { echo "STOP: no rehearsal on record; run rehearse first" >&2; exit 1; }
    read -r sha at < "$STAMP"
    [ "$sha" = "$(commit)" ] || { echo "STOP: the rehearsal was for another commit; rehearse again" >&2; exit 1; }
    [ $(( $(date +%s) - at )) -le 3600 ] || { echo "STOP: the rehearsal is over an hour old; rehearse again" >&2; exit 1; }
    state "$RPC"
    printf 'Type SEND to sign %d steps on chain %s from keystore %s: ' ${#STEPS[@]} "$CHAIN" "$ACCOUNT"
    read -r word; [ "$word" = SEND ] || { echo "not sent"; exit 1; }
    for s in "${STEPS[@]}"; do
      if done_live "$s"; then echo "== already sent live: $s"; continue; fi
      echo "== send: $s"
      forge script "$s" --rpc-url "$RPC" --broadcast --account "$ACCOUNT" --sender "$SENDER" --gas-estimate-multiplier $MULT \
        || { echo "STOPPED at $s: do not re-run; paste the output" >&2; exit 1; }
      echo "$s" >> "$SENT"
      settle "$RPC" "broadcast/$(basename "$s")/$CHAIN/run-latest.json"
    done
    rm -f "$STAMP" "$SENT"
    "$self" "$CHAIN_NAME" "$SENDER" read ;;

  read)
    on_chain "$RPC"; state "$RPC"
    echo "  pool pair  $(jq -r '"\(.token0 // "none") / \(.token1 // "none")"' "deployments/$CHAIN.json")"
    holdings "$RPC" ;;

  *) usage ;;
esac
