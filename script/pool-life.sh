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
# One password per step: 01 registers any token the price source does not price yet (the owner's AddTokens, folded
# in), opens the pool and deposits; 03 swaps native ETH in (one transaction, no approval).
# Gas: every transaction goes out at twice forge's estimate. Measured 2026-11-05 on a Unichain Sepolia fork: the swap
# ran out of gas at forge's own limit (177,308).
set -euo pipefail
self="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"
cd "$(dirname "$self")/.."

usage() { sed -n '2,19p' "$self" >&2; exit 2; }
[ $# = 3 ] || [ $# = 4 ] || usage
CHAIN_NAME=$1 SENDER=$2 MODE=$3
case "$CHAIN_NAME" in
  unichain-sepolia) CHAIN=1301;   RPC=https://sepolia.unichain.org ;;
  base-sepolia)     CHAIN=84532;  RPC=https://sepolia.base.org ;;
  arbitrum-sepolia) CHAIN=421614; RPC=https://sepolia-rollup.arbitrum.io/rpc ;;
  *) echo "STOP: testnets with a v4 router only (unichain-sepolia, base-sepolia, arbitrum-sepolia)" >&2; exit 2 ;;
esac
[[ "$SENDER" =~ ^0x[0-9a-fA-F]{40}$ ]] || { echo "STOP: <sender> must be an address" >&2; exit 2; }
ACCOUNT=${4:-deployer}
[[ "$ACCOUNT" =~ ^[A-Za-z0-9_.-]+$ ]] || { echo "STOP: keystore name must be letters, digits, . _ -" >&2; exit 2; }
[ -f "deployments/$CHAIN.json" ] || { echo "STOP: no deployment record for chain $CHAIN; deploy first" >&2; exit 1; }

STEPS=(script/01_OpenPoolAndDeposit.s.sol script/03_Swap.s.sol)
MULT=200
FORK_PORT=8563
STAMP=cache/rehearsal/PASS-$CHAIN

on_chain() { [ "$(cast chain-id --rpc-url "$1")" = "$CHAIN" ] || { echo "STOP: the node at $1 is not chain $CHAIN" >&2; exit 1; }; }
commit() { git rev-parse HEAD; }

state() {
  local rpc=$1
  echo "  chain      $CHAIN at block $(cast block-number --rpc-url "$rpc")"
  echo "  sender     $SENDER, nonce $(cast nonce "$SENDER" --rpc-url "$rpc") (pending $(cast nonce "$SENDER" --rpc-url "$rpc" --block pending))"
  echo "  balance    $(cast balance "$SENDER" --rpc-url "$rpc" --ether) ETH"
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
    export FOUNDRY_BROADCAST=broadcast/rehearsal FOUNDRY_CACHE_PATH=cache/rehearsal
    mkdir -p cache/rehearsal; rm -f "$STAMP"
    state $fork
    for s in "${STEPS[@]}"; do
      echo "== rehearse: $s"
      out=$(forge script "$s" --rpc-url $fork --broadcast --unlocked --sender "$SENDER" --gas-estimate-multiplier $MULT 2>&1) \
        || { echo "$out" | tail -15; echo "REHEARSAL FAILED at $s: nothing to send" >&2; exit 1; }
      echo "$out" | grep -E 'registered|opened|paid|shares|swapped|pool tick'
    done
    state $fork; holdings $fork
    echo "$(commit) $(date +%s)" > "$STAMP"
    echo "REHEARSAL PASS for $(commit | cut -c1-7): send is open for one hour" ;;

  send)
    on_chain "$RPC"
    [ -t 0 ] || { echo "STOP: run this in a real terminal (the keystore asks for its password)" >&2; exit 1; }
    [ -z "$(git status --porcelain)" ] || { echo "STOP: the working tree is not clean; commit, then rehearse again" >&2; exit 1; }
    [ -f "$STAMP" ] || { echo "STOP: no rehearsal on record; run rehearse first" >&2; exit 1; }
    read -r sha at < "$STAMP"
    [ "$sha" = "$(commit)" ] || { echo "STOP: the rehearsal was for another commit; rehearse again" >&2; exit 1; }
    [ $(( $(date +%s) - at )) -le 3600 ] || { echo "STOP: the rehearsal is over an hour old; rehearse again" >&2; exit 1; }
    state "$RPC"
    printf 'Type SEND to sign %d steps on chain %s from keystore %s: ' ${#STEPS[@]} "$CHAIN" "$ACCOUNT"
    read -r word; [ "$word" = SEND ] || { echo "not sent"; exit 1; }
    for s in "${STEPS[@]}"; do
      echo "== send: $s"
      forge script "$s" --rpc-url "$RPC" --broadcast --account "$ACCOUNT" --sender "$SENDER" --gas-estimate-multiplier $MULT \
        || { echo "STOPPED at $s: do not re-run; paste the output" >&2; exit 1; }
    done
    rm -f "$STAMP"
    "$self" "$CHAIN_NAME" "$SENDER" read ;;

  read)
    on_chain "$RPC"; state "$RPC"
    echo "  pool pair  $(jq -r '"\(.token0 // "none") / \(.token1 // "none")"' "deployments/$CHAIN.json")"
    holdings "$RPC" ;;

  *) usage ;;
esac
