#!/usr/bin/env bash
# THE PRICE PUT BACK, PROVEN ON A FORK (task 328). Starts anvil on a fork of Unichain Sepolia at its head, runs
# app/extend/tests/restore.fork.test.ts against it (the live pool pushed off Chainlink's price both ways, then the money page's own
# swap, approvals and join sent together in one block), and stops the fork. It sends nothing to any real chain and signs nothing:
# the accounts are anvil's impersonated test addresses, funded on the fork only.
#
#   bash script/restore-proof.sh                 fork the head of https://sepolia.unichain.org
#   RPC_URL=<url> bash script/restore-proof.sh   fork another endpoint of the same chain
#
# One heavy job at a time on this Mac: it refuses to start while forge, anvil or another vitest is running.
set -euo pipefail

self_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$self_dir/.." && pwd)"
RPC="${RPC_URL:-https://sepolia.unichain.org}"
PORT="${PORT:-8547}"

if pgrep -f "anvil|forge (test|build|script)|vitest" >/dev/null 2>&1; then
  echo "STOP: anvil, forge or vitest is already running (one heavy job at a time):" >&2
  pgrep -fl "anvil|forge (test|build|script)|vitest" >&2 || true
  exit 1
fi

chain="$(cast chain-id --rpc-url "$RPC")"
if [ "$chain" != "1301" ]; then
  echo "STOP: $RPC is chain $chain, not Unichain Sepolia (1301)." >&2
  exit 1
fi
head_block="$(cast block-number --rpc-url "$RPC")"
echo "forking chain $chain at block $head_block on port $PORT"

log="$(mktemp -t restore-proof-anvil)"
anvil --fork-url "$RPC" --fork-block-number "$head_block" --port "$PORT" --silent >"$log" 2>&1 &
anvil_pid=$!
trap 'kill "$anvil_pid" 2>/dev/null || true; rm -f "$log"' EXIT

for _ in $(seq 1 60); do
  if cast chain-id --rpc-url "http://127.0.0.1:$PORT" >/dev/null 2>&1; then break; fi
  sleep 1
done
if ! fork_chain="$(cast chain-id --rpc-url "http://127.0.0.1:$PORT" 2>/dev/null)"; then
  echo "STOP: the fork did not come up on port $PORT. anvil said:" >&2
  cat "$log" >&2
  exit 1
fi
client="$(cast rpc web3_clientVersion --rpc-url "http://127.0.0.1:$PORT")"
echo "fork up: chain $fork_chain, $client"
case "$client" in *anvil*) ;; *) echo "STOP: the local node is not anvil ($client)." >&2; exit 1 ;; esac

cd "$repo/app"
MANDATE_FORK_RPC="http://127.0.0.1:$PORT" nice npx vitest run --silent=false extend/tests/restore.fork.test.ts
echo "restore proof PASS at fork block $head_block"
# the breaks only the chain can catch (extend/sabotage.json, "fork": true): each must turn the proof red
MANDATE_FORK_RPC="http://127.0.0.1:$PORT" nice node extend/sabotage.mjs F1 F2
echo "restore sabotage: every fork break caught at fork block $head_block"
